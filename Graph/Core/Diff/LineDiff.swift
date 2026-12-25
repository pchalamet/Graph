import Foundation

/// One step of an edit script. Indices are 0-based into the old (`a`) / new (`b`) sequences.
enum DiffOp: Equatable, Hashable, Sendable {
    case equal(Int, Int)
    case delete(Int)
    case insert(Int)
}

/// Myers O(ND) diff with linear-space bisection (port of the diff-match-patch bisect strategy).
enum LineDiff {
    /// Diffs two sequences of hashable elements.
    static func diff<T: Hashable>(_ a: [T], _ b: [T]) -> [DiffOp] {
        var table: [T: Int] = [:]
        table.reserveCapacity(a.count + b.count)
        func intern(_ x: T) -> Int {
            if let id = table[x] { return id }
            let id = table.count; table[x] = id; return id
        }
        return diffIDs(a.map(intern), b.map(intern))
    }

    /// Diffs lines, optionally treating lines that differ only in whitespace as equal.
    static func diffLines(_ a: [String], _ b: [String], ignoreWhitespace: Bool = false) -> [DiffOp] {
        guard ignoreWhitespace else { return diff(a, b) }
        func key(_ s: String) -> String { String(s.unicodeScalars.filter { !CharacterSet.whitespaces.contains($0) }.map(Character.init)) }
        return diff(a.map(key), b.map(key))
    }

    static func diffIDs(_ a: [Int], _ b: [Int]) -> [DiffOp] {
        var engine = Engine(a: a, b: b)
        engine.compare(0, a.count, 0, b.count)
        // Walk the match table to produce an ordered script (deletions before insertions in a change run).
        var ops: [DiffOp] = []
        ops.reserveCapacity(max(a.count, b.count))
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, engine.matchA[i] >= 0 {
                let target = engine.matchA[i]
                while j < target { ops.append(.insert(j)); j += 1 }
                ops.append(.equal(i, j)); i += 1; j += 1
            } else if i < a.count {
                ops.append(.delete(i)); i += 1
            } else {
                ops.append(.insert(j)); j += 1
            }
        }
        return ops
    }

    private struct Engine {
        let a: [Int]
        let b: [Int]
        var matchA: [Int]

        init(a: [Int], b: [Int]) {
            self.a = a; self.b = b
            matchA = Array(repeating: -1, count: a.count)
        }

        mutating func compare(_ aLo0: Int, _ aHi0: Int, _ bLo0: Int, _ bHi0: Int) {
            var aLo = aLo0, aHi = aHi0, bLo = bLo0, bHi = bHi0
            while aLo < aHi, bLo < bHi, a[aLo] == b[bLo] { matchA[aLo] = bLo; aLo += 1; bLo += 1 }
            while aLo < aHi, bLo < bHi, a[aHi - 1] == b[bHi - 1] { aHi -= 1; bHi -= 1; matchA[aHi] = bHi }
            if aLo == aHi || bLo == bHi { return }
            guard let (x, y) = bisect(aLo, aHi, bLo, bHi) else { return } // no common elements
            // Guard against degenerate splits (would recurse forever).
            if (x == aLo && y == bLo) || (x == aHi && y == bHi) { return }
            compare(aLo, x, bLo, y)
            compare(x, aHi, y, bHi)
        }

        /// Maximum Myers search depth before bailing out on pathological uncorrelated inputs (still yields a valid edit script).
        private static let maxEditSteps = 4_000

        /// Finds a split point on an optimal path. Returns absolute coordinates.
        func bisect(_ aLo: Int, _ aHi: Int, _ bLo: Int, _ bHi: Int) -> (Int, Int)? {
            let n = aHi - aLo, m = bHi - bLo
            let maxD = (n + m + 1) / 2
            let stepLimit = min(maxD, Self.maxEditSteps)
            let vOffset = maxD
            let vLength = 2 * maxD + 2
            var v1 = [Int](repeating: -1, count: vLength)
            var v2 = [Int](repeating: -1, count: vLength)
            v1[vOffset + 1] = 0
            v2[vOffset + 1] = 0
            let delta = n - m
            let front = delta % 2 != 0
            var k1start = 0, k1end = 0, k2start = 0, k2end = 0

            return a.withUnsafeBufferPointer { A in
                b.withUnsafeBufferPointer { B in
                    for d in 0..<stepLimit {
                        if (d & 127) == 0, Task.isCancelled { return nil }
                        var k1 = -d + k1start
                        while k1 <= d - k1end {
                            let k1o = vOffset + k1
                            var x1 = (k1 == -d || (k1 != d && v1[k1o - 1] < v1[k1o + 1])) ? v1[k1o + 1] : v1[k1o - 1] + 1
                            var y1 = x1 - k1
                            while x1 < n, y1 < m, A[aLo + x1] == B[bLo + y1] { x1 += 1; y1 += 1 }
                            v1[k1o] = x1
                            if x1 > n { k1end += 2 }
                            else if y1 > m { k1start += 2 }
                            else if front {
                                let k2o = vOffset + delta - k1
                                if k2o >= 0, k2o < vLength, v2[k2o] != -1 {
                                    let x2 = n - v2[k2o]
                                    if x1 >= x2 { return (aLo + x1, bLo + y1) }
                                }
                            }
                            k1 += 2
                        }
                        var k2 = -d + k2start
                        while k2 <= d - k2end {
                            let k2o = vOffset + k2
                            var x2 = (k2 == -d || (k2 != d && v2[k2o - 1] < v2[k2o + 1])) ? v2[k2o + 1] : v2[k2o - 1] + 1
                            var y2 = x2 - k2
                            while x2 < n, y2 < m, A[aHi - x2 - 1] == B[bHi - y2 - 1] { x2 += 1; y2 += 1 }
                            v2[k2o] = x2
                            if x2 > n { k2end += 2 }
                            else if y2 > m { k2start += 2 }
                            else if !front {
                                let k1o = vOffset + delta - k2
                                if k1o >= 0, k1o < vLength, v1[k1o] != -1 {
                                    let x1 = v1[k1o]
                                    let y1 = vOffset + x1 - k1o
                                    if x1 >= n - x2 { return (aLo + x1, bLo + y1) }
                                }
                            }
                            k2 += 2
                        }
                    }
                    return nil
                }
            }
        }
    }
}
