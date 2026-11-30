import Foundation

/// RunningHub OpenAPI 客户端（URLSession async/await）。
///
/// 协议要点（2026 公开文档确认）：
/// - 认证：Header Authorization: Bearer <key>，body 内也带 apiKey。
/// - 上传：POST /openapi/v2/media/upload/binary，multipart 字段名 file；
///   返回 data.fileName（节点用），不是 download_url。
/// - AI 应用：POST /task/openapi/ai-app/run  (webappId)
/// - 工作流：POST /task/openapi/create      (workflowId)
/// - 结果：POST /task/openapi/outputs
///   code=0 成功；804 运行中；813 排队中；805 失败。
/// - 取消：POST /task/openapi/cancel
final class APIClient {
    private let apiKey: String
    private let baseURL: String
    private let endpoints: [String: String]
    private let session: URLSession
    private let decoder: JSONDecoder = JSONDecoder()

    init(apiKey: String, baseURL: String, endpoints: [String: String]) {
        self.apiKey = apiKey
        self.baseURL = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        self.endpoints = endpoints
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 300
        self.session = URLSession(configuration: cfg)
    }

    private func url(for key: String) -> URL {
        let path = endpoints[key] ?? ""
        return URL(string: baseURL + path)!
    }

    // MARK: - 通用 JSON POST

    private func postJSON<T: Decodable>(_ key: String, body: [String: Any]) async throws -> ApiEnvelope<T> {
        var payload = body
        payload["apiKey"] = apiKey
        var req = URLRequest(url: url(for: key))
        req.httpMethod = "POST"
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload, options: [])

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw APIError.invalidResponse("非 HTTP 响应")
        }
        guard http.statusCode == 200 else {
            throw APIError.http(status: http.statusCode, body: String(data: data, encoding: .utf8) ?? "")
        }
        do {
            return try decoder.decode(ApiEnvelope<T>.self, from: data)
        } catch {
            throw APIError.invalidResponse(String(data: data, encoding: .utf8) ?? error.localizedDescription)
        }
    }

    // MARK: - 上传

    /// 上传本地文件。fileURL 为相册/文件选择器导出的临时文件。
    func upload(fileURL: URL, progress: ((Double) -> Void)? = nil) async throws -> UploadResult {
        var req = URLRequest(url: url(for: "upload"))
        req.httpMethod = "POST"
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        let boundary = "Boundary-\(UUID().uuidString)"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let filename = fileURL.lastPathComponent
        let mime = Self.mimeType(for: filename)
        let fileData = try Data(contentsOf: fileURL)

        var body = Data()
        body.append("--\(boundary)\r\n")
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n")
        body.append("Content-Type: \(mime)\r\n\r\n")
        body.append(fileData)
        body.append("\r\n--\(boundary)--\r\n")
        req.httpBody = body
        progress?(1.0)

        let (data, resp) = try await session.upload(for: req, from: body)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            let s = (resp as? HTTPURLResponse)?.statusCode ?? -1
            throw APIError.http(status: s, body: String(data: data, encoding: .utf8) ?? "")
        }
        let env = try decoder.decode(ApiEnvelope<UploadData>.self, from: data)
        guard env.code == 0, let d = env.data else {
            throw APIError.code(env.code, env.msg)
        }
        return UploadResult(fileName: d.fileName, downloadURL: d.downloadURL,
                            fileType: d.type, size: d.size)
    }

    struct UploadData: Decodable {
        var fileName: String
        var downloadURL: String = ""
        var type: String = ""
        var size: String = ""

        enum CodingKeys: String, CodingKey {
            case fileName, type, size
            case downloadURL = "download_url"
        }
    }

    // MARK: - 建任务

    /// v2 执行接口：POST {base}/openapi/v2/run/ai-app/{appId}
    /// 该接口直接返回裸对象（{taskId,status,...}），没有 {code,msg,data} 包装，故拿原始 Data 自行解析。
    private func postV2Raw(_ path: String, body: [String: Any]) async throws -> Data {
        guard let u = URL(string: baseURL + path) else {
            throw APIError.invalidResponse("URL 非法: \(path)")
        }
        var req = URLRequest(url: u)
        req.httpMethod = "POST"
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [])

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw APIError.invalidResponse("非 HTTP 响应")
        }
        guard http.statusCode == 200 else {
            throw APIError.http(status: http.statusCode, body: String(data: data, encoding: .utf8) ?? "")
        }
        return data
    }

    /// 从提交响应里取 taskId，兼容三种形态：
    /// 1) {"code":0,"data":{"taskId":"123"}}
    /// 2) {"code":0,"data":"123"}
    /// 3) {"taskId":"123","status":"RUNNING"}   ← v2 实际返回
    /// 无 taskId 时按 errorCode / code 抛业务错误。
    private func extractTaskID(_ data: Data) throws -> String {
        let text = String(data: data, encoding: .utf8) ?? ""
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw APIError.invalidResponse(text)
        }

        func asID(_ any: Any?) -> String? {
            if let s = any as? String, !s.isEmpty { return s }
            if let n = any as? NSNumber { return n.stringValue }
            return nil
        }
        func asCode(_ any: Any?) -> Int? {
            if let n = any as? NSNumber { return n.intValue }
            if let s = any as? String { return Int(s) }
            return nil
        }

        // 成功：带 taskId
        if let t = asID(obj["taskId"]) { return t }
        if let d = obj["data"] as? [String: Any], let t = asID(d["taskId"]) { return t }
        if let t = asID(obj["data"]) { return t }

        // 失败：v2 用 errorCode，旧接口用 code
        if let ec = asCode(obj["errorCode"]), ec != 0 {
            throw APIError.code(ec, (obj["errorMessage"] as? String) ?? text)
        }
        if let c = asCode(obj["code"]), c != 0 {
            throw APIError.code(c, (obj["msg"] as? String) ?? (obj["errorMessage"] as? String) ?? text)
        }
        throw APIError.invalidResponse(text)
    }

    func runAIApp(appID: String, nodes: [NodeInfo], instanceType: String) async throws -> String {
        let body: [String: Any] = ["nodeInfoList": nodesAsDicts(nodes), "instanceType": instanceType]
        do {
            let data = try await postV2Raw("/openapi/v2/run/ai-app/\(appID)", body: body)
            return try extractTaskID(data)
        } catch APIError.http(let status, _) where status == 404 || status == 405 {
            // 老站点没有 v2 路由时回退到 v1
            let env: ApiEnvelope<FlexibleData> = try await postJSON(
                "ai_app_run",
                body: ["webappId": appID, "nodeInfoList": nodesAsDicts(nodes), "instanceType": instanceType])
            guard env.code == 0, let taskId = env.data?.taskId else {
                throw APIError.code(env.code, env.msg)
            }
            return taskId
        }
    }

    func runWorkflow(workflowID: String, nodes: [NodeInfo], instanceType: String) async throws -> String {
        let body: [String: Any] = ["nodeInfoList": nodesAsDicts(nodes), "instanceType": instanceType]
        do {
            let data = try await postV2Raw("/openapi/v2/run/workflow/\(workflowID)", body: body)
            return try extractTaskID(data)
        } catch APIError.http(let status, _) where status == 404 || status == 405 {
            let env: ApiEnvelope<FlexibleData> = try await postJSON(
                "workflow_run",
                body: ["workflowId": workflowID, "nodeInfoList": nodesAsDicts(nodes), "instanceType": instanceType])
            guard env.code == 0, let taskId = env.data?.taskId else {
                throw APIError.code(env.code, env.msg)
            }
            return taskId
        }
    }

    // MARK: - 状态 / 结果 / 取消

    func getStatus(taskID: String) async throws -> TaskStatus {
        let env: ApiEnvelope<String> = try await postJSON("status", body: ["taskId": taskID])
        switch env.code {
        case 804: return .running
        case 813: return .queued
        case 805: return .failed
        case 0:
            if let s = env.data, let st = TaskStatus(rawValue: s.uppercased()) { return st }
            return .running
        default: throw APIError.code(env.code, env.msg)
        }
    }

    /// 查询结果。运行/排队中返回对应状态且 outputs 为空，不抛异常。
    /// outputs 接口的 data 直接就是输出数组，故单独解析，不走泛型 envelope。
    /// v2 查询：POST /openapi/v2/query  { taskId }
    /// 返回 { taskId, status, errorCode, errorMessage, results:[{url, outputType}] }
    /// 由 v2 接口提交的任务，只能用这个接口查，v1 的 outputs 查不到。
    private func queryV2(taskID: String) async throws -> TaskResult {
        guard let u = URL(string: baseURL + "/openapi/v2/query") else {
            throw APIError.invalidResponse("URL 非法: /openapi/v2/query")
        }
        var req = URLRequest(url: u)
        req.httpMethod = "POST"
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["taskId": taskID], options: [])

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw APIError.invalidResponse("非 HTTP 响应")
        }
        guard http.statusCode == 200 else {
            throw APIError.http(status: http.statusCode, body: String(data: data, encoding: .utf8) ?? "")
        }
        let raw = String(data: data, encoding: .utf8) ?? ""
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw APIError.invalidResponse(raw)
        }

        let statusStr = ((obj["status"] as? String) ?? "").uppercased()
        let errMsg = (obj["errorMessage"] as? String) ?? ""
        var errCodeText = ""
        if let s = obj["errorCode"] as? String { errCodeText = s }
        else if let n = obj["errorCode"] as? NSNumber { errCodeText = n.intValue == 0 ? "" : n.stringValue }

        let rows = (obj["results"] as? [[String: Any]]) ?? []
        let outputs: [OutputItem] = rows.compactMap { d in
            let link = (d["url"] as? String) ?? (d["fileUrl"] as? String) ?? ""
            guard !link.isEmpty else { return nil }
            let type = (d["outputType"] as? String) ?? (d["fileType"] as? String) ?? ""
            return OutputItem(fileUrl: link, fileType: type)
        }

        switch statusStr {
        case "SUCCESS":
            return TaskResult(status: .success, outputs: outputs)
        case "FAILED", "ERROR":
            let reason = errMsg.isEmpty ? "任务执行失败" : errMsg
            return TaskResult(status: .failed, failedReason: reason)
        case "CANCELLED", "CANCELED":
            return TaskResult(status: .cancelled)
        case "QUEUED", "PENDING", "WAITING", "CREATED":
            return TaskResult(status: .queued)
        case "RUNNING", "PROCESSING":
            return TaskResult(status: .running)
        default:
            if !errCodeText.isEmpty {
                return TaskResult(status: .failed, failedReason: "\(errCodeText) \(errMsg)")
            }
            return TaskResult(status: .running)
        }
    }

    /// 查询任务结果：先走 v2，接口不可用时回退 v1。
    func getOutputs(taskID: String) async throws -> TaskResult {
        do {
            return try await queryV2(taskID: taskID)
        } catch APIError.http(let status, _) where status == 404 || status == 405 {
            return try await outputsV1(taskID: taskID)
        } catch APIError.invalidResponse {
            return try await outputsV1(taskID: taskID)
        }
    }

    /// v1 查询（兼容老任务）
    func outputsV1(taskID: String) async throws -> TaskResult {
        var payload: [String: Any] = ["taskId": taskID, "apiKey": apiKey]
        var req = URLRequest(url: url(for: "outputs"))
        req.httpMethod = "POST"
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload, options: [])

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            let s = (resp as? HTTPURLResponse)?.statusCode ?? -1
            throw APIError.http(status: s, body: String(data: data, encoding: .utf8) ?? "")
        }
        // 只取 code/msg，data 用 OutputsEnvelope 从 "data" 键取出
        let head = try decoder.decode(CodeMsg.self, from: data)
        switch head.code {
        case 804: return TaskResult(status: .running)
        case 813: return TaskResult(status: .queued)
        case 805:
            let reason = (try? decoder.decode(FailedReasonEnvelope.self, from: data))?.failedReason
            return TaskResult(status: .failed, failedReason: reason ?? head.msg)
        case 0:
            let outputs = (try? decoder.decode(OutputsEnvelope.self, from: data))?.outputs ?? []
            return TaskResult(status: .success, outputs: outputs)
        default: throw APIError.code(head.code, head.msg)
        }
    }

    private struct CodeMsg: Decodable {
        var code: Int
        var msg: String = ""
    }
    /// data 为输出数组
    private struct OutputsEnvelope: Decodable {
        var outputs: [OutputItem] = []
        enum CodingKeys: String, CodingKey { case data }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            outputs = (try? c.decode([OutputItem].self, forKey: .data)) ?? []
        }
    }
    /// 失败时 data.failedReason
    private struct FailedReasonEnvelope: Decodable {
        var failedReason: String?
        enum CodingKeys: String, CodingKey { case data }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let d = try? c.nestedContainer(keyedBy: ReasonKeys.self, forKey: .data)
            failedReason = (try? d?.decodeIfPresent(String.self, forKey: .failedReason)) ?? nil
        }
        enum ReasonKeys: String, CodingKey { case failedReason }
    }

    func cancel(taskID: String) async throws {
        let env: ApiEnvelope<FlexibleData> = try await postJSON("cancel", body: ["taskId": taskID])
        guard env.code == 0 else { throw APIError.code(env.code, env.msg) }
    }

    /// 校验 Key：查一个不存在的任务，看是否鉴权失败。
    /// status 的 data 是字符串（状态），故用独立的宽松解析，只取 code。
    func checkAPIKey() async -> (Bool, String) {
        do {
            var payload: [String: Any] = ["taskId": "0", "apiKey": apiKey]
            var req = URLRequest(url: url(for: "status"))
            req.httpMethod = "POST"
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: payload, options: [])
            let (data, _) = try await session.data(for: req)
            let head = try decoder.decode(CodeMsg.self, from: data)
            if head.code == 401 { return (false, "API Key 无效或不存在") }
            return (true, "API Key 有效")
        } catch {
            return (false, error.localizedDescription)
        }
    }

    // MARK: - 下载

    func download(url: URL, to dest: URL, progress: ((Double) -> Void)? = nil) async throws {
        let (tmp, resp) = try await session.download(from: url)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            let s = (resp as? HTTPURLResponse)?.statusCode ?? -1
            throw APIError.http(status: s, body: "")
        }
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
        progress?(1.0)
    }

    // MARK: - 工具

    private func nodesAsDicts(_ nodes: [NodeInfo]) -> [[String: Any]] {
        nodes.map { ["nodeId": $0.nodeId, "fieldName": $0.fieldName, "fieldValue": $0.fieldValue] }
    }

    private static func mimeType(for filename: String) -> String {
        let ext = (filename as NSString).pathExtension.lowercased()
        switch ext {
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "webp": return "image/webp"
        case "mp3": return "audio/mpeg"
        case "wav": return "audio/wav"
        case "flac": return "audio/flac"
        case "mp4": return "video/mp4"
        case "zip": return "application/zip"
        default: return "application/octet-stream"
        }
    }
}

private extension Data {
    mutating func append(_ string: String) {
        if let d = string.data(using: .utf8) { append(d) }
    }
}
