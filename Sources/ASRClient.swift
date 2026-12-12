import Foundation

struct ASRTranscriptionResult: Equatable {
    let text: String
    let rawText: String?
    let provider: String?
    let latencyMs: Double
    let llmMode: String?
    let llmError: String?
}

enum ASRStreamingServerEvent: Equatable {
    case ready(provider: String)
    case partial(text: String, provider: String?)
    case polishing(rawText: String, provider: String?)
    case final(ASRTranscriptionResult)
    case error(code: String, detail: String)
}

struct ASRHealthStatus {
    let isOnline: Bool
    let llmConfigured: Bool?
    let latencyMs: Int?
    let message: String?
}

struct ASRHubLLMServerConfig: Equatable {
    let enabled: Bool
    let baseURL: String
    let maskedAPIKey: String
    let model: String
    let temperature: Double?

    var isConfigured: Bool {
        enabled
            && !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

enum ASRError: LocalizedError {
    case invalidURL(String)
    case cancelled
    case network(String)
    case httpError(statusCode: Int, detail: String)
    case invalidResponse(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL(let url):
            return "无效的服务地址: \(url)"
        case .cancelled:
            return "已取消识别"
        case .network(let msg):
            return "网络错误: \(msg)"
        case .httpError(let code, let detail):
            return detail.isEmpty ? "服务端错误 (HTTP \(code))" : "HTTP \(code): \(detail)"
        case .invalidResponse(let msg):
            return "响应解析失败: \(msg)"
        }
    }

    var hudShortMessage: String {
        switch self {
        case .invalidURL:
            return "服务地址无效，请检查配置"
        case .cancelled:
            return "已取消"
        case .network(let msg):
            return "网络异常: \(Self.truncate(msg, maxChars: 24))"
        case .httpError(let code, let detail):
            if detail.isEmpty {
                return "服务报错 (HTTP \(code))"
            }
            return "识别失败(\(code)): \(Self.truncate(detail, maxChars: 20))"
        case .invalidResponse:
            return "服务端响应格式异常"
        }
    }

    private static func truncate(_ text: String, maxChars: Int) -> String {
        if text.count <= maxChars { return text }
        return String(text.prefix(maxChars)) + "…"
    }
}

final class ASRClient {
    static let shared = ASRClient()

    private let session: URLSession

    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        // 确保底层 URLSession 不会提前截断按音频时长动态放大的长请求
        config.timeoutIntervalForRequest = 360
        config.timeoutIntervalForResource = 400
        self.session = URLSession(configuration: config)
    }

    /// 根据录制音频时长与后端模式动态计算请求超时，便于单元测试
    static func computeEffectiveTimeout(durationSeconds: TimeInterval, config: ASRConfigSnapshot) -> TimeInterval {
        let baseTimeout = max(15.0, config.requestTimeoutSeconds)
        let safeDuration = max(0.0, durationSeconds)
        let isPolish = config.shouldUseServerSideLLMPolish
        let dynamicTimeout = isPolish
            ? (safeDuration * 2.5 + 35.0)
            : (safeDuration * 1.8 + 20.0)
        return min(360.0, max(baseTimeout, dynamicTimeout))
    }

    /// 构造 asr-hub 流式识别 WebSocket 地址（`http` -> `ws`，`https` -> `wss`），便于单元测试
    static func buildWebSocketURL(config: ASRConfigSnapshot) -> URL? {
        let base = config.normalizedASRHubBaseURL
        guard var components = URLComponents(string: base),
              let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty else {
            return nil
        }

        switch scheme {
        case "http":
            components.scheme = "ws"
        case "https":
            components.scheme = "wss"
        default:
            return nil
        }

        var path = components.path
        while path.hasSuffix("/") {
            path.removeLast()
        }
        components.path = "\(path)/ws/transcribe"
        components.fragment = nil
        components.queryItems = [
            URLQueryItem(name: "provider", value: config.asrHubProvider.rawValue),
            URLQueryItem(name: "llm_mode", value: config.llmModeParam),
            URLQueryItem(name: "sample_rate", value: "16000")
        ]
        return components.url
    }

    /// 解析 asr-hub `WS /ws/transcribe` 服务端 JSON 文本帧（静态纯函数，便于单元测试）
    static func parseStreamingServerMessage(
        _ text: String,
        fallbackLatencyMs: Double
    ) -> ASRStreamingServerEvent? {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data, options: []),
              let dict = obj as? [String: Any],
              let eventType = dict["type"] as? String else {
            return nil
        }

        switch eventType {
        case "ready":
            let provider = (dict["provider"] as? String) ?? ""
            return .ready(provider: provider)

        case "partial":
            let partialText = (dict["text"] as? String) ?? ""
            let provider = dict["provider"] as? String
            return .partial(text: partialText, provider: provider)

        case "status":
            guard let stage = dict["stage"] as? String, stage == "polishing" else {
                return nil
            }
            let rawText = (dict["raw_text"] as? String) ?? (dict["text"] as? String) ?? ""
            let provider = dict["provider"] as? String
            return .polishing(rawText: rawText, provider: provider)

        case "final":
            let finalText = (dict["text"] as? String) ?? (dict["refined_text"] as? String) ?? ""
            let rawText = dict["raw_text"] as? String
            let provider = dict["provider"] as? String
            let latencyMs = (dict["latency_ms"] as? NSNumber)?.doubleValue ?? fallbackLatencyMs

            var llmMode: String?
            var llmError: String?
            if let llmDict = dict["llm"] as? [String: Any] {
                llmMode = llmDict["mode"] as? String
                llmError = llmDict["error"] as? String
            }

            return .final(
                ASRTranscriptionResult(
                    text: finalText,
                    rawText: rawText,
                    provider: provider,
                    latencyMs: latencyMs,
                    llmMode: llmMode,
                    llmError: llmError
                )
            )

        case "error":
            let code = (dict["code"] as? String) ?? "unknown"
            let detail = (dict["detail"] as? String) ?? (dict["message"] as? String) ?? ""
            return .error(code: code, detail: detail)

        default:
            return nil
        }
    }

    /// 构造标准 multipart/form-data 请求体，独立静态方法便于单元测试
    static func buildMultipartBody(
        boundary: String,
        fields: [(name: String, value: String)],
        fileFieldName: String = "file",
        fileName: String = "recording.wav",
        mimeType: String = "audio/wav",
        fileData: Data
    ) -> Data {
        var body = Data()

        func appendString(_ str: String) {
            if let data = str.data(using: .utf8) {
                body.append(data)
            }
        }

        for field in fields {
            appendString("--\(boundary)\r\n")
            appendString("Content-Disposition: form-data; name=\"\(field.name)\"\r\n\r\n")
            appendString("\(field.value)\r\n")
        }

        appendString("--\(boundary)\r\n")
        appendString("Content-Disposition: form-data; name=\"\(fileFieldName)\"; filename=\"\(fileName)\"\r\n")
        appendString("Content-Type: \(mimeType)\r\n\r\n")
        body.append(fileData)
        appendString("\r\n")
        appendString("--\(boundary)--\r\n")

        return body
    }

    /// 解析 asr-hub 响应（静态纯函数，便于单元测试）
    static func parseASRHubResponse(
        data: Data,
        statusCode: Int,
        clientLatencyMs: Double
    ) -> Result<ASRTranscriptionResult, ASRError> {
        guard (200..<300).contains(statusCode) else {
            let detail = extractErrorDetail(from: data)
            return .failure(.httpError(statusCode: statusCode, detail: detail))
        }

        guard let obj = try? JSONSerialization.jsonObject(with: data, options: []),
              let dict = obj as? [String: Any] else {
            return .failure(.invalidResponse("asr-hub 返回非 JSON 对象"))
        }

        let text = (dict["text"] as? String) ?? ""
        let rawText = dict["raw_text"] as? String
        let provider = dict["provider"] as? String
        let latencyMs = (dict["latency_ms"] as? NSNumber)?.doubleValue ?? clientLatencyMs

        var llmMode: String?
        var llmError: String?
        if let llmDict = dict["llm"] as? [String: Any] {
            llmMode = llmDict["mode"] as? String
            llmError = llmDict["error"] as? String
        }

        return .success(
            ASRTranscriptionResult(
                text: text,
                rawText: rawText,
                provider: provider,
                latencyMs: latencyMs,
                llmMode: llmMode,
                llmError: llmError
            )
        )
    }

    /// 解析 OpenAI 兼容接口响应（支持 JSON 与 text/plain，便于单元测试）
    static func parseOpenAIResponse(
        data: Data,
        statusCode: Int,
        contentType: String?,
        clientLatencyMs: Double,
        modelName: String
    ) -> Result<ASRTranscriptionResult, ASRError> {
        guard (200..<300).contains(statusCode) else {
            let detail = extractErrorDetail(from: data)
            return .failure(.httpError(statusCode: statusCode, detail: detail))
        }

        let isPlainText = (contentType?.lowercased().hasPrefix("text/plain") == true)
        if isPlainText {
            let text = String(data: data, encoding: .utf8) ?? ""
            return .success(
                ASRTranscriptionResult(
                    text: text,
                    rawText: nil,
                    provider: modelName,
                    latencyMs: clientLatencyMs,
                    llmMode: nil,
                    llmError: nil
                )
            )
        }

        if let obj = try? JSONSerialization.jsonObject(with: data, options: []),
           let dict = obj as? [String: Any],
           let text = dict["text"] as? String {
            return .success(
                ASRTranscriptionResult(
                    text: text,
                    rawText: nil,
                    provider: modelName,
                    latencyMs: clientLatencyMs,
                    llmMode: nil,
                    llmError: nil
                )
            )
        }

        // 回退：若服务端虽未标记 text/plain 但直接返回纯文本
        if let fallbackText = String(data: data, encoding: .utf8) {
            let trimmed = fallbackText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !trimmed.hasPrefix("{") && !trimmed.hasPrefix("<") {
                return .success(
                    ASRTranscriptionResult(
                        text: fallbackText,
                        rawText: nil,
                        provider: modelName,
                        latencyMs: clientLatencyMs,
                        llmMode: nil,
                        llmError: nil
                    )
                )
            }
        }

        return .failure(.invalidResponse("OpenAI 接口响应缺少 text 字段"))
    }

    /// 解析 asr-hub `GET/PUT /api/config` 中的 `llm` 配置（静态纯函数，便于单元测试）
    static func parseASRHubLLMConfig(
        data: Data,
        statusCode: Int
    ) -> Result<ASRHubLLMServerConfig, ASRError> {
        guard (200..<300).contains(statusCode) else {
            let detail = extractErrorDetail(from: data)
            return .failure(.httpError(statusCode: statusCode, detail: detail))
        }

        guard let obj = try? JSONSerialization.jsonObject(with: data, options: []),
              let dict = obj as? [String: Any] else {
            return .failure(.invalidResponse("asr-hub /api/config 返回非 JSON 对象"))
        }

        let llmDict: [String: Any]?
        if let direct = dict["llm"] as? [String: Any] {
            llmDict = direct
        } else if let nestedConfig = dict["config"] as? [String: Any],
                  let nestedLLM = nestedConfig["llm"] as? [String: Any] {
            llmDict = nestedLLM
        } else {
            llmDict = nil
        }

        guard let llm = llmDict else {
            return .failure(.invalidResponse("asr-hub /api/config 响应缺少 llm 配置"))
        }

        let enabled: Bool
        if let enabledNum = llm["enabled"] as? NSNumber, CFGetTypeID(enabledNum) == CFBooleanGetTypeID() {
            enabled = enabledNum.boolValue
        } else if let enabledBool = llm["enabled"] as? Bool {
            enabled = enabledBool
        } else {
            enabled = false
        }

        let baseURL = ((llm["base_url"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let maskedAPIKey = ((llm["api_key"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let model = ((llm["model"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        let temperature: Double?
        if let tempNum = llm["temperature"] as? NSNumber, CFGetTypeID(tempNum) != CFBooleanGetTypeID() {
            temperature = tempNum.doubleValue
        } else {
            temperature = nil
        }

        return .success(
            ASRHubLLMServerConfig(
                enabled: enabled,
                baseURL: baseURL,
                maskedAPIKey: maskedAPIKey,
                model: model,
                temperature: temperature
            )
        )
    }

    /// 规范化 OpenAI 兼容 Chat Completions URL（兼容裸主机、尾部斜杠、`/v1` 或完整 `/v1/chat/completions`）
    static func buildChatCompletionsURL(from baseURL: String) -> URL? {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty,
              let parsedBase = URL(string: trimmed),
              let scheme = parsedBase.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              parsedBase.host != nil else {
            return nil
        }

        let endpointString: String
        if trimmed.lowercased().hasSuffix("/chat/completions") {
            endpointString = trimmed
        } else if parsedBase.path.isEmpty || parsedBase.path == "/" {
            endpointString = "\(trimmed)/v1/chat/completions"
        } else {
            endpointString = "\(trimmed)/chat/completions"
        }

        return URL(string: endpointString)
    }

    /// 解析 OpenAI 兼容 `/chat/completions` 响应（静态纯函数，便于单元测试）
    static func parseOpenAIChatCompletionResponse(
        data: Data,
        statusCode: Int
    ) -> Result<String, ASRError> {
        guard (200..<300).contains(statusCode) else {
            let detail = extractErrorDetail(from: data)
            return .failure(.httpError(statusCode: statusCode, detail: detail))
        }

        guard let obj = try? JSONSerialization.jsonObject(with: data, options: []),
              let dict = obj as? [String: Any],
              let choices = dict["choices"] as? [[String: Any]],
              let firstChoice = choices.first,
              let message = firstChoice["message"] as? [String: Any] else {
            return .failure(.invalidResponse("LLM 响应缺少 choices[0].message"))
        }

        let extractedContent: String?
        if let str = message["content"] as? String {
            extractedContent = str
        } else if let parts = message["content"] as? [[String: Any]] {
            let texts = parts.compactMap { part -> String? in
                if let text = part["text"] as? String, !text.isEmpty {
                    return text
                }
                return nil
            }
            extractedContent = texts.isEmpty ? nil : texts.joined()
        } else {
            extractedContent = nil
        }

        guard let content = extractedContent else {
            return .failure(.invalidResponse("LLM 响应缺少 choices[0].message.content"))
        }

        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(.invalidResponse("LLM 返回内容为空"))
        }

        return .success(trimmed)
    }

    private static func extractErrorDetail(from data: Data) -> String {
        if let obj = try? JSONSerialization.jsonObject(with: data, options: []),
           let dict = obj as? [String: Any] {
            if let detail = dict["detail"] as? String, !detail.isEmpty {
                return detail
            }
            if let detailList = dict["detail"] as? [[String: Any]] {
                let msgs = detailList.compactMap { $0["msg"] as? String }
                if !msgs.isEmpty {
                    return msgs.joined(separator: "; ")
                }
            }
            if let errorDict = dict["error"] as? [String: Any],
               let msg = errorDict["message"] as? String, !msg.isEmpty {
                return msg
            }
            if let msg = dict["message"] as? String, !msg.isEmpty {
                return msg
            }
        }

        if let raw = String(data: data, encoding: .utf8) {
            let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                return String(cleaned.prefix(160))
            }
        }
        return ""
    }

    /// 上传 WAV 进行在线转写，按音频时长动态计算超时，返回可随时取消的 URLSessionDataTask
    @discardableResult
    func transcribe(
        wavData: Data,
        durationSeconds: TimeInterval,
        config: ASRConfigSnapshot,
        completion: @escaping (Result<ASRTranscriptionResult, ASRError>) -> Void
    ) -> URLSessionDataTask? {
        let endpointString: String
        let fields: [(name: String, value: String)]

        switch config.backendType {
        case .asrHub:
            endpointString = "\(config.normalizedASRHubBaseURL)/api/transcribe"
            fields = [
                ("provider", config.asrHubProvider.rawValue),
                ("llm_mode", config.llmModeParam)
            ]
        case .openAICompat:
            endpointString = config.normalizedOpenAIEndpointURL
            fields = [
                ("model", config.normalizedOpenAIModel),
                ("response_format", "json")
            ]
        }

        guard let url = URL(string: endpointString),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            DispatchQueue.main.async {
                completion(.failure(.invalidURL(endpointString)))
            }
            return nil
        }

        let boundary = "Boundary-F5Relay-\(UUID().uuidString)"
        let body = Self.buildMultipartBody(
            boundary: boundary,
            fields: fields,
            fileFieldName: "file",
            fileName: "recording.wav",
            mimeType: "audio/wav",
            fileData: wavData
        )

        let effectiveTimeout = Self.computeEffectiveTimeout(durationSeconds: durationSeconds, config: config)
        KeyInterceptor.shared.log(
            "[ASRClient] 发起识别请求: target=\(config.logSafeTargetDescription), audio=\(String(format: "%.2f", durationSeconds))s, effectiveTimeout=\(String(format: "%.1f", effectiveTimeout))s"
        )

        var request = URLRequest(url: url, timeoutInterval: effectiveTimeout)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("\(body.count)", forHTTPHeaderField: "Content-Length")

        if config.backendType == .openAICompat {
            let apiKey = config.openAIAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !apiKey.isEmpty {
                // 注意：绝不将 Authorization / API Key 写入日志
                request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }
        }

        request.httpBody = body
        let startTime = Date()

        let task = session.dataTask(with: request) { data, response, error in
            let elapsedMs = Date().timeIntervalSince(startTime) * 1000.0

            if let err = error as NSError? {
                if err.domain == NSURLErrorDomain && err.code == NSURLErrorCancelled {
                    DispatchQueue.main.async { completion(.failure(.cancelled)) }
                    return
                }
                DispatchQueue.main.async { completion(.failure(.network(err.localizedDescription))) }
                return
            }

            guard let httpResponse = response as? HTTPURLResponse else {
                DispatchQueue.main.async { completion(.failure(.invalidResponse("非 HTTP 响应"))) }
                return
            }

            let responseData = data ?? Data()
            let parsed: Result<ASRTranscriptionResult, ASRError>

            switch config.backendType {
            case .asrHub:
                parsed = Self.parseASRHubResponse(
                    data: responseData,
                    statusCode: httpResponse.statusCode,
                    clientLatencyMs: elapsedMs
                )
            case .openAICompat:
                let contentType = httpResponse.value(forHTTPHeaderField: "Content-Type")
                parsed = Self.parseOpenAIResponse(
                    data: responseData,
                    statusCode: httpResponse.statusCode,
                    contentType: contentType,
                    clientLatencyMs: elapsedMs,
                    modelName: config.hudProviderLabel
                )
            }

            DispatchQueue.main.async {
                completion(parsed)
            }
        }

        task.resume()
        return task
    }

    /// 检查 asr-hub 在线状态 (GET <baseURL>/health, 3s 超时)
    @discardableResult
    func checkHealth(baseURL: String, completion: @escaping (ASRHealthStatus) -> Void) -> URLSessionDataTask? {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }

        guard let url = URL(string: "\(trimmed)/health"),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            DispatchQueue.main.async {
                completion(ASRHealthStatus(isOnline: false, llmConfigured: nil, latencyMs: nil, message: "地址无效"))
            }
            return nil
        }

        var request = URLRequest(url: url, timeoutInterval: 3.0)
        request.httpMethod = "GET"
        let start = Date()

        let task = session.dataTask(with: request) { data, response, error in
            let elapsedMs = Int(Date().timeIntervalSince(start) * 1000.0)
            if let error = error {
                DispatchQueue.main.async {
                    completion(ASRHealthStatus(isOnline: false, llmConfigured: nil, latencyMs: nil, message: error.localizedDescription))
                }
                return
            }

            guard let httpResponse = response as? HTTPURLResponse,
                  (200..<300).contains(httpResponse.statusCode) else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                DispatchQueue.main.async {
                    completion(ASRHealthStatus(isOnline: false, llmConfigured: nil, latencyMs: nil, message: "HTTP \(code)"))
                }
                return
            }

            var llmConfigured: Bool? = nil
            if let data = data,
               let obj = try? JSONSerialization.jsonObject(with: data, options: []),
               let dict = obj as? [String: Any] {
                llmConfigured = dict["llm_configured"] as? Bool
            }

            DispatchQueue.main.async {
                completion(ASRHealthStatus(isOnline: true, llmConfigured: llmConfigured, latencyMs: elapsedMs, message: nil))
            }
        }

        task.resume()
        return task
    }

    /// 读取 asr-hub 服务端 LLM 配置 (GET <baseURL>/api/config, 3s 超时)
    @discardableResult
    func fetchASRHubLLMConfig(
        baseURL: String,
        completion: @escaping (Result<ASRHubLLMServerConfig, ASRError>) -> Void
    ) -> URLSessionDataTask? {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }

        let endpointString = "\(trimmed)/api/config"
        guard let url = URL(string: endpointString),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              url.host != nil else {
            DispatchQueue.main.async {
                completion(.failure(.invalidURL(endpointString)))
            }
            return nil
        }

        var request = URLRequest(url: url, timeoutInterval: 3.0)
        request.httpMethod = "GET"

        let task = session.dataTask(with: request) { data, response, error in
            if let err = error as NSError? {
                if err.domain == NSURLErrorDomain && err.code == NSURLErrorCancelled {
                    DispatchQueue.main.async { completion(.failure(.cancelled)) }
                    return
                }
                DispatchQueue.main.async { completion(.failure(.network(err.localizedDescription))) }
                return
            }

            guard let httpResponse = response as? HTTPURLResponse else {
                DispatchQueue.main.async { completion(.failure(.invalidResponse("非 HTTP 响应"))) }
                return
            }

            let parsed = Self.parseASRHubLLMConfig(data: data ?? Data(), statusCode: httpResponse.statusCode)
            DispatchQueue.main.async {
                completion(parsed)
            }
        }

        task.resume()
        return task
    }

    /// 构造 asr-hub `PUT /api/config` 的部分更新 JSON 字典（空字符串字段一律省略，避免误清空服务端既有配置）
    static func buildASRHubLLMUpdatePayload(
        enabled: Bool,
        llmBaseURL: String?,
        model: String?,
        apiKey: String?
    ) -> [String: Any] {
        var llmPayload: [String: Any] = ["enabled": enabled]
        if let trimmedURL = llmBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmedURL.isEmpty {
            llmPayload["base_url"] = trimmedURL
        }
        if let trimmedModel = model?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmedModel.isEmpty {
            llmPayload["model"] = trimmedModel
        }
        if let trimmedKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmedKey.isEmpty {
            llmPayload["api_key"] = trimmedKey
        }
        return ["llm": llmPayload]
    }

    /// 根据输入文本长度与基础超时动态计算客户端直连 LLM 润色超时，便于单元测试
    static func computeDirectPolishTimeout(textLength: Int, config: ASRConfigSnapshot) -> TimeInterval {
        let baseTimeout = max(15.0, config.requestTimeoutSeconds)
        let dynamicTimeout = Double(max(0, textLength)) * 0.04 + 25.0
        return min(120.0, max(baseTimeout, dynamicTimeout))
    }

    /// 更新 asr-hub 服务端 LLM 配置 (PUT <baseURL>/api/config, 5s 超时)
    /// 空的 base_url / model / api_key 一律省略以保留服务端现有配置，且绝不记录任何密钥日志
    @discardableResult
    func updateASRHubLLMConfig(
        baseURL: String,
        enabled: Bool,
        llmBaseURL: String?,
        model: String?,
        apiKey: String?,
        completion: @escaping (Result<ASRHubLLMServerConfig, ASRError>) -> Void
    ) -> URLSessionDataTask? {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }

        let endpointString = "\(trimmed)/api/config"
        guard let url = URL(string: endpointString),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              url.host != nil else {
            DispatchQueue.main.async {
                completion(.failure(.invalidURL(endpointString)))
            }
            return nil
        }

        let trimmedLLMBaseURL = (llmBaseURL ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = (model ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKey = (apiKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        let payload = Self.buildASRHubLLMUpdatePayload(
            enabled: enabled,
            llmBaseURL: llmBaseURL,
            model: model,
            apiKey: apiKey
        )
        guard let body = try? JSONSerialization.data(withJSONObject: payload, options: []) else {
            DispatchQueue.main.async {
                completion(.failure(.invalidResponse("无法序列化 LLM 配置 JSON")))
            }
            return nil
        }

        KeyInterceptor.shared.log(
            "[ASRClient] 更新 asr-hub LLM 配置: endpoint=\(endpointString), enabled=\(enabled), llmBaseURL=\(trimmedLLMBaseURL.isEmpty ? "<unchanged>" : trimmedLLMBaseURL), model=\(trimmedModel.isEmpty ? "<unchanged>" : trimmedModel), updateKey=\(!trimmedKey.isEmpty)"
        )

        var request = URLRequest(url: url, timeoutInterval: 5.0)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let task = session.dataTask(with: request) { [weak self] data, response, error in
            if let err = error as NSError? {
                if err.domain == NSURLErrorDomain && err.code == NSURLErrorCancelled {
                    DispatchQueue.main.async { completion(.failure(.cancelled)) }
                    return
                }
                DispatchQueue.main.async { completion(.failure(.network(err.localizedDescription))) }
                return
            }

            guard let httpResponse = response as? HTTPURLResponse else {
                DispatchQueue.main.async { completion(.failure(.invalidResponse("非 HTTP 响应"))) }
                return
            }

            let responseData = data ?? Data()
            let parsed = Self.parseASRHubLLMConfig(data: responseData, statusCode: httpResponse.statusCode)
            switch parsed {
            case .success(let serverCfg):
                DispatchQueue.main.async { completion(.success(serverCfg)) }
            case .failure(let err):
                // 若 2xx 响应未回显完整 llm 字段，自动回读 GET /api/config 获取最新状态
                if (200..<300).contains(httpResponse.statusCode), let self = self {
                    _ = self.fetchASRHubLLMConfig(baseURL: trimmed, completion: completion)
                } else {
                    DispatchQueue.main.async { completion(.failure(err)) }
                }
            }
        }

        task.resume()
        return task
    }

    /// 客户端直连 OpenAI 兼容 LLM 执行润色，返回可随时取消的 URLSessionDataTask（按文本长度动态缩放超时）
    @discardableResult
    func polishTextDirect(
        text: String,
        config: ASRConfigSnapshot,
        completion: @escaping (Result<String, ASRError>) -> Void
    ) -> URLSessionDataTask? {
        let timeout = Self.computeDirectPolishTimeout(textLength: text.count, config: config)
        return polishTextDirect(
            text: text,
            baseURL: config.normalizedClientLLMBaseURL,
            model: config.normalizedClientLLMModel,
            apiKey: config.clientLLMAPIKey,
            systemPrompt: config.normalizedClientLLMSystemPrompt,
            timeoutSeconds: timeout,
            completion: completion
        )
    }

    @discardableResult
    private func polishTextDirect(
        text: String,
        baseURL: String,
        model: String,
        apiKey: String,
        systemPrompt: String,
        timeoutSeconds: TimeInterval,
        completion: @escaping (Result<String, ASRError>) -> Void
    ) -> URLSessionDataTask? {
        guard let url = Self.buildChatCompletionsURL(from: baseURL) else {
            DispatchQueue.main.async {
                completion(.failure(.invalidURL(baseURL)))
            }
            return nil
        }

        let resolvedModel = model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? ASRConfig.defaultClientLLMModel
            : model.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedPrompt = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? ASRConfig.defaultClientLLMSystemPrompt
            : systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)

        let payload: [String: Any] = [
            "model": resolvedModel,
            "temperature": 0.2,
            "messages": [
                ["role": "system", "content": resolvedPrompt],
                ["role": "user", "content": text]
            ]
        ]

        guard let body = try? JSONSerialization.data(withJSONObject: payload, options: []) else {
            DispatchQueue.main.async {
                completion(.failure(.invalidResponse("无法序列化直连 LLM 请求体")))
            }
            return nil
        }

        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        KeyInterceptor.shared.log(
            "[ASRClient] 发起客户端直连 LLM 润色: endpoint=\(url.absoluteString), model=\(resolvedModel), auth=\(trimmedKey.isEmpty ? "none" : "bearer"), inputChars=\(text.count)"
        )

        var request = URLRequest(url: url, timeoutInterval: timeoutSeconds)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !trimmedKey.isEmpty {
            // 绝不将 Authorization / API Key 写入日志
            request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = body

        let task = session.dataTask(with: request) { data, response, error in
            if let err = error as NSError? {
                if err.domain == NSURLErrorDomain && err.code == NSURLErrorCancelled {
                    DispatchQueue.main.async { completion(.failure(.cancelled)) }
                    return
                }
                DispatchQueue.main.async { completion(.failure(.network(err.localizedDescription))) }
                return
            }

            guard let httpResponse = response as? HTTPURLResponse else {
                DispatchQueue.main.async { completion(.failure(.invalidResponse("非 HTTP 响应"))) }
                return
            }

            let parsed = Self.parseOpenAIChatCompletionResponse(
                data: data ?? Data(),
                statusCode: httpResponse.statusCode
            )
            DispatchQueue.main.async {
                completion(parsed)
            }
        }

        task.resume()
        return task
    }

    /// 测试客户端直连 LLM 润色是否可用，返回 (ok, outputOrError, latencyMs)
    @discardableResult
    func testClientLLM(
        baseURL: String,
        model: String,
        apiKey: String,
        completion: @escaping (Bool, String, Int) -> Void
    ) -> URLSessionDataTask? {
        let start = Date()
        let prompt = ASRConfig.shared.snapshot().normalizedClientLLMSystemPrompt
        return polishTextDirect(
            text: "呃那个测试一下润色功能",
            baseURL: baseURL,
            model: model,
            apiKey: apiKey,
            systemPrompt: prompt,
            timeoutSeconds: 30.0
        ) { result in
            let elapsedMs = Int(Date().timeIntervalSince(start) * 1000.0)
            switch result {
            case .success(let output):
                completion(true, output, elapsedMs)
            case .failure(let error):
                completion(false, error.localizedDescription, elapsedMs)
            }
        }
    }
}

/// 原生 `URLSessionWebSocketTask` 实时流式听写会话（对接 `asr-hub` `WS /ws/transcribe`）
final class ASRStreamingSession: NSObject, URLSessionWebSocketDelegate {
    private static let maxPendingPCMBytes = 2 * 1024 * 1024 // 2 MB 预连接缓冲上限
    private static let connectTimeoutSeconds: TimeInterval = 6.0
    private static let peerCloseDrainSeconds: TimeInterval = 0.5
    private static let queueKey = DispatchSpecificKey<UInt8>()

    private let config: ASRConfigSnapshot
    private let url: URL
    private let queue = DispatchQueue(label: "com.lynn.F5Relay.wsStreamingQueue", qos: .userInitiated)
    private let cancelLock = NSLock()
    private var _isCancelled = false

    // 回调始终在主线程派发；保证最多触发一次终态回调（onFinal 或 onFailure），且 cancel() 后绝不再触发任何回调
    var onReady: ((String) -> Void)?
    var onPartial: ((String, String?) -> Void)?
    var onPolishing: ((String, String?) -> Void)?
    var onFinal: ((ASRTranscriptionResult) -> Void)?
    var onFailure: ((ASRError) -> Void)?

    // 以下状态仅在 `queue` 上访问
    private var urlSession: URLSession?
    private var webSocketTask: URLSessionWebSocketTask?
    private var isStarted = false
    private var isOpen = false
    private var isFinishedRequested = false
    private var isTerminated = false
    private var peerCloseCode: URLSessionWebSocketTask.CloseCode?
    private var pendingPCMChunks: [Data] = []
    private var pendingPCMByteCount: Int = 0
    private var finishRequestedAt: Date?
    private var connectTimeoutWorkItem: DispatchWorkItem?
    private var finishTimeoutWorkItem: DispatchWorkItem?
    private var peerCloseDrainWorkItem: DispatchWorkItem?

    init?(config: ASRConfigSnapshot) {
        guard let wsURL = ASRClient.buildWebSocketURL(config: config) else {
            return nil
        }
        self.config = config
        self.url = wsURL
        super.init()
        self.queue.setSpecific(key: Self.queueKey, value: 1)
    }

    func start() {
        queue.async { [weak self] in
            guard let self = self, !self.isStarted, !self.isTerminated else { return }
            self.isStarted = true

            let sessionConfig = URLSessionConfiguration.ephemeral
            sessionConfig.waitsForConnectivity = false
            sessionConfig.timeoutIntervalForRequest = 360
            sessionConfig.timeoutIntervalForResource = 400

            let delegateQueue = OperationQueue()
            delegateQueue.maxConcurrentOperationCount = 1
            delegateQueue.underlyingQueue = self.queue

            let session = URLSession(configuration: sessionConfig, delegate: self, delegateQueue: delegateQueue)
            let request = URLRequest(url: self.url, timeoutInterval: 360.0)
            let task = session.webSocketTask(with: request)

            self.urlSession = session
            self.webSocketTask = task

            let connectTimer = DispatchWorkItem { [weak self] in
                guard let self = self, !self.isTerminated, !self.isOpen else { return }
                self.failOnQueue(.network("实时字幕连接超时"))
            }
            self.connectTimeoutWorkItem = connectTimer
            self.queue.asyncAfter(deadline: .now() + Self.connectTimeoutSeconds, execute: connectTimer)

            KeyInterceptor.shared.log("[ASRStreaming] 发起实时字幕 WebSocket 连接: \(self.url.absoluteString)")
            task.resume()
        }
    }

    func sendPCM(_ data: Data) {
        guard !data.isEmpty, !isCancelledSync() else { return }
        queue.async { [weak self] in
            guard let self = self, !self.isTerminated, !self.isFinishedRequested else { return }
            if self.isOpen {
                self.sendBinaryFrameOnQueue(data)
            } else {
                self.enqueuePendingPCMOnQueue(data)
            }
        }
    }

    func finish(durationSeconds: TimeInterval) {
        guard !isCancelledSync() else { return }
        queue.async { [weak self] in
            guard let self = self, !self.isTerminated, !self.isFinishedRequested else { return }
            self.isFinishedRequested = true
            self.finishRequestedAt = Date()

            let timeout = ASRClient.computeEffectiveTimeout(durationSeconds: durationSeconds, config: self.config)
            let timeoutItem = DispatchWorkItem { [weak self] in
                guard let self = self, !self.isTerminated else { return }
                self.failOnQueue(.network("实时转写响应超时 (\(Int(timeout))s)"))
            }
            self.finishTimeoutWorkItem?.cancel()
            self.finishTimeoutWorkItem = timeoutItem
            self.queue.asyncAfter(deadline: .now() + timeout, execute: timeoutItem)

            if self.isOpen {
                self.sendControlFrameOnQueue(type: "finish")
            }
        }
    }

    func cancel() {
        cancelLock.lock()
        _isCancelled = true
        cancelLock.unlock()

        queue.async { [weak self] in
            guard let self = self, !self.isTerminated else { return }
            self.isTerminated = true
            self.cancelTimersOnQueue()
            self.pendingPCMChunks.removeAll(keepingCapacity: false)
            self.pendingPCMByteCount = 0
            self.clearCallbacksOnQueue()

            let task = self.webSocketTask
            let session = self.urlSession
            let wasOpen = self.isOpen
            self.webSocketTask = nil
            self.urlSession = nil
            self.isOpen = false

            if wasOpen, let task = task {
                task.send(.string("{\"type\":\"cancel\"}")) { _ in
                    task.cancel(with: .normalClosure, reason: nil)
                    session?.invalidateAndCancel()
                }
                self.queue.asyncAfter(deadline: .now() + 0.3) {
                    session?.invalidateAndCancel()
                }
            } else {
                task?.cancel(with: .goingAway, reason: nil)
                session?.invalidateAndCancel()
            }
        }
    }

    // MARK: - URLSessionWebSocketDelegate (回调运行在 self.queue)

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        guard !isTerminated, webSocketTask === self.webSocketTask else { return }
        connectTimeoutWorkItem?.cancel()
        connectTimeoutWorkItem = nil
        isOpen = true

        if !pendingPCMChunks.isEmpty {
            let queued = pendingPCMChunks
            pendingPCMChunks.removeAll(keepingCapacity: false)
            pendingPCMByteCount = 0
            for chunk in queued {
                sendBinaryFrameOnQueue(chunk)
            }
        }

        if isFinishedRequested {
            sendControlFrameOnQueue(type: "finish")
        }

        receiveNextMessageOnQueue()
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        guard !isTerminated, webSocketTask === self.webSocketTask else { return }
        // 不在此处立即 fail：服务端可能在发完 final/error 后立即关闭连接，等待 receive 循环排空已入队帧
        peerCloseCode = closeCode
        schedulePeerCloseDrainTimerOnQueue(reason: "实时字幕连接已断开 (code=\(closeCode.rawValue))")
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard !isTerminated, task === self.webSocketTask else { return }
        if let error = error {
            if !isOpen {
                // 握手阶段失败，无已入队文本帧需要排空，立即失败触发 HTTP 回退
                handleSocketErrorOnQueue(error)
            } else {
                let message = peerCloseCode.map { "实时字幕连接已断开 (code=\($0.rawValue))" }
                    ?? error.localizedDescription
                schedulePeerCloseDrainTimerOnQueue(reason: message)
            }
        } else if isOpen {
            let message = peerCloseCode.map { "实时字幕连接已断开 (code=\($0.rawValue))" }
                ?? "实时字幕连接提前结束"
            schedulePeerCloseDrainTimerOnQueue(reason: message)
        } else {
            failOnQueue(.network("实时字幕连接提前结束"))
        }
    }

    // MARK: - 内部队列方法

    private func runOnQueue(_ block: @escaping () -> Void) {
        if DispatchQueue.getSpecific(key: Self.queueKey) != nil {
            block()
        } else {
            queue.async(execute: block)
        }
    }

    private func schedulePeerCloseDrainTimerOnQueue(reason: String) {
        guard !isTerminated, peerCloseDrainWorkItem == nil else { return }
        let drainItem = DispatchWorkItem { [weak self] in
            guard let self = self, !self.isTerminated else { return }
            self.failOnQueue(.network(reason))
        }
        peerCloseDrainWorkItem = drainItem
        queue.asyncAfter(deadline: .now() + Self.peerCloseDrainSeconds, execute: drainItem)
    }

    private func isCancelledSync() -> Bool {
        cancelLock.lock()
        defer { cancelLock.unlock() }
        return _isCancelled
    }

    private func enqueuePendingPCMOnQueue(_ data: Data) {
        guard data.count <= Self.maxPendingPCMBytes else { return }
        while !pendingPCMChunks.isEmpty && pendingPCMByteCount + data.count > Self.maxPendingPCMBytes {
            let dropped = pendingPCMChunks.removeFirst()
            pendingPCMByteCount -= dropped.count
        }
        pendingPCMChunks.append(data)
        pendingPCMByteCount += data.count
    }

    private func sendBinaryFrameOnQueue(_ data: Data) {
        guard !isTerminated, let task = webSocketTask else { return }
        task.send(.data(data)) { [weak self] error in
            guard let self = self, let error = error else { return }
            self.runOnQueue {
                guard !self.isTerminated else { return }
                self.handleSocketErrorOnQueue(error)
            }
        }
    }

    private func sendControlFrameOnQueue(type: String) {
        guard !isTerminated, let task = webSocketTask else { return }
        task.send(.string("{\"type\":\"\(type)\"}")) { [weak self] error in
            guard let self = self, let error = error else { return }
            self.runOnQueue {
                guard !self.isTerminated else { return }
                self.handleSocketErrorOnQueue(error)
            }
        }
    }

    private func receiveNextMessageOnQueue() {
        guard !isTerminated, let task = webSocketTask else { return }
        task.receive { [weak self] result in
            guard let self = self else { return }
            self.runOnQueue {
                guard !self.isTerminated else { return }
                switch result {
                case .success(let message):
                    switch message {
                    case .string(let text):
                        self.handleServerTextOnQueue(text)
                    case .data(let data):
                        if let text = String(data: data, encoding: .utf8) {
                            self.handleServerTextOnQueue(text)
                        }
                    @unknown default:
                        break
                    }
                    if !self.isTerminated {
                        self.receiveNextMessageOnQueue()
                    }
                case .failure(let error):
                    self.handleSocketErrorOnQueue(error)
                }
            }
        }
    }

    private func handleServerTextOnQueue(_ text: String) {
        let fallbackLatencyMs: Double
        if let finishAt = finishRequestedAt {
            fallbackLatencyMs = max(0, Date().timeIntervalSince(finishAt) * 1000.0)
        } else {
            fallbackLatencyMs = 0
        }

        guard let event = ASRClient.parseStreamingServerMessage(text, fallbackLatencyMs: fallbackLatencyMs) else {
            return
        }

        switch event {
        case .ready(let provider):
            let callback = onReady
            DispatchQueue.main.async { [weak self] in
                guard let self = self, !self.isCancelledSync() else { return }
                callback?(provider)
            }

        case .partial(let partialText, let provider):
            let callback = onPartial
            DispatchQueue.main.async { [weak self] in
                guard let self = self, !self.isCancelledSync() else { return }
                callback?(partialText, provider)
            }

        case .polishing(let rawText, let provider):
            let callback = onPolishing
            DispatchQueue.main.async { [weak self] in
                guard let self = self, !self.isCancelledSync() else { return }
                callback?(rawText, provider)
            }

        case .final(let result):
            completeFinalOnQueue(result)

        case .error(let code, let detail):
            let message = detail.isEmpty ? "流式识别错误 (\(code))" : detail
            failOnQueue(.network(message))
        }
    }

    private func handleSocketErrorOnQueue(_ error: Error) {
        let nsError = error as NSError
        if isCancelledSync() || (nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled) {
            isTerminated = true
            teardownResourcesOnQueue(closeCode: .normalClosure)
            return
        }
        let message = peerCloseCode.map { "实时字幕连接已断开 (code=\($0.rawValue))" } ?? error.localizedDescription
        failOnQueue(.network(message))
    }

    private func completeFinalOnQueue(_ result: ASRTranscriptionResult) {
        guard !isTerminated else { return }
        isTerminated = true
        let callback = onFinal
        teardownResourcesOnQueue(closeCode: .normalClosure)

        DispatchQueue.main.async { [weak self] in
            guard let self = self, !self.isCancelledSync() else { return }
            callback?(result)
        }
    }

    private func failOnQueue(_ error: ASRError) {
        guard !isTerminated else { return }
        isTerminated = true
        let callback = onFailure
        teardownResourcesOnQueue(closeCode: .goingAway)

        DispatchQueue.main.async { [weak self] in
            guard let self = self, !self.isCancelledSync() else { return }
            callback?(error)
        }
    }

    private func teardownResourcesOnQueue(closeCode: URLSessionWebSocketTask.CloseCode) {
        cancelTimersOnQueue()
        pendingPCMChunks.removeAll(keepingCapacity: false)
        pendingPCMByteCount = 0
        clearCallbacksOnQueue()

        let task = webSocketTask
        let session = urlSession
        webSocketTask = nil
        urlSession = nil
        isOpen = false
        peerCloseCode = nil

        task?.cancel(with: closeCode, reason: nil)
        session?.invalidateAndCancel()
    }

    private func cancelTimersOnQueue() {
        connectTimeoutWorkItem?.cancel()
        connectTimeoutWorkItem = nil
        finishTimeoutWorkItem?.cancel()
        finishTimeoutWorkItem = nil
        peerCloseDrainWorkItem?.cancel()
        peerCloseDrainWorkItem = nil
    }

    private func clearCallbacksOnQueue() {
        onReady = nil
        onPartial = nil
        onPolishing = nil
        onFinal = nil
        onFailure = nil
    }
}
