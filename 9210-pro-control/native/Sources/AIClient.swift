import Foundation

private final class AINoRedirect:NSObject, URLSessionTaskDelegate {
    func urlSession(_ session:URLSession, task:URLSessionTask, willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest, completionHandler:@escaping (URLRequest?)->Void) {
        completionHandler(nil)
    }
}

struct AIClient {
    let provider:AIProvider
    let key:String
    var configuration:URLSessionConfiguration = .ephemeral
    var libraryMode=false

    func request(system:String?=nil,input:String="",stream:Bool=false,jsonMode:Bool=true) throws -> URLRequest {
        let p=try provider.normalized(requireModel:system != nil)
        guard let url=URL(string:p.endpoint) else { throw ControlError.invalid("接口地址无效") }
        var path="models",body:JSONObject?
        if let system {
            switch p.format {
            case .chat,.ollama:
                path="chat/completions"
                body=["model":p.model,"messages":[["role":"system","content":system],["role":"user","content":input]],"stream":false]
                if libraryMode && jsonMode { body?["response_format"]=["type":"json_object"] }
            case .responses:
                path="responses"
                body=["model":p.model,"instructions":system,"input":input,"store":false,"stream":false]
                if libraryMode && jsonMode { body?["text"]=["format":["type":"json_object"]] }
            case .anthropic:
                path="messages"
                body=["model":p.model,"system":system,"max_tokens":4096,"messages":[["role":"user","content":input]]]
            case .gemini:
                path="models/"+p.model+(stream ? ":streamGenerateContent" : ":generateContent")
                body=["systemInstruction":["parts":[["text":system]]],"contents":[["role":"user","parts":[["text":input]]]]]
            }
        }
        var target=url.appendingPathComponent(path)
        if stream,p.format == .gemini { target.append(queryItems:[URLQueryItem(name:"alt",value:"sse")]) }
        else if stream { body?["stream"]=true }
        var request=URLRequest(url:target,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:90)
        request.setValue(stream ? "text/event-stream, application/json" : "application/json",forHTTPHeaderField:"Accept")
        if p.format == .anthropic { request.setValue("2023-06-01",forHTTPHeaderField:"anthropic-version") }
        if !key.isEmpty {
            switch p.format {
            case .anthropic:request.setValue(key,forHTTPHeaderField:"x-api-key")
            case .gemini:request.setValue(key,forHTTPHeaderField:"x-goog-api-key")
            default:request.setValue("Bearer "+key,forHTTPHeaderField:"Authorization")
            }
        }
        if let body {
            request.httpMethod="POST"
            request.setValue("application/json",forHTTPHeaderField:"Content-Type")
            request.httpBody=try JSONSerialization.data(withJSONObject:body)
        }
        return request
    }

    typealias Progress = @MainActor (String)->Void
    private enum FormatFailure:Error { case unsupported }
    private func fetch(_ request:URLRequest,progress:Progress?=nil,structured:Bool=false) async throws -> JSONObject {
        let config=configuration.copy() as! URLSessionConfiguration
        config.urlCache=nil
        config.httpCookieStorage=nil
        config.urlCredentialStorage=nil
        config.timeoutIntervalForResource=120
        let session=URLSession(configuration:config,delegate:AINoRedirect(),delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        do {
            try Task.checkCancellation()
            let (bytes,response)=try await session.bytes(for:request)
            let status=(response as? HTTPURLResponse)?.statusCode ?? 0
            if progress != nil || structured, [400,406,415,422].contains(status) || (status==404 && provider.format == .gemini) {
                throw FormatFailure.unsupported
            }
            switch status {
            case 200..<300:break
            case 300..<400:throw ControlError.invalid("接口要求重定向，已拦截。请填写最终 API 地址。")
            case 401,403:throw ControlError.invalid("鉴权失败（\(status)），请检查 API Key 和模型权限。")
            case 404:throw ControlError.invalid("找不到接口或模型（404），请核对协议、地址和模型 ID。")
            case 429:throw ControlError.invalid("请求过于频繁或额度不足（429）。")
            default:throw ControlError.invalid("服务商返回 HTTP \(status)，请检查协议、模型及请求长度。")
            }
            if let progress,response.mimeType?.lowercased()=="text/event-stream" {
                var stream=AIStream(format:provider.format,libraryMode:libraryMode)
                var last=Date.distantPast
                for try await byte in bytes {
                    if try stream.consume(byte),Date().timeIntervalSince(last)>0.045 {
                        try Task.checkCancellation()
                        await progress(stream.text)
                        last=Date()
                    }
                }
                try Task.checkCancellation()
                let text=try stream.finish()
                await progress(text)
                return ["streamedText":text]
            }
            var data=Data()
            for try await byte in bytes {
                guard data.count<4*1024*1024 else { throw ControlError.invalid("响应过大，已停止读取。") }
                data.append(byte)
            }
            try Task.checkCancellation()
            guard let object=try? jsonObject(data) as? JSONObject,object["error"]==nil || object["error"] is NSNull else {
                throw ControlError.invalid("没有收到有效的 API 数据，请核对接口地址及协议。")
            }
            return object
        } catch let error as FormatFailure { throw error }
        catch let error as ControlError { throw error }
        catch {
            if Task.isCancelled { throw CancellationError() }
            if (error as? URLError)?.code == .timedOut { throw ControlError.invalid("请求超时，请稍后重试。") }
            throw ControlError.invalid("无法连接模型服务，请检查网络和接口地址。")
        }
    }
    func models() async throws -> [String] {
        let object=try await fetch(request())
        let items: [String]
        if provider.format == .gemini {
            items=object.array("models").filter {
                ($0["supportedGenerationMethods"] as? [String])?.contains("generateContent") ?? true
            }.map { String($0.text("name").split(separator:"/").last ?? "") }
        } else { items=object.array("data").compactMap { $0["id"] as? String } }
        let result=Set(items.filter { !$0.isEmpty && $0.count<=256 }).sorted()
        guard !result.isEmpty else { throw ControlError.invalid("未获取到模型列表，可手动填写模型 ID。") }
        return result
    }
    func ask(system:String,input:String,progress:Progress?=nil) async throws -> String {
        let structured=libraryMode && [.responses,.chat,.ollama].contains(provider.format)
        let object:JSONObject
        do {
            object=try await fetch(request(system:system,input:input,stream:progress != nil),progress:progress,structured:structured)
        } catch FormatFailure.unsupported {
            try Task.checkCancellation()
            // Legacy gateways may reject either streaming or JSON mode.
            // A single plain fallback preserves the original request budget.
            object=try await fetch(request(system:system,input:input,jsonMode:false))
        }
        let raw=try object["streamedText"] as? String ?? Self.extract(object,format:provider.format,libraryMode:libraryMode)
        let answer=AIStream.answer(raw)
        guard !answer.isEmpty else { throw ControlError.invalid("模型没有返回可显示的答复。") }
        return answer
    }
    static func extract(_ json:JSONObject,format:AIFormat,libraryMode:Bool=false) throws -> String {
        let answer:String?
        switch format {
        case .chat,.ollama:
            let choice=json.array("choices").first
            answer=choice?.text("finish_reason")=="length" ? nil : choice?.object("message")["content"] as? String
        case .responses:
            let content=json.array("output").flatMap { $0.array("content") }.filter { $0.text("type")=="output_text" }
            guard ["","completed"].contains(json.text("status")) else { throw ControlError.invalid("模型回复未完成。") }
            let note=json["output_text"] as? String ?? content.map { $0.text("text") }.joined()
            let calls=json.array("output").filter { $0.text("type")=="function_call" }
            if calls.isEmpty { answer=note }
            else {
                guard libraryMode,calls.allSatisfy({ ["","completed"].contains($0.text("status")) }) else {
                    throw ControlError.invalid("未采用当前范围以外或未完成的工具调用。")
                }
                let arguments:[JSONObject]=calls.map { ["name":$0.text("name"),"arguments":$0["arguments"] ?? NSNull()] }
                answer=pretty(["message":AIStream.answer(note),"tool_calls":arguments])
            }
        case .anthropic:
            answer=json.text("stop_reason")=="max_tokens" ? nil : json.array("content").filter { $0.text("type")=="text" }.map { $0.text("text") }.joined()
        case .gemini:
            let candidate=json.array("candidates").first
            answer=candidate?.text("finishReason")=="MAX_TOKENS" ? nil : candidate?.object("content").array("parts").filter { $0["thought"] as? Bool != true }.map { $0.text("text") }.joined()
        }
        guard let value=answer?.trimmingCharacters(in:.whitespacesAndNewlines),!value.isEmpty,value.utf8.count<=256*1024
        else { throw ControlError.invalid("模型没有返回完整文本，请缩小范围后重试。") }
        return value
    }
}
