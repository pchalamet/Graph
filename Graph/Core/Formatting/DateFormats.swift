import Foundation

private enum CachedDateFormatters {
    static func formatter(key: String, format: String) -> DateFormatter {
        let dict = Thread.current.threadDictionary
        if let cached = dict[key] as? DateFormatter {
            return cached
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .autoupdatingCurrent
        f.dateFormat = format
        dict[key] = f
        return f
    }
}

extension Date {
    /// "30.09.25" short style used in the reference history panel.
    var shortGraphDate: String {
        CachedDateFormatters.formatter(key: "graph.df.short", format: "dd.MM.yy").string(from: self)
    }
    /// "3 Sep 2019 23:27"
    var graphDateTime: String {
        CachedDateFormatters.formatter(key: "graph.df.dateTime", format: "d MMM yyyy HH:mm").string(from: self)
    }
    /// "23. September 2025 at 19:55"
    var longGraphDate: String {
        CachedDateFormatters.formatter(key: "graph.df.long", format: "d. MMMM yyyy 'at' HH:mm").string(from: self)
    }
    /// Compact relative age for dense gutters and reflog rows (e.g. "now", "5m", "3h", "4d", "2w", "3mo", "1y").
    func compactRelativeDate(relativeTo now: Date = .now) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(self)))
        if seconds < 60 { return "now" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h" }
        let days = hours / 24
        if days < 14 { return "\(days)d" }
        let weeks = days / 7
        if days < 60 { return "\(weeks)w" }
        let months = days / 30
        if days < 365 { return "\(months)mo" }
        let years = days / 365
        return "\(years)y"
    }
}
