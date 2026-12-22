// What tokens would cost at the providers' API prices, from their own price pages, read at run time
// (dollar figures are computed by code from prices fetched from official sources, never a hard-coded table or a model's
// memory; a model with no official price shows tokens without a dollar figure).
//
// Sources (checked). Neither Anthropic nor Google gives prices in an API: Anthropic's Models API and the
// Gemini API's models.get carry none. Both serve their pricing documentation as Markdown for programs:
// - Anthropic: platform.claude.com/docs/en/about-claude/pricing.md, the «Model pricing» table (input, 5-minute and
//   1-hour cache writes, cache hits, output, per MTok; Haiku 5.5 in two rows by prompt length) and the «Fast mode
//   pricing» table (input, output).
// - Google: ai.google.dev/gemini-api/docs/pricing.md.txt (redirects to aistudio.google.com/docs/pricing.md, whose
//   head offers itself as «AI Agent Context»), one «## Name {% id="model-id" %}» section per model, the Standard tab's
//   paid tier: input, output (thinking included), context caching; some prices in two tiers by prompt length.
// Others: ccusage reads LiteLLM's model_prices_and_context_window.json (a third party's table, its README says so);
// Claude Code's /cost estimates inside the CLI and publishes no table.
// None of those is a provider's own published price list.
//
// Read once a day; the last good read is kept in <data>/prices.json and used, however old, while a new read fails
// (a failure goes to diag as prices.fail). A page whose shape changed so that nothing parses counts as a failure.
import Foundation

/// One price level, USD per million tokens. `upTo`: the level applies to prompts of at most this many tokens (input,
/// cache reads and writes together); nil for the last level.
struct PriceLevel: Codable, Sendable, Equatable {
    var upTo: Int?
    var input: Double
    var output: Double
    var write5m: Double
    var write1h: Double
    var read: Double

    func cost(_ t: Tally) -> Double {
        (Double(t.input) * input + Double(t.output) * output + Double(t.write5m) * write5m + Double(t.write1h) * write1h
            + Double(t.cacheRead) * read) / 1_000_000
    }

    func scaled(input fi: Double, output fo: Double) -> PriceLevel {
        PriceLevel(upTo: upTo, input: input * fi, output: output * fo, write5m: write5m * fi, write1h: write1h * fi, read: read * fi)
    }
}

/// One model's prices as its maker's page gives them.
struct ModelPrices: Codable, Sendable, Equatable {
    var id: String              // «claude-opus-5-5», «gemini-4-neon»
    var levels: [PriceLevel]    // by prompt length, the open-ended level last
    /// Fast mode (Anthropic): its input and output prices over the standard ones; caching multipliers apply on top.
    var fastInput: Double?
    var fastOutput: Double?

    func level(promptTokens: Int, fast: Bool) -> PriceLevel? {
        guard var l = levels.first(where: { $0.upTo.map { promptTokens <= $0 } ?? true }) else { return nil }
        if fast, let fi = fastInput, let fo = fastOutput { l = l.scaled(input: fi, output: fo) }
        return l
    }
}

struct PriceBook: Codable, Sendable, Equatable {
    var fetched: Date
    var models: [ModelPrices]

    /// The prices for a model id as the logs write it («claude-opus-5-5-20261101», «gemini-4-neon»): the longest known
    /// id it starts with, so «opus-5-5» is never priced as «opus-5». nil: no official price found.
    func prices(for model: String) -> ModelPrices? {
        let m = model.lowercased()
        return models.filter { m == $0.id || m.hasPrefix($0.id + "-") }.max { $0.id.count < $1.id.count }
    }

    /// The cost of one request, or nil when the model has no official price.
    func cost(_ t: Tally, model: String, fast: Bool) -> Double? {
        prices(for: model)?.level(promptTokens: t.input + t.cacheRead + t.cacheWrite, fast: fast)?.cost(t)
    }
}

// MARK: - the pages

enum PricePages {
    static let anthropic = page("https://platform.claude.com/docs/en/about-claude/pricing.md")
    static let google = page("https://ai.google.dev/gemini-api/docs/pricing.md.txt")
    /// The addresses above are literal and valid; an invalid one would read as a failed fetch, never a crash.
    private static func page(_ s: String) -> URL { URL(string: s) ?? URL(fileURLWithPath: "/dev/null") }

    /// The amounts in a cell, in order: «$0.20 / MTok<sup>1</sup>» → [0.20]; «$2.00, prompts <= 200k tokens $4.00, …».
    static func amounts(_ s: String) -> [(value: Double, after: String)] {
        var out: [(Double, String)] = []
        let parts = s.components(separatedBy: "$").dropFirst()
        for p in parts {
            let num = p.prefix { $0.isNumber || $0 == "." || $0 == "," }.replacingOccurrences(of: ",", with: "")
            guard let v = Double(num) else { continue }
            out.append((v, String(p.dropFirst(num.count))))
        }
        return out
    }

    /// Anthropic's «Model pricing» and «Fast mode pricing» tables.
    static func anthropic(_ md: String) -> [ModelPrices] {
        let lines = md.components(separatedBy: "\n")
        func table(after heading: String) -> [[String]] {
            guard let start = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == heading }) else { return [] }
            var rows: [[String]] = []
            for l in lines[(start + 1)...] {
                let t = l.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("#") { break }
                guard t.hasPrefix("|") else { if !rows.isEmpty { break } else { continue } }
                let cells = t.split(separator: "|", omittingEmptySubsequences: false).dropFirst().dropLast()
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                if cells.allSatisfy({ $0.allSatisfy { "-: ".contains($0) } }) { continue }   // the delimiter row
                rows.append(cells)
            }
            return Array(rows.dropFirst())   // the header row
        }
        var byID: [String: ModelPrices] = [:]
        var order: [String] = []
        for cells in table(after: "## Model pricing") where cells.count >= 6 {
            guard let (id, qualifier) = anthropicName(cells[0]) else { continue }
            let v = cells.dropFirst().map { amounts($0).first?.value }
            guard let input = v[0], let w5 = v[1], let w1 = v[2], let read = v[3], let output = v[4] else { continue }
            var level = PriceLevel(upTo: nil, input: input, output: output, write5m: w5, write1h: w1, read: read)
            // «(for prompts up to 100,000 tokens)» / «(for prompts over 100,000 tokens)».
            if let q = qualifier, q.contains("up to"), let n = firstInteger(q) { level.upTo = n }
            if byID[id] == nil { order.append(id); byID[id] = ModelPrices(id: id, levels: []) }
            byID[id]?.levels.append(level)
        }
        for cells in table(after: "### Fast mode pricing") where cells.count >= 3 {
            guard let (id, _) = anthropicName(cells[0]), let base = byID[id]?.levels.first,
                  let fi = amounts(cells[1]).first?.value, let fo = amounts(cells[2]).first?.value else { continue }
            byID[id]?.fastInput = fi / base.input
            byID[id]?.fastOutput = fo / base.output
        }
        return order.compactMap { id in
            byID[id].map { m in var m = m; m.levels.sort { ($0.upTo ?? .max) < ($1.upTo ?? .max) }; return m }
        }
    }

    /// «Claude Opus 4.1 ([retired, …](…))» → «claude-opus-4-1»; «Claude Haiku 5.5 (for prompts up to 100,000 tokens)»
    /// → «claude-haiku-5-5» and the qualifier.
    static func anthropicName(_ cell: String) -> (String, String?)? {
        var s = cell
        // Links and footnote marks out: «([limited availability](https://…))» goes whole.
        while let r = s.range(of: #"\(\[[^\]]*\]\([^)]*\)\)"#, options: .regularExpression) { s.removeSubrange(r) }
        while let r = s.range(of: #"<sup>.*?</sup>"#, options: .regularExpression) { s.removeSubrange(r) }
        var qualifier: String?
        if let r = s.range(of: #"\(([^)]*)\)"#, options: .regularExpression) {
            qualifier = String(s[r])
            s.removeSubrange(r)
        }
        let name = s.trimmingCharacters(in: .whitespaces)
        guard name.lowercased().hasPrefix("claude ") else { return nil }
        let id = name.lowercased().replacingOccurrences(of: ".", with: "-").split(separator: " ").joined(separator: "-")
        return (id, qualifier)
    }

    static func firstInteger(_ s: String) -> Int? {
        let digits = s.drop { !$0.isNumber }.prefix { $0.isNumber || $0 == "," }.replacingOccurrences(of: ",", with: "")
        return Int(digits)
    }

    /// Google's page: per model section, the Standard tab's paid prices (the first table when there are no tabs).
    static func google(_ md: String) -> [ModelPrices] {
        var out: [ModelPrices] = []
        let sections = md.components(separatedBy: "\n## ").dropFirst()
        for sec in sections {
            let head = sec.prefix { $0 != "\n" }
            // The model's id: «## Gemini 4 Neon {#gemini-4-neon}» since 2026-12 (the page moved to plain Markdown and
            // HTML tables), «id="…"» before.
            guard let idRange = head.range(of: #"\{#[^}]+\}|id="[^"]+""#, options: .regularExpression) else { continue }
            let tag = head[idRange]
            let id = tag.hasPrefix("{#") ? tag.dropFirst(2).dropLast() : tag.dropFirst(4).dropLast()
            guard let rowsOf = googleRows(Substring(sec)) else { continue }
            var input: [PriceLevel]?, output: [(Double, Int?)]?, cache: [(Double, Int?)]?
            for cells in rowsOf {
                guard cells.count >= 3 else { continue }
                let feature = cells[0].lowercased()
                let levels = googleLevels(cells[2])
                if levels.isEmpty { continue }
                if feature.hasPrefix("input price") {
                    input = levels.map { PriceLevel(upTo: $0.1, input: $0.0, output: 0, write5m: $0.0, write1h: $0.0, read: $0.0) }
                } else if feature.hasPrefix("output price") {
                    output = levels
                } else if feature.hasPrefix("context caching price") {
                    cache = levels
                }
            }
            guard var levels = input, let output else { continue }
            for i in levels.indices {
                levels[i].output = pick(output, levels[i].upTo)
                // Implicit caching only: reads are priced, writes are not a kind of their own (billed as input).
                if let cache { levels[i].read = pick(cache, levels[i].upTo) }
            }
            out.append(ModelPrices(id: String(id), levels: levels))
        }
        return out
    }

    /// The Standard tab's table of one model section as rows of cells (feature, free tier, paid tier), from either form
    /// the page has used: HTML tables, the first one being Standard's (2026-12), or Markdoc tabs and bullet tables.
    static func googleRows(_ sec: Substring) -> [[String]]? {
        var body = sec
        if let t = body.range(of: #"{% tab title="Standard" %}"#) {
            body = body[t.upperBound...]
            if let end = body.range(of: "{% /tab %}") { body = body[..<end.lowerBound] }
        }
        if let tStart = body.range(of: "{% table %}"), let tEnd = body.range(of: "{% /table %}"), tStart.upperBound < tEnd.lowerBound {
            // Rows end at a line «---» (indented on the page); a row is three bullets, the paid one may run on.
            return body[tStart.upperBound..<tEnd.lowerBound].components(separatedBy: "\n")
                .split { $0.trimmingCharacters(in: .whitespaces) == "---" }
                .map { row in
                    row.reduce(into: [String]()) { acc, line in
                        let t = line.trimmingCharacters(in: .whitespaces)
                        if t.hasPrefix("* ") { acc.append(String(t.dropFirst(2))) } else if !t.isEmpty, !acc.isEmpty { acc[acc.count - 1] += " " + t }
                    }
                }
        }
        guard let tStart = body.range(of: "<table"), let tEnd = body.range(of: "</table>", range: tStart.upperBound..<body.endIndex) else { return nil }
        let table = String(body[tStart.lowerBound..<tEnd.upperBound])
        return table.components(separatedBy: "<tr").dropFirst().map { tr in
            var cells: [String] = []
            var rest = Substring(tr)
            while let open = rest.range(of: #"<t[hd][^>]*>"#, options: .regularExpression),
                  let close = rest.range(of: #"</t[hd]>"#, options: .regularExpression, range: open.upperBound..<rest.endIndex) {
                cells.append(googleCellText(rest[open.upperBound..<close.lowerBound]))
                rest = rest[close.upperBound...]
            }
            return cells
        }
    }

    /// A cell's text: tags out, links to their words, whitespace to single spaces.
    private static func googleCellText(_ html: Substring) -> String {
        var s = String(html)
        while let r = s.range(of: #"\[([^\]]*)\]\([^)]*\)"#, options: .regularExpression) {
            let inner = s[r].dropFirst().prefix { $0 != "]" }
            s.replaceSubrange(r, with: inner)
        }
        // Only real tags: the text itself has «<= 200k … > 200k», which a looser pattern took for one.
        while let r = s.range(of: #"</?[A-Za-z][A-Za-z0-9]*(\s[^<>]*)?/?>"#, options: .regularExpression) { s.replaceSubrange(r, with: " ") }
        for (e, c) in [("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&amp;", "&")] { s = s.replacingOccurrences(of: e, with: c) }
        return s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The price at the same prompt-length level, or the only one.
    private static func pick(_ levels: [(Double, Int?)], _ upTo: Int?) -> Double {
        levels.first { $0.1 == upTo }?.0 ?? levels[0].0
    }

    /// «$2.00, prompts <= 200k tokens $4.00, prompts > 200k tokens» → [(2, 200000), (4, nil)]; «$0.30 (text / image /
    /// video) $1.00 (audio)» → [(0.30, nil)]: text prices only; an hourly storage price is not a token price.
    static func googleLevels(_ cell: String) -> [(Double, Int?)] {
        var out: [(Double, Int?)] = []
        for (v, after) in amounts(cell) {
            let a = after.lowercased()
            if a.hasPrefix(" (audio") || a.contains("per hour") || a.contains("storage") { continue }
            if let r = a.range(of: #"<=\s*[0-9,]+k"#, options: .regularExpression), let n = firstInteger(String(a[r])) {
                out.append((v, n * 1000))
            } else if a.range(of: #">\s*[0-9,]+k"#, options: .regularExpression) != nil {
                out.append((v, nil))
            } else if out.isEmpty {
                out.append((v, nil))
            }
        }
        // Levels ordered short prompts first.
        return out.sorted { ($0.1 ?? .max) < ($1.1 ?? .max) }
    }
}

// MARK: - the book kept

/// The prices in use: the cached book at once, a fresh read once a day.
actor Prices {
    static let shared = Prices()
    static let didChange = Notification.Name("ambo.prices.changed")
    static let maxAge: TimeInterval = 24 * 3600

    /// AMBO_PRICES_DIR (tests) or the data folder.
    nonisolated static var file: URL {
        let dir = ProcessInfo.processInfo.environment["AMBO_PRICES_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? Store.root
        return dir.appendingPathComponent("prices.json")
    }

    private var book: PriceBook?
    private var loaded = false
    private var fetching = false

    /// The book in use now (cached, however old), loading the cache on first use.
    func current() -> PriceBook? {
        if !loaded {
            loaded = true
            if let d = try? Data(contentsOf: Self.file) {
                let dec = JSONDecoder()
                dec.dateDecodingStrategy = .iso8601
                book = try? dec.decode(PriceBook.self, from: d)
            }
        }
        return book
    }

    /// Reads the pages again when the book is older than a day (or missing); keeps the old one on failure.
    func refreshIfOld(now: Date = Date()) async {
        if let b = current(), b.fetched <= now, now.timeIntervalSince(b.fetched) < Self.maxAge { return }
        guard !fetching else { return }
        fetching = true
        defer { fetching = false }
        async let a = Self.fetch(PricePages.anthropic)
        async let g = Self.fetch(PricePages.google)
        let (am, gm) = await (a, g)
        let anthropic = am.map(PricePages.anthropic) ?? []
        let google = gm.map(PricePages.google) ?? []
        if anthropic.isEmpty { Diag.log("prices.fail", ["source": PricePages.anthropic.absoluteString, "fetched": am != nil]) }
        if google.isEmpty { Diag.log("prices.fail", ["source": PricePages.google.absoluteString, "fetched": gm != nil]) }
        // A source that failed keeps its models from the last good book, so one bad read never drops prices.
        let old = current()?.models ?? []
        let keepA = anthropic.isEmpty ? old.filter { $0.id.hasPrefix("claude-") } : anthropic
        let keepG = google.isEmpty ? old.filter { !$0.id.hasPrefix("claude-") } : google
        guard !anthropic.isEmpty || !google.isEmpty else { return }
        let fresh = PriceBook(fetched: now, models: keepA + keepG)
        set(fresh)
    }

    func set(_ b: PriceBook) {
        loaded = true
        guard b != book else { return }
        book = b
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? enc.encode(b) {
            try? FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? d.write(to: Self.file, options: .atomic)
        }
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    /// Memory only: the price pages are kept in prices.json, and URLSession.shared wrote a disk cache into
    /// ~/Library/Caches/<bundle id>/Cache.db that nothing reads (found in a test machine after a Sparkle
    /// update: the family keeps nothing outside its own settings).
    private static let session = URLSession(configuration: .ephemeral)

    private static func fetch(_ url: URL) async -> String? {
        var r = URLRequest(url: url, timeoutInterval: 20)
        r.setValue("text/markdown", forHTTPHeaderField: "Accept")
        guard let (d, resp) = try? await session.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return String(data: d, encoding: .utf8)
    }
}
