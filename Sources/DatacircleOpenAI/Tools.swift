import Foundation

let listAPIsAbout = "Lists the GTM APIs on Datacircle's sheet (https://datacircle.dev), with each API's slug, how many plans and providers it has and its best plan. Call it for an API's slug you don't know: datacircle_best_plans takes a slug, like email-finder. A provider's plans are in datacircle_search_plans and datacircle_provider."
let bestPlansAbout = "Gives an API's plans best first by their score out of 100 on Datacircle's benchmark (https://datacircle.dev), each with its rank, provider, plan, $ per 1,000 calls and its page. perThousand is a plan's price of 1,000 items in dollars, pay the plan's whole price in its currency."
let searchPlansAbout = "Searches every plan on Datacircle's sheet (https://datacircle.dev), or one API's, by provider or plan name, sorted by score, provider or price. Gives how many were found and up to limit of them. perThousand is a plan's price of 1,000 items in dollars, pay the plan's whole price in its currency."
let providerAbout = "Gives the APIs one provider sells and its rank on each on Datacircle's benchmark (https://datacircle.dev), with its best plan there, its best rank first. total counts the APIs it sells, ranked those where it has a rank (its place among the API's providers, 1 the best)."

private func text(_ about: String) -> JSON { .object(["type": .string("string"), "description": .string(about)]) }

private func count(_ low: Int, _ high: Int?, _ about: String) -> JSON {
    var field: [String: JSON] = ["type": .string("integer"), "minimum": .int(low), "description": .string(about)]
    if let high = high { field["maximum"] = .int(high) }
    return .object(field)
}

private func object(_ properties: [String: JSON], required: [String] = []) -> JSON {
    var schema: [String: JSON] = ["type": .string("object"), "properties": .object(properties)]
    if !required.isEmpty { schema["required"] = .array(required.map { .string($0) }) }
    return .object(schema)
}

/// Each tool's description and parameters (a JSON schema), as the model reads them.
let tools: [(name: String, about: String, parameters: JSON)] = [
    (DatacircleTools.listAPIsName, listAPIsAbout, object([
        "query": text("Words of the API's name or slug, like email or linkedin profile: the APIs that hold the most of them come first. The sheet's order when left out"),
        "limit": count(1, 200, "How many APIs to give, 1 to 200. 10 when left out: the sheet has about 150"),
    ])),
    (DatacircleTools.bestPlansName, bestPlansAbout, object([
        "slug": text("The API's slug, like email-finder or linkedin-profile, as datacircle_list_apis gives it"),
        "limit": count(1, 50, "How many plans to give, 1 to 50. 10 when left out"),
    ], required: ["slug"])),
    (DatacircleTools.searchPlansName, searchPlansAbout, object([
        "api": text("Only this API's plans: its name or slug, like email-finder. A provider's name goes in query, never here. Every API when left out"),
        "query": text("Words that must all appear in the provider's or plan's name, like bright data"),
        "sort": .object(["type": .string("string"), "enum": .array([.string("score"), .string("provider"), .string("price")]),
                         "description": .string("score (best first, the default), provider (A to Z) or price ($ per 1,000, lowest first)")]),
        "limit": count(1, 50, "How many plans to give, 1 to 50. 10 when left out"),
        "offset": count(0, nil, "How many found plans to skip first. 0 when left out"),
    ])),
    (DatacircleTools.providerName, providerAbout, object([
        "slug": text("The provider's slug, like bright-data, or its name, like Bright Data: the name is made a slug"),
        "limit": count(1, 200, "How many of its APIs to give, its best rank first, 1 to 200. 10 when left out"),
    ], required: ["slug"])),
]

/// A model's arguments: a JSON object, its numbers sent as numbers, as text ("3") or as null, which is left out.
struct Arguments {
    let values: [String: JSON]

    init(_ arguments: String) throws {
        let trimmed = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            values = [:]
            return
        }
        guard let parsed = try? JSONDecoder().decode(JSON.self, from: Data(trimmed.utf8)), case .object(let values) = parsed else {
            throw DatacircleError("The arguments are no JSON object of this tool's parameters: \(arguments.prefix(200))")
        }
        self.values = values
    }

    func text(_ key: String) throws -> String {
        switch values[key] {
        case nil, .null?: return ""
        case .string(let s)?: return s.trimmingCharacters(in: .whitespacesAndNewlines)
        default: throw DatacircleError("\(key) is a text, like \"email-finder\"")
        }
    }

    func count(_ key: String) throws -> Int {
        switch values[key] {
        case nil, .null?: return 0
        case .int(let n)?: return n
        case .double(let n)? where n.isFinite && abs(n) < 1e9: return Int(n)
        case .string(let s)?: return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        default: throw DatacircleError("\(key) is a whole number, like 5")
        }
    }
}

/// A plan holds about 90 keys (its terms of use, its aggregators...); these choose a plan, the rest is on its page: 10
/// plans of these keys take about 2,500 bytes of a model's context.
private let planKeys = ["api", "rank", "provider", "plan", "score", "perThousand", "notFoundPerThousand", "billing", "pay",
                        "currency", "page"]

private func brief(_ item: [String: JSON], _ keys: [String]) -> [String: JSON] {
    var kept: [String: JSON] = [:]
    for key in keys {
        if let value = item[key], value != .null { kept[key] = value }
    }
    return kept
}

private func briefPlans(_ plans: JSON?) -> JSON {
    .array((plans?.objects ?? []).map { .object(brief($0, planKeys)) })
}

private func quoted(_ s: String) -> String { JSON.string(s).text }

/// Tells a model that sent a provider's name to an API's tool where a provider's plans are.
private let forProvider = "A provider's plans: datacircle_search_plans with its name as query, like bright data, or datacircle_provider."

func listAPIs(_ client: Client, _ args: Arguments) async throws -> JSON {
    let query = try args.text("query")
    let limitAsked = try args.count("limit")
    let apis = try await client.get("/apis")
    let words = query.lowercased().replacingOccurrences(of: "-", with: " ").split(whereSeparator: { $0.isWhitespace }).map(String.init)
    var found: [(matched: Int, api: [String: JSON])] = []
    for api in apis.objects {
        let name = ((api["api"]?.string ?? "") + " " + (api["slug"]?.string ?? "").replacingOccurrences(of: "-", with: " ")).lowercased()
        let matched = words.filter { name.contains($0) }.count
        if matched > 0 || words.isEmpty {
            found.append((matched, brief(api, ["api", "slug", "plans", "providers", "best", "bestPage"])))
        }
    }
    // The most words matched first, the sheet's order within each.
    found = found.enumerated().sorted { $0.element.matched != $1.element.matched ? $0.element.matched > $1.element.matched : $0.offset < $1.offset }.map { $0.element }
    let limit = limitAsked > 0 ? clamp(limitAsked, 1, 200) : 10
    var out: [String: JSON] = ["total": .int(found.count), "apis": .array(found.prefix(limit).map { .object($0.api) })]
    if !words.isEmpty && (found.isEmpty || found[0].matched < words.count) {
        // A provider's name sent as an API's, like Bright Data, whose data matches many APIs: where its plans are.
        out["note"] = .string("No API's name holds every word of \(quoted(query)). A provider's plans: datacircle_search_plans with its name as query, or datacircle_provider.")
    }
    return .object(out)
}

func bestPlans(_ client: Client, _ args: Arguments) async throws -> JSON {
    let slug = slugify(try args.text("slug"))
    let limit = try args.count("limit")
    guard !slug.isEmpty else {
        throw DatacircleError("Give an API's slug, like email-finder: datacircle_list_apis gives every slug. " + forProvider)
    }
    var query: [(String, String)] = []
    if limit > 0 { query.append(("limit", String(clamp(limit, 1, 50)))) }
    let answer: JSON
    do {
        answer = try await client.get("/apis/\(slug)/best", query)
    } catch let e as DatacircleError where e.status == 404 {
        // A provider's name sent as the API's slug: the API's words, and where a provider's plans are.
        throw DatacircleError(e.message + ". datacircle_list_apis gives every API's slug. " + forProvider, status: 404)
    }
    guard case .object(var out) = answer else { return answer }
    out["plans"] = briefPlans(out["plans"])
    return .object(out)
}

func searchPlans(_ client: Client, _ args: Arguments) async throws -> JSON {
    var api = try args.text("api")
    var query = try args.text("query")
    let sort = try args.text("sort")
    let limit = try args.count("limit")
    let offset = try args.count("offset")
    var note = ""
    var answer: JSON
    do {
        answer = try await search(client, api, query, sort, limit, offset)
    } catch let e as DatacircleError where e.status == 400 && e.message.contains("api must be") {
        if !query.isEmpty {
            // The API's answer names all 150 APIs: where they are instead.
            throw DatacircleError("No API is named \(quoted(api)). datacircle_list_apis gives every API's name and slug.", status: 400)
        }
        // A provider's name sent as the API: the plans whose provider or plan name holds it.
        (api, query) = ("", api)
        answer = try await search(client, api, query, sort, limit, offset)
        note = "No API is named \(quoted(query)): these are the plans whose provider or plan name holds it."
    }
    if answer["total"]?.number == 0 && query.contains("-") {
        // A slug sent as a name, like bright-data, which no name holds: its words, like bright data. A name with a
        // hyphen, like A-Leads, is found as it is first.
        let words = query.replacingOccurrences(of: "-", with: " ").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        if let again = try? await search(client, api, words, sort, limit, offset) {
            answer = again
            note = (note + " No provider's or plan's name holds \(quoted(query)): these are the plans whose name holds \(quoted(words)).")
                .trimmingCharacters(in: .whitespaces)
        }
    }
    guard case .object(var out) = answer else { return answer }
    if !note.isEmpty { out["note"] = .string(note) }
    out["plans"] = briefPlans(out["plans"])
    return .object(out)
}

private func search(_ client: Client, _ api: String, _ query: String, _ sort: String, _ limit: Int, _ offset: Int) async throws -> JSON {
    var q: [(String, String)] = []
    if !api.isEmpty { q.append(("api", api)) }
    if !query.isEmpty { q.append(("query", query)) }
    if ["score", "provider", "price"].contains(sort) { q.append(("sort", sort)) }
    if limit > 0 { q.append(("limit", String(clamp(limit, 1, 50)))) }
    if offset > 0 { q.append(("offset", String(offset))) }
    return try await client.get("/plans", q)
}

func provider(_ client: Client, _ args: Arguments) async throws -> JSON {
    let slug = slugify(try args.text("slug"))
    let limitAsked = try args.count("limit")
    guard !slug.isEmpty else {
        throw DatacircleError("Give a provider's slug or name, like bright-data or Bright Data")
    }
    let answer: JSON
    do {
        answer = try await client.get("/providers/\(slug)")
    } catch let e as DatacircleError where e.status == 404 {
        // The API's words name its own address: the tool that finds a provider's name instead.
        throw DatacircleError(e.message + ". datacircle_search_plans with words of its name as query gives each plan's provider.", status: 404)
    }
    guard case .object(var out) = answer else { return answer }
    var apis: [[String: JSON]] = []
    for entry in out["apis"]?.objects ?? [] {
        let plans = entry["plans"]?.objects ?? []
        var kept = brief(entry, ["api", "slug", "rank", "bestPage"])
        kept["plans"] = .int(plans.count)
        if let best = bestPlan(plans) {
            kept["best"] = .object(brief(best, ["plan", "score", "perThousand", "page"]))
        }
        apis.append(kept)
    }
    // Its best rank first, the APIs where it has none last, in the API's order.
    apis = apis.enumerated().sorted { a, b in
        switch (a.element["rank"]?.number, b.element["rank"]?.number) {
        case let (x?, y?) where x != y: return x < y
        case (_?, nil): return true
        case (nil, _?): return false
        default: return a.offset < b.offset
        }
    }.map { $0.element }
    let ranked = apis.filter { $0["rank"]?.number != nil }
    let bestRank = ranked.first?["rank"]
    let bestAt = ranked.filter { $0["rank"] == bestRank }.map { $0["api"]?.string ?? "" }
    let limit = limitAsked > 0 ? clamp(limitAsked, 1, 200) : 10
    out["total"] = .int(apis.count)
    out["ranked"] = .int(ranked.count)
    // The counts in words, first of the answer's keys: gpt-oss:120b read total, after 63 APIs, as where it is ranked.
    let name = out["provider"]?.string ?? slug
    var about = "\(name) has plans on \(apis.count) APIs on Datacircle and a rank on \(ranked.count) of them (1 is the best)."
    if let rank = bestRank {
        about += " Its best rank: \(rank.text), on \(bestAt.joined(separator: ", "))."
    }
    out["about"] = .string(about)
    out["apis"] = .array(apis.prefix(limit).map { .object($0) })
    return .object(out)
}

/// A provider's best plan on an API: its lowest rank, a plan with no rank having none.
private func bestPlan(_ plans: [[String: JSON]]) -> [String: JSON]? {
    var best: [String: JSON]?
    var low = 0.0
    for plan in plans {
        if let rank = plan["rank"]?.number, best == nil || rank < low {
            best = plan
            low = rank
        }
    }
    return best ?? plans.first
}
