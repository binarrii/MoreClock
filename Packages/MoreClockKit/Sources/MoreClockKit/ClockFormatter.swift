import Foundation
import Synchronization

public enum ClockFormatter {
    private struct TimeStyleKey: Hashable, Sendable {
        let timeZone: TimeZone
        let showSeconds: Bool
    }

    private struct DateStyleKey: Hashable, Sendable {
        let timeZone: TimeZone
        let display: DateDisplay
    }

    private struct FormatCache: Sendable {
        var uses12Hour: Bool?
        var timeStyles: [TimeStyleKey: Date.FormatStyle] = [:]
        var dateStyles: [DateStyleKey: Date.FormatStyle] = [:]
    }

    private static let maxCachedStyles = 32
    private static let cache = Mutex(FormatCache())

    private static let installInvalidators: Void = {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSLocale.currentLocaleDidChangeNotification,
            .NSSystemTimeZoneDidChange,
        ]
        for name in names {
            _ = center.addObserver(forName: name, object: nil, queue: nil) { _ in
                clearCache()
            }
        }
    }()

    static func clearCache() {
        cache.withLock { state in
            state.uses12Hour = nil
            state.timeStyles.removeAll(keepingCapacity: false)
            state.dateStyles.removeAll(keepingCapacity: false)
        }
    }

    /// True when the locale, including the user's "24-hour time" choice in System Settings, uses a 12-hour clock.
    public static func uses12HourClock(locale: Locale) -> Bool {
        guard locale == .autoupdatingCurrent else {
            return DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: locale)?.contains("a") ?? false
        }
        _ = installInvalidators
        if let cached = cache.withLock({ $0.uses12Hour }) {
            return cached
        }
        let value = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: locale)?.contains("a") ?? false
        cache.withLock { $0.uses12Hour = value }
        return value
    }

    /// "9:05 AM" or "09:05", plus ":07" when `showSeconds` is on.
    public static func timeString(
        for date: Date,
        timeZone: TimeZone,
        showSeconds: Bool,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        if locale == .autoupdatingCurrent {
            _ = installInvalidators
            let key = TimeStyleKey(timeZone: timeZone, showSeconds: showSeconds)
            if let cached = cache.withLock({ $0.timeStyles[key] }) {
                return date.formatted(cached)
            }
            let style = makeTimeStyle(timeZone: timeZone, showSeconds: showSeconds, locale: locale)
            cache.withLock { state in
                if state.timeStyles.count >= maxCachedStyles {
                    state.timeStyles.removeAll(keepingCapacity: false)
                }
                state.timeStyles[key] = style
            }
            return date.formatted(style)
        }
        return date.formatted(makeTimeStyle(timeZone: timeZone, showSeconds: showSeconds, locale: locale))
    }

    private static func makeTimeStyle(
        timeZone: TimeZone,
        showSeconds: Bool,
        locale: Locale
    ) -> Date.FormatStyle {
        let hour: Date.FormatStyle.Symbol.Hour = uses12HourClock(locale: locale)
            ? .defaultDigits(amPM: .abbreviated)
            : .twoDigits(amPM: .omitted)
        var style = Date.FormatStyle(locale: locale, calendar: locale.calendar, timeZone: timeZone).hour(hour).minute(.twoDigits)
        if showSeconds { style = style.second(.twoDigits) }
        return style
    }

    /// The date part of a clock in its own time zone, formatted for `locale`:
    /// "Tue", "Nov 17", "Tue, Nov 17" (en_US); "周二", "11月17日" (zh_Hans). `nil` for `.none`.
    public static func dateString(
        for date: Date,
        timeZone: TimeZone,
        display: DateDisplay,
        locale: Locale = .autoupdatingCurrent
    ) -> String? {
        guard display != .none else { return nil }
        if locale == .autoupdatingCurrent {
            _ = installInvalidators
            let key = DateStyleKey(timeZone: timeZone, display: display)
            if let cached = cache.withLock({ $0.dateStyles[key] }) {
                return date.formatted(cached)
            }
            guard let style = makeDateStyle(timeZone: timeZone, display: display, locale: locale) else { return nil }
            cache.withLock { state in
                if state.dateStyles.count >= maxCachedStyles {
                    state.dateStyles.removeAll(keepingCapacity: false)
                }
                state.dateStyles[key] = style
            }
            return date.formatted(style)
        }
        guard let style = makeDateStyle(timeZone: timeZone, display: display, locale: locale) else { return nil }
        return date.formatted(style)
    }

    private static func makeDateStyle(
        timeZone: TimeZone,
        display: DateDisplay,
        locale: Locale
    ) -> Date.FormatStyle? {
        // The calendar comes from the locale, which carries the user's calendar choice (Gregorian,
        // Solar Hijri, Buddhist…) for `.autoupdatingCurrent`.
        let base = Date.FormatStyle(locale: locale, calendar: locale.calendar, timeZone: timeZone)
        switch display {
        case .none: return nil
        case .weekday: return base.weekday(.abbreviated)
        case .date: return base.month(.abbreviated).day()
        case .weekdayAndDate: return base.weekday(.abbreviated).month(.abbreviated).day()
        }
    }

    /// The menu bar title: prefix, then the optional date, then the time, separated by spaces.
    public static func title(for date: Date, config: ClockConfig, locale: Locale = .autoupdatingCurrent) -> String {
        let prefix = config.prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        let day = dateString(for: date, timeZone: config.timeZone, display: config.dateDisplay, locale: locale)
        let time = timeString(for: date, timeZone: config.timeZone, showSeconds: config.showSeconds, locale: locale)
        return [prefix, day ?? "", time].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Menu header line, e.g. "Thursday, 15 Jan, 18:05".
    public static func longString(for date: Date, timeZone: TimeZone, locale: Locale = .autoupdatingCurrent) -> String {
        date.formatted(
            Date.FormatStyle(locale: locale, calendar: locale.calendar, timeZone: timeZone)
                .weekday(.wide).day().month(.abbreviated).hour().minute()
        )
    }

    /// Seconds that `zone` is ahead of `reference` (negative when behind), using each zone's offset at `date`.
    public static func offsetDifference(of zone: TimeZone, from reference: TimeZone, at date: Date = .now) -> Int {
        zone.secondsFromGMT(for: date) - reference.secondsFromGMT(for: date)
    }
}
