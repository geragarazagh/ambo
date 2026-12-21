import Foundation

// The picker's layout and the rule for newer models (ComposerPicker.swift, Settings ▸ Models, 2026-12-13): sections
// grouped in the user's provider order or one list, the list Settings shows, a move before or after a model or to the end of
// its provider, the provider order read back or derived for a Mac that never stored one, and a family whose
// newest moved (opus 5.5 → 5.6) under each rule: replace (the row follows; the older version comes unchecked), add as
// new (the older version keeps the user's box and place, the newest shown just before it and marked), add unchecked (the same
// with the newest unchecked); a family never seen before; the first list a provider gives changes nothing.
extension Harness {
    func checkPicker() {
        func m(_ id: String, _ p: Provider, resolved: String? = nil) -> ModelInfo {
            ModelInfo(id: id, name: id, provider: p, efforts: [], resolved: resolved, latest: resolved != nil)
        }
        let all = [m("fable", .claude, resolved: "f52"), m("opus", .claude, resolved: "o55"), m("sonnet", .claude, resolved: "s55"),
                   m("gemini-neon", .gemini, resolved: "n4"), m("gemini-carbon", .gemini, resolved: "c4"), m("gpt-sol", .codex, resolved: "g62")]
        let l = ModelLineup(order: ["fable", "gemini-carbon", "sonnet", "gemini-neon", "opus", "gpt-sol"],
                            shown: ["fable", "gemini-carbon", "sonnet", "gemini-neon", "gpt-sol"])
        let names = { (s: [ModelLineup.Section]) in s.map { ($0.provider?.rawValue ?? "-") + ":" + $0.models.map(\.id).joined(separator: ",") } }
        var prefs = PickerPrefs()
        check("picker: grouped, by name", names(l.sections(all, current: nil, prefs: prefs)),
              ["gemini:gemini-carbon,gemini-neon", "claude:fable,sonnet", "codex:gpt-sol"])
        prefs.providers = [.codex]
        check("picker: Codex first, the rest after", names(l.sections(all, current: nil, prefs: prefs)),
              ["codex:gpt-sol", "gemini:gemini-carbon,gemini-neon", "claude:fable,sonnet"])
        prefs.layout = .oneList
        check("picker: one list in his order", names(l.sections(all, current: nil, prefs: prefs)),
              ["-:fable,gemini-carbon,sonnet,gemini-neon,gpt-sol"])
        check("picker: a chat's hidden model stays", names(l.sections(all, current: "opus", prefs: prefs)),
              ["-:fable,gemini-carbon,sonnet,gemini-neon,opus,gpt-sol"])
        var k = l
        k.move("opus", before: "fable", in: all)
        check("move: before a model", k.order, ["opus", "fable", "gemini-carbon", "sonnet", "gemini-neon", "gpt-sol"])
        k = l
        k.move("fable", before: nil, in: all)
        check("move: end of its provider", k.order, ["gemini-carbon", "sonnet", "gemini-neon", "opus", "fable", "gpt-sol"])
        k = l
        k.move("fable", after: "gpt-sol", in: all)
        check("move: after a model (the end of one list)", k.order, ["gemini-carbon", "sonnet", "gemini-neon", "opus", "gpt-sol", "fable"])
        k = l
        k.move("fable", before: "fable", in: all)
        check("move: onto itself changes nothing", k == l, true)
        prefs = PickerPrefs(layout: .byProvider, providers: [.codex, .gemini])
        check("listed: grouped, hidden ones too", l.listed(all, prefs: prefs).map(\.id),
              ["gpt-sol", "gemini-carbon", "gemini-neon", "fable", "sonnet", "opus"])
        prefs.layout = .oneList
        check("listed: one list is his order", l.listed(all, prefs: prefs).map(\.id), l.arranged(all).map(\.id))
        var stored: [String: Any] = [:]
        var p2 = PickerPrefs(layout: .oneList, providers: [.codex, .claude], rule: .addAsNew)
        p2.fresh = ["opus": Date(timeIntervalSince1970: 0)]
        p2.write { stored[$1] = $0 }
        check("prefs: kept and read back", PickerPrefs.read { stored[$0] }, p2)
        let bare = PickerPrefs.read { _ in nil }
        check("prefs: defaults", [bare.layout.rawValue, bare.rule.rawValue, bare.orderedProviders.map(\.rawValue).joined(separator: ",")],
              ["provider", "replace", "gemini,claude,codex"])
        check("providers: by the names on screen", Provider.allCases.map(Catalog.name(of:)), Provider.allCases.map(Catalog.name(of:)).sorted())
        check("prefs: provider order filled", p2.orderedProviders, [Provider.codex, .claude, .gemini])
        check("prefs: mark expires", p2.isFresh("opus"), false)

        // Opus 5.6 ships: the CLI's «opus» now resolves to it and lists 5.5 by its own id.
        let shown = ModelLineup(order: ["fable", "opus", "sonnet"], shown: ["fable", "opus"])
        let old = [m("fable", .claude, resolved: "f52"), m("opus", .claude, resolved: "claude-opus-5-5"), m("sonnet", .claude, resolved: "s55")]
        let new = [m("fable", .claude, resolved: "f52"), m("opus", .claude, resolved: "claude-opus-5-6"), m("sonnet", .claude, resolved: "s55"),
                   m("claude-opus-5-5", .claude)]
        var r = shown.absorbing(old: old, new: new, rule: .replace)
        check("replace: the row follows, the older one at the end unchecked", [r.lineup.order.joined(separator: ","), r.lineup.shown.sorted().joined(separator: ","), r.fresh.joined()],
              ["fable,opus,sonnet,claude-opus-5-5", "fable,opus", ""])
        r = shown.absorbing(old: old, new: new, rule: .addAsNew)
        check("add as new: newest shown before the older, which keeps his box", [r.lineup.order.joined(separator: ","), r.lineup.shown.sorted().joined(separator: ","), r.fresh.joined()],
              ["fable,opus,claude-opus-5-5,sonnet", "claude-opus-5-5,fable,opus", "opus"])
        r = shown.absorbing(old: old, new: new, rule: .addUnchecked)
        check("add unchecked: newest unchecked, the older keeps his box", [r.lineup.order.joined(separator: ","), r.lineup.shown.sorted().joined(separator: ","), r.fresh.joined()],
              ["fable,opus,claude-opus-5-5,sonnet", "claude-opus-5-5,fable", ""])
        // Another provider's ids in the user's order stay where they were.
        let mixed = ModelLineup(order: ["gemini-carbon", "fable", "gemini-neon", "opus", "sonnet"], shown: ["fable", "opus", "gemini-carbon"])
        r = mixed.absorbing(old: old, new: new, rule: .addAsNew)
        check("add as new: other providers keep their places", r.lineup.order,
              ["gemini-carbon", "fable", "gemini-neon", "opus", "claude-opus-5-5", "sonnet"])
        let hidden = ModelLineup(order: ["fable", "opus", "sonnet"], shown: ["fable"])
        r = hidden.absorbing(old: old, new: new, rule: .addAsNew)
        check("add as new: a hidden family still brings the newest in", [r.lineup.shown.sorted().joined(separator: ","), r.fresh.joined()], ["fable,opus", "opus"])
        // A family never listed before, beside the move above.
        let krypton = new + [m("gemini-krypton", .gemini, resolved: "k5")]
        r = shown.absorbing(old: old, new: krypton, rule: .addAsNew)
        check("add as new: a new family shown and marked", [r.lineup.shown.contains("gemini-krypton") ? "shown" : "hidden", r.fresh.joined(separator: ",")],
              ["shown", "opus,gemini-krypton"])
        r = shown.absorbing(old: old, new: krypton, rule: .replace)
        check("replace: a new family comes unchecked", [r.lineup.shown.contains("gemini-krypton") ? "shown" : "hidden", r.fresh.joined()], ["hidden", ""])
        r = shown.absorbing(old: [], new: new, rule: .addAsNew)
        check("first list: nothing changes", [r.lineup == shown ? "same" : "changed", r.fresh.joined()], ["same", ""])
    }
}
