import AppKit

// The model lineup (Settings ▸ Models) and the lists it is drawn from. The CLIs' lists as parsed from what each CLI
// printed (fixtures/: Claude Code's initialize answer trimmed to its models, `agy models`): aliases with
// their resolved ids, efforts folded, families with their newest under the family id. Then the lineup: order applied,
// an unchecked model out of the picker, a chat's unchecked model still in it and selected, the last shown model not
// uncheckable, a model new to the list appended unchecked, the move of the stored keys of the old format with no
// change to the picker, lastUsed falling back to the first shown model, and the live picker rebuilt on
// Catalog.lineupChanged. Uses this harness's own defaults domain and model file (AMBO_MODELS_DIR, the seed list) and
// removes what it wrote.
extension Harness {
    func checkLineup(fixtures: URL) {
        let ids = { (ms: [ModelInfo]) in ms.map(\.id) }

        // Claude Code's list.
        let claudeData = (try? Data(contentsOf: fixtures.appendingPathComponent("claude-initialize.jsonl"))) ?? Data()
        let claude = ModelParse.claude(claudeData) ?? []
        check("claude: ids", ids(claude), ["default", "opus", "fable", "sonnet", "haiku", "claude-fable-5-1", "claude-haiku-4-5-20251001",
                                          "claude-sonnet-5", "claude-opus-5", "claude-fable-5", "claude-opus-4-8", "claude-opus-4-7",
                                          "claude-opus-4-6", "claude-sonnet-4-6"])
        let opus = claude.first { $0.id == "opus" }
        check("claude: opus resolved", opus?.resolved ?? "", "claude-opus-5-5")
        check("claude: opus latest", opus?.latest ?? false, true)
        check("claude: opus name", opus?.name ?? "", "Opus 5.5")
        check("claude: default not a family", claude.first?.latest ?? true, false)
        check("claude: concrete not latest", claude.first { $0.id == "claude-opus-5" }?.latest ?? true, false)
        check("claude: haiku 4.5 takes no effort", claude.first { $0.id == "claude-haiku-4-5-20251001" }?.efforts ?? ["?"], [String]())
        check("claude: opus 4.6 efforts", claude.first { $0.id == "claude-opus-4-6" }?.efforts ?? [], ["low", "medium", "high", "max"])
        check("claude: nothing in other output", ModelParse.claude(Data("{\"type\":\"result\"}\nnot json\n".utf8)) == nil, true)

        // Antigravity's list.
        let agyData = (try? Data(contentsOf: fixtures.appendingPathComponent("agy-models.txt"))) ?? Data()
        let agy = ModelParse.antigravity(Data("Fetching available models...\n".utf8) + agyData) ?? []
        check("agy: rows", ids(agy), ["gemini-neon", "gemini-carbon", "gemini-hydrogen", "gemini-pro-orchestrator-neon",
                                      "gemini-pro-orchestrator", "gemini-pro-orchestrator-argon", "claude-opus", "claude-sonnet"])
        let neon = agy.first { $0.id == "gemini-neon" }
        check("agy: neon efforts in order", neon?.efforts ?? [], ["low", "medium", "high", "xhigh"])
        check("agy: neon runs 4", neon?.engineID ?? "", "gemini-4-neon")
        check("agy: neon name", neon?.name ?? "", "Gemini 4 Neon")
        check("agy: orchestrator has no effort", agy.first { $0.id == "gemini-pro-orchestrator-neon" }?.efforts ?? ["?"], [String]())
        check("agy: orchestrator name kept", agy.first { $0.id == "gemini-pro-orchestrator-neon" }?.name ?? "", "Orchestrator (Neon)")
        check("agy: claude via agy", agy.first { $0.id == "claude-opus" }?.engineID ?? "", "claude-opus-5-5")
        // A newer Neon ships: the family row moves to it, 4 stays under its own id.
        let newer = ModelParse.antigravity(Data("gemini-4-neon-high\tGemini 4 Neon (High)\ngemini-4-1-neon-high\tGemini 4.1 Neon (High)\ngemini-5-neon-low\tGemini 5 Neon (Low)\n".utf8)) ?? []
        check("agy: newest takes the family", newer.map { "\($0.id)=\($0.engineID)" },
              ["gemini-neon=gemini-5-neon", "gemini-4-1-neon=gemini-4-1-neon", "gemini-4-neon=gemini-4-neon"])
        check("agy: nothing parses", ModelParse.antigravity(Data("Error: not signed in\n".utf8)) == nil, true)
        // A dotted version joins its family too, and is newer than the whole number before it.
        let dotted = ModelParse.antigravity(Data("gemini-3-pro\tGemini 3 Pro\ngemini-3.1-pro\tGemini 3.1 Pro\n".utf8)) ?? []
        check("agy: a dotted version takes the family", dotted.map { "\($0.id)=\($0.engineID)" }, ["gemini-pro=gemini-3.1-pro", "gemini-3-pro=gemini-3-pro"])

        // The kept lists, and an id both providers list.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ambo-harness-models-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let list = ModelList(file: file)
        check("list: seed first", ids(list.models).prefix(4).map { $0 }, ["gemini-carbon", "gemini-neon", "gemini-hydrogen", "fable"])
        check("list: first set changes", list.set(.claude, claude), true)
        check("list: same list no change", list.set(.claude, claude), false)
        list.set(.gemini, agy + [ModelInfo(id: "claude-opus-5", name: "Claude Opus 5", provider: .gemini, efforts: [])])
        check("list: shared id renamed", list.models.last { $0.provider == .gemini }.map { "\($0.id)=\($0.engineID)" } ?? "", "antigravity-claude-opus-5=claude-opus-5")
        check("list: kept across launches", ids(ModelList(file: file).models), ids(list.models))

        // The lineup over the seed list (no list kept in this harness's model folder).
        let all = Catalog.models
        check("seed: the seven", ids(all), ["gemini-carbon", "gemini-neon", "gemini-hydrogen", "fable", "opus", "sonnet", "haiku"])
        check("canonical: old gemini id", Catalog.canonical("gemini-4-neon"), "gemini-neon")
        check("engine: family runs newest", Catalog.engineID("gemini-neon"), "gemini-4-neon")

        // Order applied; ids the list lost are skipped; models missing from a stored order follow at the end.
        var l = ModelLineup(order: ["gemini-neon", "sonnet", "gone-model", "opus"], shown: Set(ids(all)))
        check("lineup: order applied", ids(l.arranged(all)),
              ["gemini-neon", "sonnet", "opus", "gemini-carbon", "gemini-hydrogen", "fable", "haiku"])
        // Until the user orders the providers, the sections come in Provider's own order, by name.
        let sections = l.sections(all, current: nil, prefs: PickerPrefs.read { _ in nil })
        check("lineup: sections by name", sections.map(\.provider), [Provider?.some(.gemini), .some(.claude)])
        check("lineup: order inside a section", ids(sections[1].models), ["sonnet", "opus", "fable", "haiku"])

        l = ModelLineup(order: [], shown: Set(ids(all)).subtracting(["haiku", "gemini-carbon"]))
        check("lineup: unchecked absent", ids(l.sections(all, current: "opus", prefs: PickerPrefs()).flatMap(\.models)),
              ["gemini-neon", "gemini-hydrogen", "fable", "opus", "sonnet"])
        check("lineup: unchecked current shown", ids(l.sections(all, current: "haiku", prefs: PickerPrefs()).flatMap(\.models)),
              ["gemini-neon", "gemini-hydrogen", "fable", "opus", "sonnet", "haiku"])

        l = ModelLineup(order: [], shown: ["sonnet"])
        check("lineup: last shown can't be unchecked", l.setShown("sonnet", false, in: all), false)
        check("lineup: last shown still shown", ids(l.visible(all)), ["sonnet"])
        check("lineup: last shown box disabled", l.canSet("sonnet", shown: false, in: all), false)
        check("lineup: another can be checked", l.setShown("fable", true, in: all), true)
        check("lineup: then sonnet can go", l.setShown("sonnet", false, in: all), true)
        check("lineup: one shown again", ids(l.visible(all)), ["fable"])

        // A model new to the list comes at the end, unchecked, whatever was stored.
        let newerAll = all + [ModelInfo(id: "mythos", name: "Mythos 6", provider: .claude, efforts: ["low"])]
        l = ModelLineup(order: ["gemini-neon", "opus", "fable", "sonnet", "haiku", "gemini-carbon", "gemini-hydrogen"],
                        shown: Set(ids(all)))
        check("lineup: new model appended", ids(l.arranged(newerAll)).last ?? "", "mythos")
        check("lineup: new model unchecked", ids(l.visible(newerAll)).contains("mythos"), false)

        // The keys of the old format: no keys at all (the common case: the list never changed) is the seven, all
        // shown; a stored order and hidden set carry over; the old Gemini ids become the families.
        func read(_ keys: [String: Any]) -> ModelLineup { ModelLineup.read({ keys[$0] }, canonical: Catalog.canonical) }
        l = read([:])
        check("legacy: no keys, picker unchanged", ids(l.visible(all)), ["fable", "opus", "sonnet", "haiku", "gemini-carbon", "gemini-neon", "gemini-hydrogen"])
        l = read(["modelOrder": ["gemini-4-neon", "opus"], "hiddenModels": ["haiku", "gemini-4-carbon"]])
        check("legacy: order and hidden", ids(l.visible(all)), ["gemini-neon", "opus", "fable", "sonnet", "gemini-hydrogen"])
        check("legacy: then a new model unchecked", ids(l.visible(newerAll)).contains("mythos"), false)
        l = read(["modelOrder": ["opus", "fable"], "shownModels": ["opus"], "hiddenModels": ["opus"]])
        check("new keys win", ids(l.visible(all)), ["opus"])

        // Moving by id, as a drop in Settings ▸ Models does: before a model, after one, or to its provider's end.
        l = ModelLineup()
        l.move("haiku", before: "gemini-carbon", in: all)
        check("lineup: drag haiku to the top", Array(l.order.prefix(2)), ["haiku", "gemini-carbon"])
        l.move("haiku", after: "sonnet", in: all)
        check("lineup: drag it to the end", l.order.last ?? "", "haiku")

        // Through the stored lineup: the first read writes the new keys; lastUsed; the live picker.
        let d = UserDefaults.standard
        let keys = ["modelOrder", "hiddenModels", "shownModels", "lastModel", "lastEffort",
                    PickerPrefs.layoutKey, PickerPrefs.providersKey, PickerPrefs.ruleKey, PickerPrefs.freshKey]
        for k in keys { d.removeObject(forKey: k) }
        defer { for k in keys { d.removeObject(forKey: k) } }
        d.set(["gemini-4-hydrogen"], forKey: "modelOrder")
        d.set(["sonnet"], forKey: "hiddenModels")
        check("stored: migrated", ids(Catalog.visible), ["gemini-hydrogen", "fable", "opus", "haiku", "gemini-carbon", "gemini-neon"])
        check("stored: shown written", (d.stringArray(forKey: "shownModels") ?? []).count, 6)
        check("stored: hidden key gone", d.object(forKey: "hiddenModels") == nil, true)
        check("stored: order kept", Array((d.stringArray(forKey: "modelOrder") ?? []).prefix(2)), ["gemini-hydrogen", "fable"])

        Catalog.remember(model: "opus", effort: "max")
        Catalog.lineup = ModelLineup(order: ["sonnet", "opus"], shown: ["sonnet"])
        check("lineup: lastUsed falls back to first shown", Catalog.lastUsed.model.id, "sonnet")
        Catalog.lineup = ModelLineup(order: ["sonnet", "opus"], shown: ["sonnet", "opus"])
        check("lineup: lastUsed kept while shown", Catalog.lastUsed.model.id, "opus")
        Catalog.remember(model: "gemini-4-neon", effort: "high")
        Catalog.lineup = ModelLineup(order: [], shown: ["gemini-neon"])
        check("lineup: lastUsed old gemini id", Catalog.lastUsed.model.id, "gemini-neon")

        let now = Date()
        var chat = Chat(id: UUID(), title: "", provider: .claude, model: "haiku", effort: "medium", sessionId: nil,
                        pinned: false, created: now, updated: now, messages: [])
        Catalog.lineup = ModelLineup(order: ["gemini-neon", "haiku", "opus"], shown: Set(ids(all)).subtracting(["haiku", "fable"]))
        composer.configure(chat: chat)
        let picker = Self.allViews(NSPopUpButton.self, in: composer).first { $0.toolTip == "Model" }
        let effortPicker = Self.allViews(NSPopUpButton.self, in: composer).first { $0.toolTip == "Effort" }
        func items() -> [String] { picker?.menu?.items.compactMap { $0.representedObject as? String } ?? [] }
        func headers() -> [String] { picker?.menu?.items.filter(\.isSectionHeader).map(\.title) ?? [] }
        check("picker: order and unchecked current", items(),
              ["gemini-neon", "gemini-carbon", "gemini-hydrogen", "haiku", "opus", "sonnet"])
        // No provider order set: by name.
        check("picker: sections", headers(), ["Antigravity", "Claude"])
        check("picker: unchecked current selected", picker?.selectedItem?.representedObject as? String ?? "", "haiku")
        // A chat stored on the old Gemini id selects its family.
        chat.provider = .gemini
        chat.model = "gemini-4-neon"
        composer.configure(chat: chat)
        check("picker: old gemini id selected as family", picker?.selectedItem?.representedObject as? String ?? "", "gemini-neon")
        // A chat on a model the CLI no longer lists keeps a composer with its efforts.
        chat.provider = .claude
        chat.model = "claude-opus-3"
        composer.configure(chat: chat)
        check("picker: gone model has efforts", effortPicker?.numberOfItems ?? 0, 5)
        // Observed in the app by every ChatPane; here the harness observes as a pane does.
        let token = NotificationCenter.default.addObserver(forName: Catalog.lineupChanged, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.composer.configure(chat: chat) }
        }
        chat.model = "opus"
        Catalog.lineup = ModelLineup(order: [], shown: Set(ids(all)).subtracting(["haiku"]))
        check("picker: rebuilt on change", items(), ["gemini-carbon", "gemini-neon", "gemini-hydrogen", "fable", "opus", "sonnet"])
        check("picker: the models' order does not move the providers", headers(), ["Antigravity", "Claude"])
        var prefs = Catalog.prefs
        prefs.providers = [.claude, .gemini]
        Catalog.prefs = prefs
        check("picker: headers back to Claude first", headers(), ["Claude", "Antigravity"])
        check("picker: the models follow their providers", items(), ["fable", "opus", "sonnet", "gemini-carbon", "gemini-neon", "gemini-hydrogen"])
        prefs.layout = .oneList
        Catalog.prefs = prefs
        check("picker: one list has no headers", headers(), [String]())
        Catalog.lineup = ModelLineup(order: ["gemini-neon", "opus"], shown: Set(ids(all)).subtracting(["haiku"]))
        check("picker: one list in his order", items(), ["gemini-neon", "opus", "gemini-carbon", "gemini-hydrogen", "fable", "sonnet"])
        // A model the Newer models rule marked: the system's menu badge, gone once the model is used.
        prefs.fresh = ["opus": Date()]
        Catalog.prefs = prefs
        let badged = { picker?.menu?.items.filter { $0.badge != nil }.compactMap { $0.representedObject as? String } ?? [] }
        check("picker: New badge", badged(), ["opus"])
        Catalog.remember(model: "opus", effort: "high")
        composer.configure(chat: chat)
        check("picker: badge gone once used", badged(), [String]())
        NotificationCenter.default.removeObserver(token)
    }

    static func allViews<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { allViews(type, in: $0) }
    }
}
