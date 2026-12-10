import Foundation

/// When each account's next statement will be ready to download, worked out from the statements
/// already here. Each account closes on about the same day every month, so the day it last closed on
/// says when it will close next; the bank's PDF follows a couple of days later.
/// Only PDF statements count: an activity export (a CSV) covers whatever days were asked for.
enum StatementSchedule {
    /// Days after the close before the bank's PDF can be downloaded.
    static let readyAfterDays = 2
    /// This many statements behind, and the account has most likely been closed or left behind on purpose.
    static let quietAfter = 4

    enum State: Equatable { case ready, inDownloads, notYet, quiet }

    struct Due: Identifiable, Equatable {
        let accountID: UUID
        let account: String
        /// The close of the newest statement here.
        let lastHere: Date
        /// Closes since then whose statements are ready and not here, oldest first.
        let missing: [Date]
        /// The next close whose statement isn't ready yet.
        let upcoming: Date
        /// True when no statement printed its billing period: the days are worked out from the last charge on each.
        let estimated: Bool
        let state: State
        var id: UUID { accountID }
        var readyOn: Date { StatementSchedule.ready(upcoming) }
        /// Waiting on the person: ready, or already in Downloads.
        var isWaiting: Bool { state == .ready || state == .inDownloads }
    }

    /// One statement file: which account, when it closed (its printed period's end, else its last charge).
    struct Closing { let accountID: UUID; let day: String; let printed: Bool }

    static func closings(_ sources: [SourceFile]) -> [Closing] {
        sources.compactMap { s in
            guard s.isPDF, let id = s.accountID else { return nil }
            if let end = s.periodEnd, !end.isEmpty { return Closing(accountID: id, day: end, printed: true) }
            return s.lastDate.map { Closing(accountID: id, day: $0, printed: false) }
        }
    }

    static func ready(_ close: Date) -> Date {
        Calendar.current.date(byAdding: .day, value: readyAfterDays, to: close) ?? close
    }

    /// The day of the month an account closes on, from its recent closes. A close on the last day of a
    /// month counts as "the last day", so February doesn't pull it to the 28th.
    static func closingDay(_ closes: [Date]) -> Int {
        let cal = Calendar.current
        let days = closes.suffix(6).map { d -> Int in
            let day = cal.component(.day, from: d)
            return day == cal.range(of: .day, in: .month, for: d)?.count ? 31 : day
        }.sorted()
        return days.isEmpty ? 31 : days[days.count / 2]
    }

    /// The close a month after `close`, on the account's day (or the month's last day, if it is shorter).
    static func nextClose(after close: Date, day: Int, printed: Bool = true) -> Date {
        let cal = Calendar.current
        func dayInMonth(offset: Int) -> Date {
            let first = cal.date(from: cal.dateComponents([.year, .month], from: close)).flatMap { cal.date(byAdding: .month, value: offset, to: $0) } ?? close
            let length = cal.range(of: .day, in: .month, for: first)?.count ?? 28
            return cal.date(byAdding: .day, value: min(day, length) - 1, to: first) ?? first
        }
        var next = dayInMonth(offset: 1)
        let gap = cal.dateComponents([.day], from: close, to: next).day ?? 30
        if gap < 15 {
            // A close shifted early onto the end of the previous month (e.g. day=1 closed on Apr 30): jump a full cycle.
            next = dayInMonth(offset: 2)
        } else if gap > 45, printed, cal.component(.day, from: close) <= 3 {
            // A printed month-end close shifted late onto the 1st-3rd of the next month (e.g. day=31 closed on Jun 1):
            // close at end of this month. Never snap back for estimated (unprinted) lastDate PDFs.
            next = dayInMonth(offset: 0)
        }
        return next
    }

    /// - inDownloads: accounts with a statement sitting in Downloads that hasn't been added yet.
    static func due(accounts: [(id: UUID, name: String)], closings: [Closing], inDownloads: Set<UUID>, today: Date) -> [Due] {
        let byAccount = Dictionary(grouping: closings, by: \.accountID)
        let cal = Calendar.current
        let startOfToday = cal.startOfDay(for: today)
        return accounts.compactMap { account in
            guard let list = byAccount[account.id] else { return nil }
            // Two copies of one statement, or a statement read twice: one close a month.
            // A printed billing period always wins over an estimated/year-end-summary lastDate in the same month.
            var newestInMonth: [String: Closing] = [:]
            for c in list {
                let key = String(c.day.prefix(7))
                if let existing = newestInMonth[key] {
                    if existing.printed && !c.printed { continue }
                    if c.printed && !existing.printed { newestInMonth[key] = c; continue }
                }
                if (newestInMonth[key]?.day ?? "") < c.day { newestInMonth[key] = c }
            }
            let pairs = newestInMonth.values.sorted { $0.day < $1.day }.compactMap { closing -> (closing: Closing, date: Date)? in
                DateParsing.parse(closing.day, format: "yyyy-MM-dd").map { (closing, $0) }
            }
            guard let newest = pairs.last else { return nil }
            let printedCloses = pairs.filter(\.closing.printed).map(\.date)
            let closes = printedCloses.isEmpty ? pairs.map(\.date) : printedCloses
            let last = newest.date
            let day = closingDay(closes)
            var missing: [Date] = []
            var next = nextClose(after: last, day: day, printed: newest.closing.printed)
            while ready(next) <= startOfToday, missing.count <= quietAfter {
                missing.append(next)
                next = nextClose(after: next, day: day)
            }
            let state: State = missing.isEmpty ? .notYet : missing.count >= quietAfter ? .quiet
                : inDownloads.contains(account.id) ? .inDownloads : .ready
            return Due(accountID: account.id, account: account.name, lastHere: last, missing: missing,
                       upcoming: next, estimated: !newest.closing.printed, state: state)
        }
        .sorted { a, b in
            if a.isWaiting != b.isWaiting { return a.isWaiting }
            if (a.state == .quiet) != (b.state == .quiet) { return b.state == .quiet }
            return a.isWaiting ? (a.missing.first ?? a.upcoming) < (b.missing.first ?? b.upcoming) : a.upcoming < b.upcoming
        }
    }

    /// Whether to open the monthly check-in by itself: most accounts have a statement waiting, and one
    /// of them became ready after the check-in was last offered.
    static func shouldOffer(_ due: [Due], lastOffered: Date?) -> Bool {
        let followed = due.filter { $0.state != .quiet }
        let waiting = followed.filter(\.isWaiting)
        guard waiting.count >= 2, waiting.count * 2 >= followed.count,
              let newest = waiting.compactMap(\.missing.last).max() else { return false }
        return lastOffered.map { ready(newest) > $0 } ?? true
    }
}
