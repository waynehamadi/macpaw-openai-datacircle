import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import OpenAI
import XCTest
@testable import DatacircleOpenAI

/// Answers each request of a session from `answer`, as the API would: its status, headers and body.
final class Stub: URLProtocol {
    nonisolated(unsafe) static var answer: (URLRequest) -> (Int, [String: String], String) = { _ in (500, [:], "") }
    nonisolated(unsafe) static var seen: [URL] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Stub.seen.append(request.url!)
        let (status, headers, body) = Stub.answer(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Stub.self]
        return URLSession(configuration: configuration)
    }
}

func decoded(_ text: String) throws -> [String: Any] {
    try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
}

final class OfflineTests: XCTestCase {
    func testSlugify() {
        XCTAssertEqual(slugify("Bright Data"), "bright-data")
        XCTAssertEqual(slugify("  Email Finder "), "email-finder")
        XCTAssertEqual(slugify("Société Générale"), "societe-generale")
        XCTAssertEqual(slugify("A-Leads"), "a-leads")
        XCTAssertEqual(slugify("---"), "")
        XCTAssertEqual(slugify("ｌｉｎｋｅｄｉｎ profile"), "linkedin-profile")
    }

    func testChatToolsAsSent() throws {
        let tools = DatacircleTools()
        let query = ChatQuery(messages: [.user(.init(content: .string("hi")))], model: "gpt-5.2", tools: tools.chatTools)
        let sent = try decoded(String(decoding: JSONEncoder().encode(query), as: UTF8.self))
        let sentTools = try XCTUnwrap(sent["tools"] as? [[String: Any]])
        XCTAssertEqual(sentTools.count, 4)
        let names = sentTools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
        XCTAssertEqual(names, DatacircleTools.names)
        let best = try XCTUnwrap(sentTools[1]["function"] as? [String: Any])
        XCTAssertEqual(sentTools[1]["type"] as? String, "function")
        let parameters = try XCTUnwrap(best["parameters"] as? [String: Any])
        XCTAssertEqual(parameters["type"] as? String, "object")
        XCTAssertEqual(parameters["required"] as? [String], ["slug"])
        let limit = try XCTUnwrap((parameters["properties"] as? [String: Any])?["limit"] as? [String: Any])
        XCTAssertEqual(limit["maximum"] as? Int, 50)
        XCTAssertTrue((best["description"] as? String ?? "").contains("https://datacircle.dev"))
        let search = try XCTUnwrap((sentTools[2]["function"] as? [String: Any])?["parameters"] as? [String: Any])
        let sort = try XCTUnwrap((search["properties"] as? [String: Any])?["sort"] as? [String: Any])
        XCTAssertEqual(sort["enum"] as? [String], ["score", "provider", "price"])
    }

    func testResponseToolsAsSent() throws {
        let tools = DatacircleTools()
        let sent = try tools.responseTools.map { try decoded(String(decoding: JSONEncoder().encode($0), as: UTF8.self)) }
        XCTAssertEqual(sent.compactMap { $0["name"] as? String }, DatacircleTools.names)
        XCTAssertEqual(sent.compactMap { $0["type"] as? String }, ["function", "function", "function", "function"])
        XCTAssertEqual(sent[0]["strict"] as? Bool, false)
        XCTAssertNotNil((sent[3]["parameters"] as? [String: Any])?["properties"])
    }

    func testOtherToolsAreTheApps() async throws {
        let tools = DatacircleTools()
        XCTAssertFalse(tools.handles("get_weather"))
        let call = ChatQuery.ChatCompletionMessageParam.AssistantMessageParam.ToolCallParam(id: "c1", function: .init(arguments: "{}", name: "get_weather"))
        let none = await tools.toolMessage(for: call)
        XCTAssertNil(none)
        do {
            _ = try await tools.run("get_weather", arguments: "{}")
            XCTFail("ran another tool")
        } catch let error as DatacircleError {
            XCTAssertEqual(error.message, "No tool is named \"get_weather\"")
        }
    }

    func testArguments() throws {
        let args = try Arguments(#"{"slug":" email-finder ","limit":"3","offset":2.0,"api":null}"#)
        XCTAssertEqual(try args.text("slug"), "email-finder")
        XCTAssertEqual(try args.count("limit"), 3)
        XCTAssertEqual(try args.count("offset"), 2)
        XCTAssertEqual(try args.text("api"), "")
        XCTAssertEqual(try Arguments("").values.count, 0)
        XCTAssertThrowsError(try Arguments("[1]"))
        XCTAssertThrowsError(try Arguments(#"{"limit":[1]}"#).count("limit"))
    }
}

final class StubbedAPITests: XCTestCase {
    override func setUp() {
        Stub.seen = []
    }

    func testBestPlansBriefAndToolMessage() async throws {
        Stub.answer = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "macpaw-openai-datacircle/\(DatacircleTools.version)")
            return (200, [:], #"{"api":"Email finder","slug":"email-finder","plans":[{"rank":1,"provider":"A","plan":"Pro","score":91.5,"perThousand":2.5,"page":"https://datacircle.dev/x","terms":"long","aggregators":[1,2]}]}"#)
        }
        let tools = DatacircleTools(session: Stub.session())
        let call = ChatQuery.ChatCompletionMessageParam.AssistantMessageParam.ToolCallParam(id: "c9", function: .init(arguments: #"{"slug":"Email Finder","limit":99}"#, name: DatacircleTools.bestPlansName))
        let answer = await tools.toolMessage(for: call)
        let message = try XCTUnwrap(answer)
        let sent = try decoded(String(decoding: JSONEncoder().encode(message), as: UTF8.self))
        XCTAssertEqual(sent["role"] as? String, "tool")
        XCTAssertEqual(sent["tool_call_id"] as? String, "c9")
        let content = try decoded(try XCTUnwrap(sent["content"] as? String))
        let plan = try XCTUnwrap((content["plans"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(plan.keys), ["rank", "provider", "plan", "score", "perThousand", "page"])
        XCTAssertEqual(plan["score"] as? Double, 91.5)
        XCTAssertEqual(Stub.seen.map(\.absoluteString), ["https://api.datacircle.dev/v1/apis/email-finder/best?limit=50"])
    }

    func testNotFoundIsAdvice() async throws {
        Stub.answer = { _ in (404, [:], #"{"error":"No API has the slug bright-data"}"#) }
        let tools = DatacircleTools(session: Stub.session())
        do {
            _ = try await tools.run(DatacircleTools.bestPlansName, arguments: #"{"slug":"Bright Data"}"#)
            XCTFail("no error")
        } catch let error as DatacircleError {
            XCTAssertEqual(error.status, 404)
            XCTAssertTrue(error.message.hasPrefix("No API has the slug bright-data. datacircle_list_apis gives every API's slug."), error.message)
        }
    }

    func testRateLimitWaitsOnce() async throws {
        var calls = 0
        Stub.answer = { _ in
            calls += 1
            return calls == 1 ? (429, ["Retry-After": "1"], #"{"error":"slow down"}"#) : (200, [:], "[]")
        }
        let tools = DatacircleTools(session: Stub.session())
        let started = Date()
        let out = try decoded(try await tools.run(DatacircleTools.listAPIsName, arguments: "{}"))
        XCTAssertEqual(out["total"] as? Int, 0)
        XCTAssertEqual(calls, 2)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.9)
    }

    func testServerErrorAndDownAreErrorOutputs() async throws {
        Stub.answer = { _ in (502, [:], "<html>bad gateway</html>") }
        var tools = DatacircleTools(session: Stub.session())
        let call = ChatQuery.ChatCompletionMessageParam.AssistantMessageParam.ToolCallParam(id: "c1", function: .init(arguments: #"{"slug":"x"}"#, name: DatacircleTools.providerName))
        var answer = await tools.toolMessage(for: call)
        var sent = try decoded(String(decoding: JSONEncoder().encode(try XCTUnwrap(answer)), as: UTF8.self))
        XCTAssertEqual(try decoded(sent["content"] as! String)["error"] as? String, "The Datacircle API answered 502. Try again later")

        tools = DatacircleTools(baseURL: URL(string: "http://127.0.0.1:1/v1")!)
        answer = await tools.toolMessage(for: call)
        sent = try decoded(String(decoding: JSONEncoder().encode(try XCTUnwrap(answer)), as: UTF8.self))
        let words = try XCTUnwrap(try decoded(sent["content"] as! String)["error"] as? String)
        XCTAssertTrue(words.hasPrefix("The Datacircle API can't be reached: "), words)
    }

    func testResponsesOutputs() async throws {
        Stub.answer = { _ in (200, [:], #"[{"api":"Email finder","slug":"email-finder","plans":3,"providers":2,"terms":"x"}]"#) }
        let tools = DatacircleTools(session: Stub.session())
        let response = #"""
        [{"type":"reasoning","id":"rs_1","summary":[]},
         {"type":"function_call","id":"fc_1","call_id":"call_1","name":"datacircle_list_apis","arguments":"{\"query\":\"email\"}","status":"completed"},
         {"type":"function_call","id":"fc_2","call_id":"call_2","name":"get_weather","arguments":"{}","status":"completed"}]
        """#
        let output = try JSONDecoder().decode([OutputItem].self, from: Data(response.utf8))
        let items = await tools.outputs(for: output)
        XCTAssertEqual(items.count, 1)
        let sent = try decoded(String(decoding: JSONEncoder().encode(items[0]), as: UTF8.self))
        XCTAssertEqual(sent["type"] as? String, "function_call_output")
        XCTAssertEqual(sent["call_id"] as? String, "call_1")
        let out = try decoded(try XCTUnwrap(sent["output"] as? String))
        XCTAssertEqual((out["apis"] as? [[String: Any]])?.first?["slug"] as? String, "email-finder")
    }

    func testCancel() async throws {
        Stub.answer = { _ in (429, ["Retry-After": "30"], "{}") }
        let tools = DatacircleTools(session: Stub.session())
        let task = Task { try await tools.run(DatacircleTools.listAPIsName, arguments: "{}") }
        try await Task.sleep(nanoseconds: 300_000_000)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("not canceled")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }
}

/// Each tool called on the live API: DATACIRCLE_LIVE=1 swift test.
final class LiveTests: XCTestCase {
    let tools = DatacircleTools()

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DATACIRCLE_LIVE"] == "1", "DATACIRCLE_LIVE=1 for the live calls")
    }

    func testListAPIs() async throws {
        let out = try decoded(try await tools.run(DatacircleTools.listAPIsName, arguments: #"{"query":"email finder","limit":3}"#))
        let apis = try XCTUnwrap(out["apis"] as? [[String: Any]])
        XCTAssertEqual(apis.first?["slug"] as? String, "email-finder")
        XCTAssertLessThanOrEqual(apis.count, 3)
        let all = try decoded(try await tools.run(DatacircleTools.listAPIsName, arguments: "{}"))
        XCTAssertGreaterThan(all["total"] as? Int ?? 0, 100)
        let provider = try decoded(try await tools.run(DatacircleTools.listAPIsName, arguments: #"{"query":"Bright Data"}"#))
        XCTAssertNotNil(provider["note"])
    }

    func testBestPlans() async throws {
        let out = try decoded(try await tools.run(DatacircleTools.bestPlansName, arguments: #"{"slug":"email-finder","limit":"3"}"#))
        let plans = try XCTUnwrap(out["plans"] as? [[String: Any]])
        XCTAssertEqual(plans.count, 3)
        XCTAssertEqual(plans.first?["rank"] as? Int, 1)
        XCTAssertTrue((plans.first?["page"] as? String ?? "").hasPrefix("https://datacircle.dev/"))
        do {
            _ = try await tools.run(DatacircleTools.bestPlansName, arguments: #"{"slug":"Bright Data"}"#)
            XCTFail("a provider's name as an API's slug")
        } catch let error as DatacircleError {
            XCTAssertTrue(error.message.contains("datacircle_search_plans"), error.message)
        }
        do {
            _ = try await tools.run(DatacircleTools.bestPlansName, arguments: "{}")
            XCTFail("no slug")
        } catch let error as DatacircleError {
            XCTAssertTrue(error.message.hasPrefix("Give an API's slug"), error.message)
        }
    }

    func testSearchPlans() async throws {
        let out = try decoded(try await tools.run(DatacircleTools.searchPlansName, arguments: #"{"query":"bright data","sort":"price","limit":2}"#))
        XCTAssertGreaterThan(out["total"] as? Int ?? 0, 0)
        let plans = try XCTUnwrap(out["plans"] as? [[String: Any]])
        XCTAssertEqual(plans.count, 2)
        let asAPI = try decoded(try await tools.run(DatacircleTools.searchPlansName, arguments: #"{"api":"Bright Data"}"#))
        XCTAssertTrue((asAPI["note"] as? String ?? "").hasPrefix("No API is named \"Bright Data\""))
        let slug = try decoded(try await tools.run(DatacircleTools.searchPlansName, arguments: #"{"query":"bright-data","limit":1}"#))
        XCTAssertGreaterThan(slug["total"] as? Int ?? 0, 0)
    }

    func testProvider() async throws {
        let out = try decoded(try await tools.run(DatacircleTools.providerName, arguments: #"{"slug":"Bright Data","limit":2}"#))
        XCTAssertTrue((out["about"] as? String ?? "").hasPrefix("Bright Data has plans on"), "\(out)")
        XCTAssertLessThanOrEqual((out["apis"] as? [[String: Any]])?.count ?? 9, 2)
        do {
            _ = try await tools.run(DatacircleTools.providerName, arguments: #"{"slug":"no-such-provider-xyz"}"#)
            XCTFail("an unknown provider")
        } catch let error as DatacircleError {
            XCTAssertEqual(error.status, 404)
        }
    }
}
