import Foundation

/// Decode public answer text only. Tool arguments and provider reasoning
/// channels are not display messages. Never apply a truncated event stream.
struct AIStream {
    let format:AIFormat
    private(set) var text=""
    private(set) var complete=false
    private var line=Data()
    private var count=0
    private let libraryMode:Bool
    private var completedCalls=[JSONObject]()
    private var awaitingCall=false
    private var finishedText=[Int:String]()
    init(format:AIFormat,libraryMode:Bool=false) { self.format=format;self.libraryMode=libraryMode }

    mutating func consume(_ byte:UInt8) throws -> Bool {
        count+=1
        guard count<=8*1024*1024 else { throw ControlError.invalid("模型响应过大。") }
        if byte != 10 { line.append(byte);return false }
        defer { line.removeAll(keepingCapacity:true) }
        return try event(String(decoding:line,as:UTF8.self))
    }
    mutating func finish() throws -> String {
        if !line.isEmpty { _=try event(String(decoding:line,as:UTF8.self)) }
        guard complete,!awaitingCall,!text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {
            throw ControlError.invalid("回复中断或没有完整内容，未采用本次修改。")
        }
        return text
    }
    mutating func event(_ line:String) throws -> Bool {
        guard line.hasPrefix("data:") else { return false }
        let value=line.dropFirst(5).trimmingCharacters(in:.whitespacesAndNewlines)
        if value=="[DONE]" { complete=true;return false }
        guard !value.isEmpty else { return false }
        let bad=ControlError.invalid("流式回复不完整或被服务商中断，未采用本次修改。")
        guard let object=try? jsonObject(Data(value.utf8)) as? JSONObject,
              object["error"]==nil || object["error"] is NSNull,object.text("type") != "error" else { throw bad }
        var chunk=""
        switch format {
        case .chat,.ollama:
            if let choice=object.array("choices").first {
                if let reason=choice["finish_reason"] as? String,!reason.isEmpty {
                    guard reason=="stop" else { throw bad }
                    complete=true
                }
                let delta=choice.object("delta")
                chunk=delta["content"] as? String ?? ""
                if chunk.isEmpty,delta["reasoning_content"] != nil || delta["reasoning"] != nil { return true }
            }
        case .responses:
            switch object.text("type") {
            case "response.output_text.delta":chunk=object.text("delta")
            case "response.output_text.done":
                // Some adapters only send the complete text in this event.
                // It still needs a terminal response event before dispatch.
                let index=object.integer("output_index")
                guard let value=object["text"] as? String,value.utf8.count<=256*1024 else { throw bad }
                finishedText[index]=value
            case "response.output_item.added","response.output_item.done":
                let item=object.object("item")
                if item.text("type")=="function_call" {
                    awaitingCall=true
                    if object.text("type")=="response.output_item.done" { completedCalls.append(item) }
                }
            case "response.function_call_arguments.delta","response.function_call_arguments.done":
                awaitingCall=true
            case "response.completed":
                var response=object.object("response")
                guard ["","completed"].contains(response.text("status")) else { throw bad }
                let final=response.array("output").flatMap { $0.array("content") }
                    .filter { $0.text("type")=="output_text" }.map { $0.text("text") }.joined()
                let full=response["output_text"] as? String ?? final
                if !full.isEmpty { text=full }
                else if !finishedText.isEmpty && text.isEmpty {
                    text=finishedText.keys.sorted().compactMap { finishedText[$0] }.joined()
                }
                guard text.utf8.count<=256*1024 else { throw bad }
                if awaitingCall || response.array("output").contains(where:{ $0.text("type")=="function_call" }) {
                    if !response.array("output").contains(where:{ $0.text("type")=="function_call" }) {
                        guard !completedCalls.isEmpty else { throw bad }
                        response["output"]=response.array("output")+completedCalls
                    }
                    if !text.isEmpty { response["output_text"]=text }
                    text=try AIClient.extract(response,format:format,libraryMode:libraryMode)
                    awaitingCall=false
                } else if text.isEmpty { chunk=try AIClient.extract(response,format:format) }
                complete=true
            case "response.failed","response.incomplete":throw bad
            default:if object.text("type").hasPrefix("response.reasoning") { return true }
            }
        case .anthropic:
            let delta=object.object("delta")
            guard delta.text("stop_reason") != "max_tokens" else { throw bad }
            if object.text("type")=="content_block_delta",delta.text("type")=="text_delta" { chunk=delta.text("text") }
            if delta.text("type")=="thinking_delta" { return true }
            if object.text("type")=="message_stop" { complete=true }
        case .gemini:
            if let candidate=object.array("candidates").first {
                if let reason=candidate["finishReason"] as? String {
                    guard reason=="STOP" else { throw bad }
                    complete=true
                }
                let parts=candidate.object("content").array("parts")
                chunk=parts.filter { $0["thought"] as? Bool != true }.map { $0.text("text") }.joined()
                if chunk.isEmpty,parts.contains(where:{ $0["thought"] as? Bool == true }) { return true }
            }
        }
        guard !chunk.isEmpty else { return false }
        text+=chunk
        guard text.utf8.count<=256*1024 else { throw ControlError.invalid("生成内容过长，请缩小范围。") }
        return true
    }

    // Show only the message at the start of a structured reply. The program
    // operations stay hidden until the complete JSON has passed validation.
    static func answer(_ raw:String)->String {
        var s=raw.trimmingCharacters(in:.whitespacesAndNewlines)
        while s.hasPrefix("<think") {
            guard let end=s.range(of:"</think>") else { return "" }
            s=String(s[end.upperBound...]).trimmingCharacters(in:.whitespacesAndNewlines)
        }
        return s
    }
    static func display(_ raw:String,chat:Bool)->String {
        let s=answer(raw)
        if chat { return s }
        var start=s[...]
        if start.hasPrefix("`") {
            guard let first=start.firstIndex(of:"\n") else { return "" }
            start=start[start.index(after:first)...]
        }
        guard let first=start.firstIndex(where:{ !$0.isWhitespace }) else { return "" }
        guard start[first]=="{" else {
            return String(start[first...].prefix { !"<[{".contains($0) }).trimmingCharacters(in:.whitespacesAndNewlines)
        }
        let prefix=start[first...].prefix(8192)
        guard let marker=prefix.range(of:#"^\{\s*"message"\s*:\s*""#,options:.regularExpression) else { return "" }
        var escaped=false,encoded="\""
        for char in prefix[marker.upperBound...] {
            if !escaped && char=="\"" { break }
            encoded.append(char)
            escaped = !escaped && char=="\\"
        }
        if escaped { encoded.removeLast() }
        let note=(try? jsonObject(Data((encoded+"\"").utf8)) as? String) ?? ""
        return String(note.prefix { $0 != "<" })
    }
}
