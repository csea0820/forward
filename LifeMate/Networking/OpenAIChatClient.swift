import Foundation

/// OpenAI 兼容接口（`POST {baseURL}/chat/completions`）的流式客户端。
///
/// 只支持 HTTPS：工程用的是 Xcode 自动生成的 Info.plist，
/// 没有实体文件可以写 `NSAppTransportSecurity`，所以 HTTP 明文域在真机会直接被拒。
///
/// 草案的产出方式刻意不用 function calling：各家兼容实现的 `tools` 支持程度不一，
/// 用「正文末尾附一段 fenced JSON」这种纯文本约定，任何能对话的模型都能满足，
/// 解析失败就退化成「只说话不产卡」，不会把整段对话弄坏。
struct OpenAIChatClient: Sendable {

    struct Config: Sendable, Hashable {
        var baseURL: URL
        var model: String
        var apiKey: String
        var temperature: Double = 0.4

        var isUsable: Bool {
            !model.trimmed.isEmpty && !apiKey.trimmed.isEmpty
                && baseURL.scheme?.lowercased() == "https"
        }
    }

    let config: Config
    private let session: URLSession

    init(config: Config, session: URLSession = .shared) {
        self.config = config
        self.session = session
    }

    // MARK: - 请求体

    struct Message: Encodable, Sendable {
        let role: String
        let content: String
    }

    private struct Request: Encodable {
        let model: String
        let messages: [Message]
        let stream: Bool
        let temperature: Double
    }

    private struct ResponseChunk: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable { let content: String? }
            let delta: Delta?
            let finishReason: String?
            enum CodingKeys: String, CodingKey {
                case delta
                case finishReason = "finish_reason"
            }
        }
        let choices: [Choice]?
        let error: APIError?

        struct APIError: Decodable { let message: String }
    }

    // MARK: - 流式

    /// 逐 token 吐正文，`[DONE]` 或连接结束时收尾。
    /// 只 yield 展示用文本，草案 JSON 段在 `streamTurn` 里被剥掉。
    func streamText(messages: [Message]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let job = Task { [weak session] in
                do {
                    try await self.run(messages: messages, into: continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
                _ = session
            }
            continuation.onTermination = { _ in job.cancel() }
        }
    }

    private func run(messages: [Message],
                     into continuation: AsyncThrowingStream<String, Error>.Continuation) async throws {
        guard config.isUsable else { throw ChatBackendError.notConfigured }
        var request = URLRequest(url: config.baseURL.appendingPathComponent("chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 60
        request.httpBody = try LMJSON.encoder.encode(
            Request(model: config.model, messages: messages, stream: true, temperature: config.temperature))

        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ChatBackendError.transport("返回的不是 HTTP 响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            // 错误体通常是 {"error":{"message":...}}，读出来给用户看原因。
            var body = ""
            for try await line in bytes.lines {
                body += line
                if body.count > 4000 { break }
            }
            throw ChatBackendError.status(http.statusCode, detail: Self.extractMessage(body))
        }

        for try await line in bytes.lines {
            if Task.isCancelled { throw ChatBackendError.transport("已取消") }
            // SSE 的字段行以 "data:" 开头，其余（event:/id:/注释）忽略。
            guard line.hasPrefix("data:") else { continue }
            let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { return }
            guard let data = payload.data(using: .utf8) else { continue }
            guard let chunk = try? LMJSON.decoder.decode(ResponseChunk.self, from: data) else { continue }
            if let message = chunk.error?.message { throw ChatBackendError.upstream(message) }
            if let text = chunk.choices?.first?.delta?.content, !text.isEmpty {
                continuation.yield(text)
            }
        }
    }

    private static func extractMessage(_ body: String) -> String {
        guard let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = json["error"] as? [String: Any],
              let message = error["message"] as? String else { return body }
        return message
    }
}

/// 模型服务这一层独有的失败原因。落到界面时统一折成 `BackendError`。
enum ChatBackendError: Error, Sendable, Hashable {
    case notConfigured
    case status(Int, detail: String)
    case upstream(String)
    case transport(String)
}
