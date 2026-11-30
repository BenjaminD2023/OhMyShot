import Foundation

/// The streamed answer, put together line by line from the service's server-sent events.
///
/// Both protocols put each event's JSON on one `data:` line, which is all that is read: event names, comments, and
/// the blank lines between events carry nothing the JSON doesn't.
struct CloudAnswer {
    let kind: CloudModel.Kind
    private(set) var text = ""
    private(set) var model: String
    private(set) var stop: Stop?
    private var sawEnd = false
    private(set) var inputTokens: Int?
    private(set) var outputTokens: Int?

    enum Stop: Equatable {
        case finished
        case length
        case incomplete
        case refused(String?)
    }

    init(kind: CloudModel.Kind, requestedModel: String) {
        self.kind = kind
        model = requestedModel
    }

    /// Takes one line of the stream. Returns false once the stream says it is done.
    mutating func take(line: String) throws -> Bool {
        guard line.hasPrefix("data:") else { return true }
        var payload = line.dropFirst(5)
        if payload.first == " " { payload = payload.dropFirst() }
        if payload == "[DONE]" {
            sawEnd = kind == .openAICompatible
            return false
        }
        let object = try Self.decode(payload)
        switch kind {
        case .openAICompatible: try takeChunk(object)
        case .anthropic: return try takeEvent(object)
        }
        return true
    }

    private static func decode(_ payload: Substring) throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else {
            throw CloudReadingError.unexpectedAnswer
        }
        return object
    }

    /// A Chat Completions chunk: `choices[0].delta.content`, and once its `finish_reason`.
    private mutating func takeChunk(_ chunk: [String: Any]) throws {
        if let error = chunk["error"] {
            let message = (error as? [String: Any])?["message"] as? String ?? error as? String
            throw CloudReadingError.service(status: 200, message: message)
        }
        updateModel(chunk["model"])
        if let usage = chunk["usage"] as? [String: Any] {
            inputTokens = usage["prompt_tokens"] as? Int ?? inputTokens
            outputTokens = usage["completion_tokens"] as? Int ?? outputTokens
        }
        guard let choice = (chunk["choices"] as? [[String: Any]])?.first else { return }
        let delta = choice["delta"] as? [String: Any]
        // A reasoning model's thoughts come as `reasoning_content` or `reasoning`, which aren't the answer.
        appendChunkText(delta?["content"])
        takeFinishReason(choice["finish_reason"] as? String)
    }

    private mutating func updateModel(_ value: Any?) {
        if let name = value as? String, !name.isEmpty { model = name }
    }

    private mutating func appendChunkText(_ content: Any?) {
        if let string = content as? String {
            text += string
        } else if let parts = content as? [[String: Any]] {
            for part in parts where part["type"] as? String == "text" {
                text += part["text"] as? String ?? ""
            }
        }
    }

    private mutating func takeFinishReason(_ reason: String?) {
        switch reason {
        case "stop"?: stop = stop ?? .finished
        case "length"?: stop = .length
        case "content_filter"?: stop = .refused(nil)
        case .some: stop = .incomplete
        case nil: break
        }
    }

    /// An event of Anthropic's Messages stream. Returns false at `message_stop`.
    private mutating func takeEvent(_ event: [String: Any]) throws -> Bool {
        let type = event["type"] as? String
        switch type {
        case "message_start": startMessage(event["message"] as? [String: Any])
        case "message_delta": takeMessageDelta(event)
        case "message_stop":
            sawEnd = true
            return false
        case "error": throw Self.eventError(event["error"] as? [String: Any])
        default: takeContent(type, from: event)
        }
        return true
    }

    private mutating func startMessage(_ message: [String: Any]?) {
        updateModel(message?["model"])
        if let usage = message?["usage"] as? [String: Any] { inputTokens = usage["input_tokens"] as? Int }
    }

    private mutating func takeContent(_ type: String?, from event: [String: Any]) {
        switch type {
        case "content_block_start": startBlock(event["content_block"] as? [String: Any])
        case "content_block_delta":
            let delta = event["delta"] as? [String: Any]
            // Thinking and its signature aren't the answer.
            if delta?["type"] as? String == "text_delta" { text += delta?["text"] as? String ?? "" }
        default: break
        }
    }

    private mutating func startBlock(_ block: [String: Any]?) {
        switch block?["type"] as? String {
        case "text":
            text += block?["text"] as? String ?? ""
        case "fallback":
            // The service went on with another model; what came before stays part of the answer.
            if let name = (block?["to"] as? [String: Any])?["model"] as? String { model = name }
        default: break
        }
    }

    private mutating func takeMessageDelta(_ event: [String: Any]) {
        let delta = event["delta"] as? [String: Any]
        if let reason = delta?["stop_reason"] as? String {
            stop = messageStop(reason, delta: delta, event: event)
        }
        if let usage = event["usage"] as? [String: Any], let output = usage["output_tokens"] as? Int { outputTokens = output }
    }

    private func messageStop(_ reason: String, delta: [String: Any]?, event: [String: Any]) -> Stop {
        switch reason {
        case "end_turn", "stop_sequence": return stop ?? .finished
        case "max_tokens": return .length
        case "refusal":
            let details = delta?["stop_details"] as? [String: Any] ?? event["stop_details"] as? [String: Any]
            return .refused(details?["explanation"] as? String)
        default: return .incomplete
        }
    }

    private static func eventError(_ error: [String: Any]?) -> CloudReadingError {
        let message = error?["message"] as? String
        switch error?["type"] as? String {
        case "overloaded_error"?: return .overloaded(message)
        case "rate_limit_error"?: return .rateLimited(message)
        case "authentication_error"?, "permission_error"?: return .keyRejected(message)
        case "not_found_error"?: return .notFound(message)
        default: return .service(status: 200, message: message)
        }
    }

    /// The reading, once the stream has ended.
    func reading(pieces: Int, scale: Double) throws -> CloudReading {
        if case .refused(let detail) = stop { throw CloudReadingError.refused(detail) }
        guard stop != nil || sawEnd || !text.isEmpty else { throw CloudReadingError.unexpectedAnswer }
        return CloudReading(
            text: Self.unwrapped(text), model: model, isComplete: stop.map { $0 == .finished } ?? sawEnd,
            inputTokens: inputTokens, outputTokens: outputTokens, pieces: pieces, scale: scale
        )
    }

    /// The text without a code fence the model put around all of it, and without blank lines at its ends.
    static func unwrapped(_ text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        while let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeFirst() }
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        if lines.count >= 2,
           let first = lines.first?.trimmingCharacters(in: .whitespaces), first.hasPrefix("```"),
           ["", "text", "plaintext", "markdown", "md"].contains(first.dropFirst(3).lowercased()),
           lines.last?.trimmingCharacters(in: .whitespaces) == "```",
           !lines.dropFirst().dropLast().contains(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }) {
            lines = Array(lines.dropFirst().dropLast())
        }
        return lines.joined(separator: "\n")
    }
}
