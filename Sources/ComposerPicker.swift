// How the composer's model picker is organised and what a newer model does to it (the card's
// «Settings ▸ Models»; one list with a section per provider): (1) per
// provider, which models show and in what order (ModelLineup: the boxes and the order); (2) the picker grouped by
// provider in an order the user sets, or one list mixed freely, as the system's «Notification grouping» offers; (3) a newer
// model of a family (Opus 5.6 after 5.5) replaces the older one in place (the default), comes in
// beside it marked «New», or only joins the list unchecked. Kept in UserDefaults beside the lineup; pure where it can be,
// so the composer harness checks it. Settings ▸ Models (ModelsSettings.swift), `ambo-cli models` and the iPhone (over
// the wire: Frame.pickerLayout, RemoteModel.fresh) all read and edit these.
import Foundation

/// Grouped by provider (one header each, the user's provider order) or one list in the user's order with no headers.
enum PickerLayout: String, Sendable, CaseIterable { case byProvider = "provider", oneList = "list" }

/// What a newer model of a family does to the picker.
enum NewModelRule: String, Sendable, CaseIterable {
    /// The family's row moves to the newest by itself (the CLI's alias, or the newest Antigravity/Codex version); the
    /// older version joins the list unchecked. What the app did before this setting.
    case replace
    /// The newest comes in shown, just before the older version, marked «New» until it is first used; the row the user had
    /// stays on the older version.
    case addAsNew = "new"
    /// The newest joins the list unchecked, just before the older version; the picker does not change.
    case addUnchecked = "unchecked"
}

struct PickerPrefs: Equatable, Sendable {
    var layout: PickerLayout = .byProvider
    /// Provider order in the grouped picker; providers missing here follow in Provider.allCases order.
    var providers: [Provider] = Provider.allCases
    var rule: NewModelRule = .replace
    /// Models marked «New» and when they came; the mark goes once the model is used, or after `freshDays`.
    var fresh: [String: Date] = [:]

    // nosemgrep (the name of a settings key, not a secret)
    static let layoutKey = "pickerLayout", providersKey = "providerOrder", ruleKey = "newModels", freshKey = "freshModels"
    static let freshDays: Double = 14

    var orderedProviders: [Provider] { providers + Provider.allCases.filter { !providers.contains($0) } }

    func isFresh(_ id: String, now: Date = Date()) -> Bool {
        guard let d = fresh[id] else { return false }
        return now.timeIntervalSince(d) < Self.freshDays * 86_400
    }

    /// The prefs as stored; until the person orders the providers themselves, they come in Provider's own order.
    static func read(_ value: (String) -> Any?) -> PickerPrefs {
        var p = PickerPrefs()
        if let s = value(layoutKey) as? String, let l = PickerLayout(rawValue: s) { p.layout = l }
        if let a = value(providersKey) as? [String] { p.providers = a.compactMap(Provider.init(rawValue:)) }
        if let s = value(ruleKey) as? String, let r = NewModelRule(rawValue: s) { p.rule = r }
        if let f = value(freshKey) as? [String: Date] { p.fresh = f }
        return p
    }

    func write(_ set: (Any, String) -> Void) {
        set(layout.rawValue, Self.layoutKey)
        set(providers.map(\.rawValue), Self.providersKey)
        set(rule.rawValue, Self.ruleKey)
        set(fresh, Self.freshKey)
    }
}

extension ModelLineup {
    /// Every listed model in the order Settings ▸ Models lists it: provider by provider in the user's provider order with the
    /// order inside each, or the one order.
    func listed(_ all: [ModelInfo], prefs: PickerPrefs) -> [ModelInfo] {
        let a = arranged(all)
        guard prefs.layout == .byProvider else { return a }
        return prefs.orderedProviders.flatMap { p in a.filter { $0.provider == p } }
    }

    /// The picker as `prefs` lays it out: the shown models plus `current` where it stands in the user's order even when
    /// unchecked (a chat on a hidden model keeps working and shows what it runs on), a section per provider in the user's
    /// provider order, or one list in the user's order (provider nil: no header).
    func sections(_ all: [ModelInfo], current: String?, prefs: PickerPrefs) -> [Section] {
        let v = Set(visible(all).map(\.id))
        let list = listed(all, prefs: prefs).filter { v.contains($0.id) || $0.id == current }
        switch prefs.layout {
        case .oneList:
            return list.isEmpty ? [] : [Section(provider: nil, models: list)]
        case .byProvider:
            return prefs.orderedProviders.compactMap { p in
                let m = list.filter { $0.provider == p }
                return m.isEmpty ? nil : Section(provider: p, models: m)
            }
        }
    }

    /// Moves `id` in the whole order to just before `before`, else just after `after`, else after the last model of its
    /// own provider. One call serves both layouts: in the grouped list a row moves among its provider's rows (the
    /// others' places in the order do not matter there), in one list anywhere.
    mutating func move(_ id: String, before: String? = nil, after: String? = nil, in all: [ModelInfo]) {
        var ids = arranged(all).map(\.id)
        guard let from = ids.firstIndex(of: id), id != before, id != after else { return }
        ids.remove(at: from)
        if let before, let to = ids.firstIndex(of: before) {
            ids.insert(id, at: to)
        } else if let after, let to = ids.firstIndex(of: after) {
            ids.insert(id, at: to + 1)
        } else if let p = all.first(where: { $0.id == id })?.provider,
                  let last = ids.lastIndex(where: { i in all.first { $0.id == i }?.provider == p }) {
            ids.insert(id, at: last + 1)
        } else {
            ids.append(id)
        }
        order = ids
    }

    /// A provider's fresh list against the one it replaces, by `rule`. A family whose newest moved (the row's resolved
    /// model changed: «opus» from claude-opus-5-5 to claude-opus-5-6) and a family never seen before are the new models;
    /// returns the lineup to keep and the ids to mark «New». The first list a provider ever gives changes nothing here.
    func absorbing(old: [ModelInfo], new: [ModelInfo], rule: NewModelRule) -> (lineup: ModelLineup, fresh: [String]) {
        guard !old.isEmpty else { return (self, []) }
        var l = self
        var fresh: [String] = []
        // His whole order as stored (other providers' ids included, untouched), then this provider's ids it lacks.
        var ids = order
        for m in arranged(old) + new where !ids.contains(m.id) { ids.append(m.id) }
        let oldByID = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for m in new {
            if let was = oldByID[m.id] {
                // A family row whose newest moved.
                guard m.latest, let before = was.resolved ?? was.wire, let now = m.resolved, before != now else { continue }
                // The older version under its own id: the row the CLI now lists for it, else a stand-in by that id.
                let pinned = new.first { $0.id == before || $0.wire == before }?.id ?? before
                switch rule {
                case .replace:
                    continue
                case .addAsNew, .addUnchecked:
                    let wasShown = l.shown.contains(m.id)
                    ids.removeAll { $0 == pinned }
                    if let at = ids.firstIndex(of: m.id) { ids.insert(pinned, at: at + 1) }
                    if wasShown { l.shown.insert(pinned) }
                    if rule == .addAsNew {
                        l.shown.insert(m.id)
                        fresh.append(m.id)
                    } else {
                        l.shown.remove(m.id)
                    }
                }
            } else if rule == .addAsNew,
                      // Not the older version of a family that moved (it was listed before, under the family's row).
                      !old.contains(where: { o in [o.resolved, o.wire].contains { $0 != nil && ($0 == m.id || $0 == m.wire) } }) {
                // A family or model never listed before: shown and marked, at the end of its provider.
                ids.removeAll { $0 == m.id }
                let last = ids.lastIndex { i in (new.first { $0.id == i } ?? oldByID[i])?.provider == m.provider }
                ids.insert(m.id, at: last.map { $0 + 1 } ?? ids.endIndex)
                l.shown.insert(m.id)
                fresh.append(m.id)
            }
        }
        l.order = ids
        return (l, fresh)
    }
}

/// Words shared by the picker, Settings ▸ Models and the iPhone.
enum ModelsText {
    /// The mark on a model brought in by NewModelRule.addAsNew (Apple's own badge word, as the App Store and Settings use it).
    static let new = "New"
}
