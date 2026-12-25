import SwiftUI

struct MergeTopologyView: View {
    let topology: MergeTopology

    var body: some View {
        Canvas { context, size in
            let left = size.width * 0.10, middle = size.width * 0.48, right = size.width * 0.88
            let upper = size.height * 0.28, lower = size.height * 0.73
            if topology == .fastForward || topology == .upToDate {
                var history = Path()
                history.move(to: CGPoint(x: left, y: upper)); history.addLine(to: CGPoint(x: right, y: upper))
                context.stroke(history, with: .color(Palette.mergeOurs), lineWidth: 2)
                let current = topology == .fastForward ? middle : right
                let source = topology == .fastForward ? right : middle
                for (x, color) in [(left, Palette.mergeOurs), (source, Palette.mergeTheirs), (current, Palette.mergeOurs)] {
                    context.fill(Path(ellipseIn: CGRect(x: x - Spacing.xs, y: upper - Spacing.xs, width: Spacing.m, height: Spacing.m)),
                                 with: .color(color))
                }
                if topology == .fastForward {
                    var movement = Path()
                    movement.move(to: CGPoint(x: middle, y: lower)); movement.addLine(to: CGPoint(x: right, y: lower))
                    movement.move(to: CGPoint(x: right - Spacing.m, y: lower - Spacing.xs))
                    movement.addLine(to: CGPoint(x: right, y: lower)); movement.addLine(to: CGPoint(x: right - Spacing.m, y: lower + Spacing.xs))
                    context.stroke(movement, with: .color(.secondary), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                }
                return
            }
            var ours = Path()
            ours.move(to: CGPoint(x: left, y: upper))
            ours.addLine(to: CGPoint(x: middle, y: upper))
            context.stroke(ours, with: .color(Palette.mergeOurs), lineWidth: 2)
            var incoming = Path()
            incoming.move(to: CGPoint(x: left, y: upper))
            incoming.addCurve(to: CGPoint(x: middle, y: lower),
                              control1: CGPoint(x: left + Spacing.huge, y: lower),
                              control2: CGPoint(x: middle - Spacing.huge, y: lower))
            context.stroke(incoming, with: .color(Palette.mergeTheirs), lineWidth: 2)
            if topology == .mergeCommit {
                var preview = Path()
                preview.move(to: CGPoint(x: middle, y: upper))
                preview.addLine(to: CGPoint(x: right, y: upper))
                if topology == .mergeCommit || topology == .fastForwardBlocked {
                    preview.move(to: CGPoint(x: middle, y: lower))
                    preview.addCurve(to: CGPoint(x: right, y: upper),
                                     control1: CGPoint(x: right, y: lower), control2: CGPoint(x: right, y: upper))
                }
                context.stroke(preview, with: .color(.secondary), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                let circle = CGRect(x: right - Spacing.xs, y: upper - Spacing.xs, width: Spacing.m, height: Spacing.m)
                context.stroke(Path(ellipseIn: circle), with: .color(.secondary), lineWidth: 1.5)
            }
            for (x, y, color) in [(left, upper, Palette.mergeOurs), (middle, upper, Palette.mergeOurs),
                                   (middle, lower, Palette.mergeTheirs)] {
                context.fill(Path(ellipseIn: CGRect(x: x - Spacing.xs, y: y - Spacing.xs, width: Spacing.m, height: Spacing.m)),
                             with: .color(color))
            }
        }
        .frame(width: Sizing.mergeTopologySize.width, height: Sizing.mergeTopologySize.height)
        .accessibilityLabel("Preview: \(topology.title). No commit has been created.")
    }
}
