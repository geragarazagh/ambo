// Recently Deleted's keeping time (Settings ▸ Chats ▸ Keep deleted chats): a day, a week, 30 days (Messages', Notes' and Photos' own,
// the default) or for ever, until the user deletes a chat there by hand. Counted from each chat's `deletedAt`, so a change holds for
// the chats already there; one that would delete some of them at once asks first. What the list is: Store.swift and Sidebar.swift.
import AppKit

enum KeepDeleted: Int, CaseIterable, Sendable {
    case day = 1, week = 7, month = 30, forever = 0
    // nosemgrep (the name of a settings key, not a secret)
    static let defaultsKey = "keepDeletedDays"
    static var current: KeepDeleted {
        get { (UserDefaults.standard.object(forKey: defaultsKey) as? Int).flatMap(KeepDeleted.init(rawValue:)) ?? .month }
        // nosemgrep (a setting of the app, not sensitive data)
        set { UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey) }
    }
    static let changed = Notification.Name("ambo.keepDeleted.changed")
    /// Sets it and deletes for good what is over by it. The caller asks first (`Chats.due`).
    @MainActor static func set(_ k: KeepDeleted) {
        current = k
        Chats.shared.eraseDue()
        NotificationCenter.default.post(name: changed, object: nil)
    }
    /// The command's word: 1, 7, 30 or forever.
    var word: String { self == .forever ? "forever" : String(rawValue) }
    init?(word: String) {
        guard let k = KeepDeleted.allCases.first(where: { $0.word == word }) else { return nil }
        self = k
    }
    var title: String {
        switch self {
        case .day: "1 Day"
        case .week: "7 Days"
        case .month: "30 Days"
        case .forever: "Forever"
        }
    }
    /// The line over the list.
    var note: String {
        switch self {
        case .forever: "Kept until you delete them here."
        case .day: "Permanently deleted after 1 day."
        case .week, .month: "Permanently deleted after \(rawValue) days."
        }
    }

    /// When a chat in Recently Deleted goes for good; nil: never by itself.
    func due(_ c: Chat) -> Date? { self == .forever ? nil : c.deletedAt?.addingTimeInterval(Double(rawValue) * 86_400) }

    /// The days it has left there, the last one counted whole, as Messages shows them in the row: «29 days».
    func left(_ c: Chat, now: Date = Date()) -> String? {
        guard let due = due(c) else { return nil }
        let n = max(1, Int((due.timeIntervalSince(now) / 86_400).rounded(.up)))
        return n == 1 ? "1 day" : "\(n) days"
    }
}
