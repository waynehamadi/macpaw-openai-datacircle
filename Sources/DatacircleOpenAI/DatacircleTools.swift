// DatacircleOpenAI gives MacPaw's OpenAI Swift package (https://github.com/MacPaw/OpenAI) four function tools on
// Datacircle's open API: find the best GTM APIs. The API needs no key: https://api.datacircle.dev/v1 (its spec:
// https://api.datacircle.dev/v1/openapi.json). More at https://datacircle.dev

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import OpenAI

/// The four tools: `datacircle_list_apis`, `datacircle_best_plans`, `datacircle_search_plans` and `datacircle_provider`,
/// for a `ChatQuery`'s tools or a `CreateModelResponseQuery`'s. Safe to share between tasks.
public struct DatacircleTools: Sendable {
    public static let listAPIsName = "datacircle_list_apis"
    public static let bestPlansName = "datacircle_best_plans"
    public static let searchPlansName = "datacircle_search_plans"
    public static let providerName = "datacircle_provider"

    /// The four tools' names, in the order `functions`, `chatTools` and `responseTools` give them.
    public static let names = [listAPIsName, bestPlansName, searchPlansName, providerName]

    /// The API's address.
    public static let baseURL = URL(string: "https://api.datacircle.dev/v1")!

    /// This package's version, sent in each call's User-Agent.
    public static let version = "0.1.0"

    private let client: Client

    /// The four tools, calling `baseURL` through `session` (a timeout, a proxy: its configuration's).
    public init(baseURL: URL = DatacircleTools.baseURL, session: URLSession = .shared) {
        client = Client(baseURL: baseURL, session: session)
    }

    // MARK: Chat Completions

    /// The four tools' function definitions: each one's name, description and parameters (a JSON schema).
    public var functions: [ChatQuery.ChatCompletionToolParam.FunctionDefinition] {
        tools.map { .init(name: $0.name, description: $0.about, parameters: DatacircleTools.schema($0.parameters)) }
    }

    /// The four tools for a `ChatQuery`'s `tools`, beside your own.
    public var chatTools: [ChatQuery.ChatCompletionToolParam] {
        functions.map { .init(function: $0) }
    }

    /// Runs a tool call of the model's message into the tool message that answers it: the tool's JSON, or
    /// `{"error": ...}` with the API's words or the failure's, which the model reads and can call again on. `nil` for a
    /// call of another tool, which your app runs.
    public func toolMessage(for call: ChatQuery.ChatCompletionMessageParam.AssistantMessageParam.ToolCallParam) async -> ChatQuery.ChatCompletionMessageParam? {
        guard handles(call.function.name) else { return nil }
        let content = await output(call.function.name, call.function.arguments)
        return .tool(.init(content: .textContent(content), toolCallId: call.id))
    }

    /// Runs the model message's calls of the four tools, one after the other, and gives the tool message of each, in
    /// their order. Calls of other tools give none: your app runs them.
    public func toolMessages(for message: ChatResult.Choice.Message) async -> [ChatQuery.ChatCompletionMessageParam] {
        var messages: [ChatQuery.ChatCompletionMessageParam] = []
        for call in message.toolCalls ?? [] {
            if let answer = await toolMessage(for: call) { messages.append(answer) }
        }
        return messages
    }

    // MARK: Responses API

    /// The four tools for a `CreateModelResponseQuery`'s `tools`, beside your own. Their `strict` is false: their
    /// parameters may be left out, which a strict schema doesn't allow.
    public var responseTools: [Tool] {
        tools.map { .functionTool(FunctionTool(name: $0.name, description: $0.about, parameters: DatacircleTools.schema($0.parameters), strict: false)) }
    }

    /// Runs a function call of a response into the `function_call_output` item that answers it, for the next
    /// query's input: the tool's JSON, or `{"error": ...}`, as `toolMessage(for:)` gives it. `nil` for a call of
    /// another function, which your app runs.
    public func output(for call: Components.Schemas.FunctionToolCall) async -> InputItem? {
        guard handles(call.name) else { return nil }
        let content = await output(call.name, call.arguments)
        let item = JSON.object(["type": .string("function_call_output"), "call_id": .string(call.callId), "output": .string(content)])
        // Made from its JSON: the generated item's own fields differ between releases of the OpenAI package.
        guard let param = try? JSONDecoder().decode(Components.Schemas.FunctionCallOutputItemParam.self, from: Data(item.text.utf8)) else {
            return nil
        }
        return .item(.functionCallOutputItemParam(param))
    }

    /// Runs a response's calls of the four tools, its `output`, one after the other, and gives the
    /// `function_call_output` item of each, in their order. Other items and calls of other functions give none: your
    /// app runs them.
    public func outputs(for output: [OutputItem]) async -> [InputItem] {
        var items: [InputItem] = []
        for item in output {
            if case .functionToolCall(let call) = item, let answer = await self.output(for: call) {
                items.append(answer)
            }
        }
        return items
    }

    // MARK: Any call

    /// Whether `name` is one of the four tools'.
    public func handles(_ name: String) -> Bool { DatacircleTools.names.contains(name) }

    /// Calls one tool by its name on the model's arguments, a JSON object, and gives its result as JSON. A call the API
    /// answers with no data, like for a slug it doesn't know, or one the tool can't make, throws a `DatacircleError`
    /// whose words tell the model what to send instead.
    public func run(_ name: String, arguments: String) async throws -> String {
        let args = try Arguments(arguments)
        let result: JSON
        do {
            switch name {
            case DatacircleTools.listAPIsName: result = try await listAPIs(client, args)
            case DatacircleTools.bestPlansName: result = try await bestPlans(client, args)
            case DatacircleTools.searchPlansName: result = try await searchPlans(client, args)
            case DatacircleTools.providerName: result = try await provider(client, args)
            default: throw DatacircleError("No tool is named \(JSON.string(name).text)")
            }
        } catch let error as DatacircleError {
            throw error
        } catch let error as CancellationError {
            throw error
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw DatacircleError("The Datacircle API can't be reached: \(error.localizedDescription)")
        }
        return result.text
    }

    /// What the model reads of a call: its JSON, or `{"error": its words}`, which it can call again on.
    private func output(_ name: String, _ arguments: String) async -> String {
        do {
            return try await run(name, arguments: arguments)
        } catch let error as DatacircleError {
            return JSON.object(["error": .string(error.message)]).text
        } catch {
            return JSON.object(["error": .string("The call was canceled")]).text
        }
    }

    private static func schema(_ parameters: JSON) -> JSONSchema {
        // Its JSON as the model reads it, read by the OpenAI package's own decoder (true, any parameters, if it couldn't).
        (try? JSONDecoder().decode(JSONSchema.self, from: Data(parameters.text.utf8))) ?? .boolean(true)
    }
}
