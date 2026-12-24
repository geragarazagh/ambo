// The models the composer offers and the effort levels each takes, as each provider's own CLI lists them now (every model
// the provider offers, read officially from the CLI, not a hand-picked list; new ones appear by
// themselves, removed ones go, and «Opus» moves to the newest Opus the day it ships). How the lists are read:
// ModelDiscovery.swift. Kept in <data>/models.json, so the picker has its models at once on every launch.
//
// - Claude: the CLI's own list (the Agent SDK's supportedModels, the same /model shows): aliases for the newest of each
//   family (opus, sonnet, haiku, fable, default), which the CLI resolves itself, so a chat on «opus» follows to the
//   next Opus with nothing changed here; then the older models by full id. Each with its effort levels (none for a
//   model that takes no effort, such as Haiku 4.5).
// - Antigravity: `agy models` lists one id per model and effort («gemini-4-neon-high»). The efforts fold into one
//   model; the newest of each family (the id without its version numbers: gemini-4-neon → gemini-neon) is offered under
//   the family's id, which the app resolves to the newest model's id when it starts a session (agy has no aliases),
//   so «Neon» moves to Gemini 5 Neon as Opus does; older versions stay under their own ids.
//
// Which models the picker shows and in what order is the user's (Settings ▸ Models, Settings.swift):
// ModelLineup below, kept in UserDefaults. A model new to the list comes unchecked at the end.
import Foundation

private enum Text {
    static let efforts = ["low": "Low", "medium": "Medium", "high": "High", "xhigh": "Extra High", "max": "Max", "ultra": "Ultra"]
}

struct ModelInfo: Sendable, Codable, Equatable {
    /// The app's id, stored in chats and the lineup: Claude's alias or full id as its CLI gives it; an Antigravity
    /// family's id (the newest of it) or a model's id.
    var id: String
    var name: String
    var provider: Provider
    /// Lowest first; empty: the model takes no effort.
    var efforts: [String]
    /// What the engine is given when it is not `id`: an Antigravity family's newest model.
    var wire: String? = nil
    /// The model an alias stands for today, as the CLI reports it (Claude's resolvedModel; Antigravity's newest id).
    var resolved: String? = nil
    /// The row follows the newest model of its family.
    var latest = false

    var engineID: String { wire ?? id }
}

enum Catalog {
    static let defaultModel = "opus"
    static let defaultEffort = "medium"
    /// Every effort level the CLIs know, lowest first: Claude's five; Codex adds «ultra» above max (its own words:
    /// «Maximum reasoning with automatic task delegation», codex-cli 0.177.0).
    static let allEfforts = ["low", "medium", "high", "xhigh", "max", "ultra"]
    /// The levels a model the CLI no longer lists is offered (Claude's and Antigravity's ranks; Codex's ultra only
    /// when its CLI lists it for a model).
    static let standInEfforts = ["low", "medium", "high", "xhigh", "max"]

    /// Every model both CLIs offer, Claude's first, each in its CLI's order.
    static var models: [ModelInfo] { ModelList.shared.models }
    /// A model by the id a chat or the lineup stores. An id no longer listed as such finds the row that runs it now:
    /// «gemini-4-neon», the id an earlier version stored, is the «gemini-neon» family while 4 is its newest;
    /// «claude-opus-5-5» is «opus» while the CLI resolves it so.
    static func model(_ id: String) -> ModelInfo? {
        let all = models
        return all.first { $0.id == id } ?? all.first { $0.wire == id } ?? all.first { $0.latest && $0.resolved == id }
    }
    /// The id a stored one stands for now (see `model`); an unknown id is its own.
    static func canonical(_ id: String) -> String { model(id)?.id ?? id }
    /// What the engine runs for a stored id.
    static func engineID(_ id: String) -> String { model(id)?.engineID ?? id }
    /// The model, or a stand-in under its own id for a chat on a model the CLI no longer lists, so its composer still
    /// shows what it runs on.
    /// A row of the chat's own provider first: an id stored bare that another provider's row later also takes (agy's id
    /// then «antigravity-…» with the bare one as its wire) is still that provider's model, not the other's.
    static func info(_ id: String, provider: Provider) -> ModelInfo {
        model(id, provider: provider) ?? ModelInfo(id: id, name: id, provider: provider, efforts: Catalog.standInEfforts)
    }
    /// The chat's model as `info` finds it, nil for one the catalog does not know: what its efforts are checked against.
    static func model(_ id: String, provider: Provider) -> ModelInfo? {
        let m = model(id)
        if let m, m.provider == provider { return m }
        return models.first { $0.provider == provider && $0.wire == id } ?? m
    }
    static func models(of p: Provider) -> [ModelInfo] { models.filter { $0.provider == p } }
    static func name(of p: Provider) -> String { NewChatActions.providerName(p.rawValue) }
    static func effortName(_ e: String) -> String { Text.efforts[e] ?? e.capitalized }

    /// An effort the model takes: the same one, else the highest it has below it (max on a Gemini model becomes
    /// xhigh); "" for a model that takes none.
    static func effort(_ e: String, for model: ModelInfo) -> String {
        guard let lowest = model.efforts.first else { return "" }
        if model.efforts.contains(e) { return e }
        let all = Catalog.allEfforts
        guard let rank = all.firstIndex(of: e) else { return model.efforts.contains(defaultEffort) ? defaultEffort : lowest }
        return model.efforts.last { (all.firstIndex(of: $0) ?? 0) <= rank } ?? lowest
    }

    /// The model and effort a new chat starts with: the last ones used, while that model is shown in the picker; a
    /// hidden one gives way to the first shown model (a new chat should not start on a model taken off the list).
    static var lastUsed: (model: ModelInfo, effort: String) {
        let d = UserDefaults.standard
        let shown = visible
        let wanted = canonical(d.string(forKey: "lastModel") ?? defaultModel)
        let m = shown.first { $0.id == wanted } ?? shown[0]
        return (m, effort(lastEffort, for: m))
    }
    static var lastEffort: String { UserDefaults.standard.string(forKey: "lastEffort") ?? defaultEffort }
    static func remember(model: String, effort: String) {
        // A model marked «New» loses the mark once it is used.
        var p = prefs
        if p.fresh.removeValue(forKey: canonical(model)) != nil { prefs = p }
        UserDefaults.standard.set(model, forKey: "lastModel")
        // Haiku takes no effort: kept as «», it made the next chats Medium.
        if !effort.isEmpty { UserDefaults.standard.set(effort, forKey: "lastEffort") }
    }

    // MARK: the user's lineup

    /// Posted (object nil) when the lineup or the list of models changes; every open composer rebuilds its picker.
    static let lineupChanged = Notification.Name("ambo.Catalog.lineupChanged")

    /// The lineup as stored. Setting it saves and tells every window. Read the first time after the change,
    /// the old keys are carried over and the new ones written (ModelLineup.read).
    static var lineup: ModelLineup {
        get {
            let d = UserDefaults.standard
            let l = ModelLineup.read({ d.object(forKey: $0) }, canonical: canonical)
            if d.object(forKey: ModelLineup.shownKey) == nil { save(l) }
            return l
        }
        set {
            save(newValue)
            NotificationCenter.default.post(name: lineupChanged, object: nil)
        }
    }
    private static func save(_ l: ModelLineup) {
        let d = UserDefaults.standard
        // Ids the list lost stay in the order and the shown set: a model that comes back (a CLI that failed to list it
        // once) keeps its place and its box.
        let listed = l.arranged(models).map(\.id)
        d.set(listed + l.order.filter { !listed.contains($0) }, forKey: ModelLineup.orderKey)
        d.set(l.shown.sorted(), forKey: ModelLineup.shownKey)
        d.removeObject(forKey: ModelLineup.legacyHiddenKey)
    }
    /// Every model, in the user's order.
    static var arranged: [ModelInfo] { lineup.arranged(models) }
    /// The models the picker offers, in the user's order; never empty.
    static var visible: [ModelInfo] { lineup.visible(models) }
    /// The picker for a chat on `current`: grouped by provider in the user's provider order or one list (prefs), the chat's own
    /// model always among them.
    static func sections(current: String?) -> [ModelLineup.Section] {
        lineup.sections(models, current: current.map(canonical), prefs: prefs)
    }
    /// The picker's models in the picker's order (grouped: provider by provider): what the iPhone gets, and what the Dock
    /// menu and Quick Actions take each provider's first model from.
    static var picker: [ModelInfo] { sections(current: nil).flatMap(\.models) }
    /// Every model in the order Settings ▸ Models lists it.
    static var listed: [ModelInfo] { lineup.listed(models, prefs: prefs) }

    /// How the picker is organised and what a newer model does (ComposerPicker.swift). Setting it saves and tells every
    /// window.
    static var prefs: PickerPrefs {
        get { PickerPrefs.read { UserDefaults.standard.object(forKey: $0) } }
        set {
            newValue.write { UserDefaults.standard.set($0, forKey: $1) }
            NotificationCenter.default.post(name: lineupChanged, object: nil)
        }
    }
}

/// Which models the composer's picker shows and in what order: the order as ids, and the ids checked. Pure, so the
/// composer harness checks it with any catalog.
struct ModelLineup: Equatable, Sendable {
    var order: [String] = []
    var shown: Set<String> = []

    // nosemgrep (the name of a settings key, not a secret)
    static let orderKey = "modelOrder", shownKey = "shownModels"
    /// Earlier versions kept the ids hidden, and a model new to the fixed list came shown.
    // nosemgrep (the name of a settings key, not a secret)
    static let legacyHiddenKey = "hiddenModels"
    /// The seven the picker offered in earlier versions, in that order; all shown unless hidden.
    static let legacy = ["fable", "opus", "sonnet", "haiku", "gemini-4-carbon", "gemini-4-neon", "gemini-4-hydrogen"]

    /// The lineup from stored keys. Earlier versions had no shown set: every one of the seven not hidden was
    /// shown, in the stored order with the rest after it; so the picker is the same after the change. Old ids become
    /// the rows that run them now (gemini-4-neon → gemini-neon).
    static func read(_ value: (String) -> Any?, canonical: (String) -> String) -> ModelLineup {
        func ids(_ key: String) -> [String]? { (value(key) as? [String]).map { unique($0.map(canonical)) } }
        if let shown = ids(shownKey) { return ModelLineup(order: ids(orderKey) ?? [], shown: Set(shown)) }
        let hidden = Set(ids(legacyHiddenKey) ?? [])
        let old = unique(legacy.map(canonical))
        let order = unique((ids(orderKey) ?? []) + old)
        return ModelLineup(order: order, shown: Set(old.filter { !hidden.contains($0) }))
    }
    private static func unique(_ a: [String]) -> [String] {
        var seen = Set<String>()
        return a.filter { seen.insert($0).inserted }
    }

    /// provider nil: one list with no header (PickerLayout.oneList).
    struct Section { let provider: Provider?; let models: [ModelInfo] }

    /// Every listed model once, in the user's order. A model the list gained after the user arranged it is in no stored order, so
    /// it comes at the end, in its CLI's order; an id the list lost is skipped.
    func arranged(_ all: [ModelInfo]) -> [ModelInfo] {
        var seen = Set<String>()
        var out: [ModelInfo] = []
        for id in order where !seen.contains(id) {
            if let m = all.first(where: { $0.id == id }) { out.append(m); seen.insert(id) }
        }
        return out + all.filter { !seen.contains($0.id) }
    }

    func isShown(_ id: String) -> Bool { shown.contains(id) }

    /// The checked models in the user's order. Never empty: were none checked (a list that lost them all, a hand-edited
    /// default), the first one is shown, so a new chat always has a model.
    func visible(_ all: [ModelInfo]) -> [ModelInfo] {
        let a = arranged(all)
        let v = a.filter { shown.contains($0.id) }
        return v.isEmpty ? Array(a.prefix(1)) : v
    }

    /// Whether the box of `id` may change to `shown`: the last shown model cannot be unchecked.
    func canSet(_ id: String, shown s: Bool, in all: [ModelInfo]) -> Bool {
        guard !s, shown.contains(id) else { return true }
        return visible(all).contains { $0.id != id }
    }

    /// Checks or unchecks a model; false (and nothing changed) when it would leave no model shown.
    @discardableResult mutating func setShown(_ id: String, _ s: Bool, in all: [ModelInfo]) -> Bool {
        guard canSet(id, shown: s, in: all) else { return false }
        if s { shown.insert(id) } else { shown.remove(id) }
        return true
    }
}

// MARK: - the lists as the CLIs give them

enum ModelParse {
    /// Claude Code's answer to the `initialize` control request (stream-json): the line whose response carries
    /// `models`, each {value, resolvedModel, displayName, supportedEffortLevels?}. nil when there is none or it is empty.
    static func claude(_ output: Data) -> [ModelInfo]? {
        for line in output.split(separator: UInt8(ascii: "\n")) {
            guard let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any], o["type"] as? String == "control_response",
                  let r = (o["response"] as? [String: Any])?["response"] as? [String: Any], let list = r["models"] as? [[String: Any]]
            else { continue }
            let models = list.compactMap { m -> ModelInfo? in
                guard let value = m["value"] as? String, !value.isEmpty else { return nil }
                let resolved = m["resolvedModel"] as? String
                let alias = resolved.map { $0 != value } ?? false
                return ModelInfo(id: value, name: m["displayName"] as? String ?? value, provider: .claude,
                                 efforts: ranked(m["supportedEffortLevels"] as? [String] ?? []),
                                 resolved: alias ? resolved : nil,
                                 // «default» is the CLI's recommended model, not a family.
                                 latest: alias && value != "default")
            }
            return models.isEmpty ? nil : models
        }
        return nil
    }

    /// `agy models`: «id<TAB>name» a line (a status line without a tab is skipped), one per model and effort
    /// («gemini-4-neon-high<TAB>Gemini 4 Neon (High)»). nil when no line parses.
    static func antigravity(_ output: Data) -> [ModelInfo]? {
        struct Base { var id: String; var name: String; var efforts: [String] }
        var bases: [Base] = []
        for line in String(decoding: output, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, !parts[0].isEmpty, !parts[0].contains(" ") else { continue }
            var (id, name, effort) = (parts[0], parts[1], String?.none)
            // An effort variant only when the id and the name both say so: «-high» and «(High)».
            for e in Catalog.allEfforts where id.hasSuffix("-" + e) {
                guard let open = name.range(of: " (", options: .backwards), name.hasSuffix(")"),
                      name[open.upperBound...].dropLast().lowercased() == e else { continue }
                id = String(id.dropLast(e.count + 1))
                name = String(name[..<open.lowerBound])
                effort = e
                break
            }
            if let i = bases.firstIndex(where: { $0.id == id }) {
                if let effort { bases[i].efforts.append(effort) }
            } else {
                bases.append(Base(id: id, name: name, efforts: effort.map { [$0] } ?? []))
            }
        }
        guard !bases.isEmpty else { return nil }

        // Families: the id without its version numbers. The newest (highest version) is offered under the family's
        // id unless that is some model's own id; older ones under their own.
        let ids = Set(bases.map(\.id))
        // A version token is whole or dotted («3», «3.1»): with whole numbers alone, gemini-3.1-pro never joined its family
        // and the family row stayed on gemini-3-pro.
        func number(_ t: String) -> [Int]? {
            let parts = t.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
            return parts.contains(nil) ? nil : parts.compactMap { $0 }
        }
        func family(_ id: String) -> (key: String, version: [Int])? {
            let tokens = id.split(separator: "-").map(String.init)
            let version = tokens.flatMap { number($0) ?? [] }
            guard !version.isEmpty else { return nil }
            let key = tokens.filter { number($0) == nil }.joined(separator: "-")
            return ids.contains(key) || key.isEmpty ? nil : (key, version)
        }
        var out: [ModelInfo] = []
        var done = Set<String>()
        for b in bases where !done.contains(b.id) {
            guard let f = family(b.id) else {
                out.append(ModelInfo(id: b.id, name: b.name, provider: .gemini, efforts: ranked(b.efforts)))
                done.insert(b.id)
                continue
            }
            let members = bases.filter { family($0.id)?.key == f.key }
                .sorted { (family($0.id)?.version ?? []).lexicographicallyPrecedes(family($1.id)?.version ?? []) }
                .reversed()
            for (i, m) in members.enumerated() {
                done.insert(m.id)
                out.append(i == 0
                    ? ModelInfo(id: f.key, name: m.name, provider: .gemini, efforts: ranked(m.efforts), wire: m.id, resolved: m.id, latest: true)
                    : ModelInfo(id: m.id, name: m.name, provider: .gemini, efforts: ranked(m.efforts)))
            }
        }
        return out
    }

    /// The `model/list` answer of `codex app-server` (codex-cli 0.177.0, measured: answers without a sign-in):
    /// data[{id, model, displayName, hidden, supportedReasoningEfforts[{reasoningEffort}], isDefault}], the CLI's own
    /// order. Asked with includeHidden, so the older models Codex still serves come too (its default answer is only its
    /// picker's three); the ones it marks hidden (internal: auto-review, unreleased) are left out. Families as Antigravity's: the id without
    /// its version numbers (gpt-6.2-sol → gpt-sol); the newest of a family is offered under the family's id and resolved
    /// to the model's own id when a turn starts, so «Sol» moves to the next Sol the day Codex lists it; older versions
    /// stay under their own ids. nil when the answer has no list.
    static func codex(_ result: [String: Any]) -> [ModelInfo]? {
        guard let data = result["data"] as? [[String: Any]] else { return nil }
        struct Base { var id: String; var name: String; var efforts: [String] }
        let bases: [Base] = data.compactMap { m in
            guard let id = m["model"] as? String ?? m["id"] as? String, !id.isEmpty, m["hidden"] as? Bool != true else { return nil }
            let efforts = (m["supportedReasoningEfforts"] as? [[String: Any]] ?? []).compactMap { $0["reasoningEffort"] as? String }
            return Base(id: id, name: m["displayName"] as? String ?? id, efforts: efforts)
        }
        let ids = Set(bases.map(\.id))
        func family(_ id: String) -> (key: String, version: [Int])? {
            let tokens = id.split(separator: "-").map(String.init)
            let isVersion = { (t: String) in !t.isEmpty && t.allSatisfy { $0.isNumber || $0 == "." } && t.first?.isNumber == true }
            let version = tokens.filter(isVersion).flatMap { $0.split(separator: ".").compactMap { Int($0) } }
            guard !version.isEmpty else { return nil }
            let key = tokens.filter { !isVersion($0) }.joined(separator: "-")
            return ids.contains(key) || key.isEmpty ? nil : (key, version)
        }
        var out: [ModelInfo] = []
        var done = Set<String>()
        for b in bases where !done.contains(b.id) {
            guard let f = family(b.id) else {
                out.append(ModelInfo(id: b.id, name: b.name, provider: .codex, efforts: ranked(b.efforts)))
                done.insert(b.id)
                continue
            }
            let members = bases.filter { family($0.id)?.key == f.key }
                .sorted { (family($0.id)?.version ?? []).lexicographicallyPrecedes(family($1.id)?.version ?? []) }
                .reversed()
            for (i, m) in members.enumerated() {
                done.insert(m.id)
                out.append(i == 0
                    ? ModelInfo(id: f.key, name: m.name, provider: .codex, efforts: ranked(m.efforts), wire: m.id, resolved: m.id, latest: true)
                    : ModelInfo(id: m.id, name: m.name, provider: .codex, efforts: ranked(m.efforts)))
            }
        }
        return out
    }

    private static func ranked(_ efforts: [String]) -> [String] {
        let all = Catalog.allEfforts
        var seen = Set<String>()
        return efforts.filter { seen.insert($0).inserted }
            .sorted { (all.firstIndex(of: $0) ?? all.count) < (all.firstIndex(of: $1) ?? all.count) }
    }
}

// MARK: - the lists kept

/// Both providers' last lists, kept in <data>/models.json (AMBO_MODELS_DIR for tests). Before a provider's first list
/// ever arrives, its seed stands in: the seven the picker had in earlier versions, as aliases, replaced a second later.
final class ModelList: @unchecked Sendable { // every stored property is read and written under `lock`
    static let shared = ModelList()

    struct Kept: Codable, Equatable, Sendable { var fetched: Date; var models: [ModelInfo] }
    private struct File: Codable { var claude: Kept?; var antigravity: Kept?; var codex: Kept? }

    private let lock = NSLock()
    private var claude: Kept?
    private var antigravity: Kept?
    /// Codex has no seed: until its CLI lists models for a signed-in account, Codex is not offered.
    private var codex: Kept?
    private let file: URL?

    static var defaultFile: URL {
        let dir = ProcessInfo.processInfo.environment["AMBO_MODELS_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? Store.root
        return dir.appendingPathComponent("models.json")
    }

    init(file: URL? = ModelList.defaultFile) {
        self.file = file
        if let file, let d = try? Data(contentsOf: file), let f = try? Self.decoder.decode(File.self, from: d) {
            // An empty list in a damaged file is no list: with no model at all the app ended at every launch.
            claude = f.claude.flatMap { $0.models.isEmpty ? nil : $0 }
            antigravity = f.antigravity.flatMap { $0.models.isEmpty ? nil : $0 }
            codex = f.codex
        }
    }

    private static let seedClaude: [ModelInfo] = [("fable", "Fable"), ("opus", "Opus"), ("sonnet", "Sonnet"), ("haiku", "Haiku")].map {
        ModelInfo(id: $0.0, name: $0.1, provider: .claude, efforts: Catalog.standInEfforts, latest: true)
    }
    private static let seedAntigravity: [ModelInfo] = [("carbon", ["low", "medium", "high"]), ("neon", ["low", "medium", "high", "xhigh"]),
                                                      ("hydrogen", ["low", "medium", "high", "xhigh"])].map {
        ModelInfo(id: "gemini-\($0.0)", name: "Gemini 4 \($0.0.capitalized)", provider: .gemini, efforts: $0.1,
                  wire: "gemini-4-\($0.0)", resolved: "gemini-4-\($0.0)", latest: true)
    }

    /// Antigravity's list, then Claude's, then Codex's (Provider's order). An Antigravity id that is also a Claude id (an older Claude model
    /// both serve) gets «antigravity-» before it, so an id names one row; the engine is still given agy's own id. A
    /// Codex id taken by either gets «codex-» the same way.
    var models: [ModelInfo] {
        lock.lock()
        defer { lock.unlock() }
        let c = claude?.models ?? Self.seedClaude
        let taken = Set(c.map(\.id))
        let a = (antigravity?.models ?? Self.seedAntigravity).map { m -> ModelInfo in
            guard taken.contains(m.id) else { return m }
            var r = m
            r.wire = m.engineID
            r.id = "antigravity-" + m.id
            return r
        }
        let all = a + c
        let used = Set(all.map(\.id))
        let x = (codex?.models ?? []).map { m -> ModelInfo in
            guard used.contains(m.id) else { return m }
            var r = m
            r.wire = m.engineID
            r.id = "codex-" + m.id
            return r
        }
        return all + x
    }

    func fetched(_ p: Provider) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        return kept(p)?.fetched
    }

    /// Under `lock`.
    private func kept(_ p: Provider) -> Kept? {
        switch p {
        case .claude: claude
        case .gemini: antigravity
        case .codex: codex
        }
    }

    /// A provider's new list; true when it differs from the one kept (the date aside). Saved either way.
    @discardableResult func set(_ p: Provider, _ list: [ModelInfo], at date: Date = Date()) -> Bool {
        lock.lock()
        let old = kept(p)?.models
        let new = Kept(fetched: date, models: list)
        switch p {
        case .claude: claude = new
        case .gemini: antigravity = new
        case .codex: codex = new
        }
        let f = File(claude: claude, antigravity: antigravity, codex: codex)
        lock.unlock()
        if let file, let d = try? Self.encoder.encode(f) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? d.write(to: file, options: .atomic)
        }
        return old != list
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}
