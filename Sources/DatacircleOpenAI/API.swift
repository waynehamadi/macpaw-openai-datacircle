import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A call the tools can't make or the API answers with no data, like for a slug it doesn't know: its words tell the
/// model what to send instead.
public struct DatacircleError: Error, LocalizedError, CustomStringConvertible, Sendable {
    /// The words the model reads, as `{"error": message}`.
    public let message: String
    /// The API's HTTP status, when it answered with one.
    public let status: Int?

    public init(_ message: String, status: Int? = nil) {
        self.message = message
        self.status = status
    }

    public var description: String { message }
    public var errorDescription: String? { message }
}

/// A JSON value as the API gives it.
enum JSON: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSON])
    case object([String: JSON])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let v = try? c.decode(Bool.self) {
            self = .bool(v)
        } else if let v = try? c.decode(Int.self) {
            self = .int(v)
        } else if let v = try? c.decode(Double.self) {
            self = .double(v)
        } else if let v = try? c.decode(String.self) {
            self = .string(v)
        } else if let v = try? c.decode([JSON].self) {
            self = .array(v)
        } else {
            self = .object(try c.decode([String: JSON].self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        case .double(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    subscript(key: String) -> JSON? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    var string: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    var number: Double? {
        switch self {
        case .int(let v): return Double(v)
        case .double(let v): return v
        default: return nil
        }
    }

    var objects: [[String: JSON]] {
        guard case .array(let items) = self else { return [] }
        return items.compactMap { if case .object(let o) = $0 { return o } else { return nil } }
    }

    /// Its JSON text, keys sorted.
    var text: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self) else { return "null" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Holds a call's URLSessionTask, so a canceled Swift task cancels it, even before it started.
private final class TaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionTask?
    private var canceled = false

    func set(_ task: URLSessionTask) {
        lock.lock()
        self.task = task
        let canceled = self.canceled
        lock.unlock()
        if canceled { task.cancel() }
    }

    func cancel() {
        lock.lock()
        canceled = true
        let task = self.task
        lock.unlock()
        task?.cancel()
    }
}

/// Calls the API: one HTTPS GET a call, with no key.
final class Client: @unchecked Sendable {
    let base: String
    let session: URLSession

    init(baseURL: URL, session: URLSession) {
        var base = baseURL.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        self.base = base
        self.session = session
    }

    /// Calls one path and gives its JSON. A 429 is waited for once, a minute at most.
    func get(_ path: String, _ query: [(String, String)] = []) async throws -> JSON {
        var address = base + path
        if !query.isEmpty {
            address += "?" + query.map { "\($0.0)=\(Client.escape($0.1))" }.joined(separator: "&")
        }
        guard let url = URL(string: address) else {
            throw DatacircleError("No address can be made of \(address)")
        }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("macpaw-openai-datacircle/\(DatacircleTools.version)", forHTTPHeaderField: "User-Agent")
        for attempt in 0..<2 {
            let (data, response) = try await fetch(request)
            if response.statusCode == 429 && attempt == 0 {
                var wait = Int(response.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 60
                if wait < 1 || wait > 60 { wait = 60 }
                try await Task.sleep(nanoseconds: UInt64(wait) * 1_000_000_000)
                continue
            }
            if (400..<500).contains(response.statusCode) {
                let words = (try? JSONDecoder().decode(JSON.self, from: data))?["error"]?.string
                throw DatacircleError(words ?? "The Datacircle API answered \(response.statusCode)", status: response.statusCode)
            }
            guard response.statusCode == 200 else {
                throw DatacircleError("The Datacircle API answered \(response.statusCode). Try again later", status: response.statusCode)
            }
            do {
                return try JSONDecoder().decode(JSON.self, from: data)
            } catch {
                throw DatacircleError("The Datacircle API's answer is no JSON. Try again later", status: response.statusCode)
            }
        }
        throw DatacircleError("The Datacircle API takes up to 60 calls a minute. Try again in a minute", status: 429)
    }

    /// A query's value, every character but letters, digits and -._~ percent-encoded (a + too, which a query parser reads
    /// as a space).
    static func escape(_ value: String) -> String {
        let kept = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters: kept) ?? value
    }

    private func fetch(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let box = TaskBox()
        let session = self.session
        let result: (Data, HTTPURLResponse) = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with: request) { data, response, error in
                    if let error = error {
                        continuation.resume(throwing: error)
                    } else if let response = response as? HTTPURLResponse {
                        continuation.resume(returning: (data ?? Data(), response))
                    } else {
                        continuation.resume(throwing: URLError(.badServerResponse))
                    }
                }
                box.set(task)
                task.resume()
            }
        } onCancel: {
            box.cancel()
        }
        return result
    }
}

/// The API's rule for a slug: the name in lowercase letters and digits, the rest a hyphen.
func slugify(_ s: String) -> String {
    var out = ""
    var dash = false
    let decomposed = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().decomposedStringWithCompatibilityMapping
    for scalar in decomposed.unicodeScalars {
        if scalar.properties.generalCategory == .nonspacingMark {
            continue
        }
        if scalar.isASCII && (("a"..."z").contains(scalar) || ("0"..."9").contains(scalar)) {
            if dash && !out.isEmpty { out.append("-") }
            dash = false
            out.unicodeScalars.append(scalar)
        } else {
            dash = true
        }
    }
    return out
}

func clamp(_ n: Int, _ low: Int, _ high: Int) -> Int { min(max(n, low), high) }
