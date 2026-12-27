import Foundation
import Security

enum AIFormat: String, Codable, CaseIterable {
    case chat="openai_chat", responses="openai_responses", anthropic, gemini="gemini_native", ollama
    var label:String {
        switch self {
        case .chat:return "OpenAI 兼容 · Chat"
        case .responses:return "OpenAI · Responses"
        case .anthropic:return "Anthropic · Messages"
        case .gemini:return "Gemini"
        case .ollama:return "Ollama 本机"
        }
    }
    var base:String {
        switch self {
        case .chat,.responses:return "https://api.openai.com/v1"
        case .anthropic:return "https://api.anthropic.com/v1"
        case .gemini:return "https://generativelanguage.googleapis.com/v1beta"
        case .ollama:return "http://127.0.0.1:11434/v1"
        }
    }
}

struct AIProvider: Codable, Equatable, Identifiable {
    var id=UUID()
    var name=""
    var format=AIFormat.chat
    var endpoint=AIFormat.chat.base
    var model=""
    var hasKey=false

    var host:String { URLComponents(string:endpoint)?.host ?? "" }
    var isLocal:Bool { ["localhost","127.0.0.1","[::1]","::1"].contains(host.lowercased()) }
    // Bind credentials to the precise destination, even if the metadata file changes.
    var account:String { get throws { try fingerprint([id.uuidString,format.rawValue,endpoint]) } }

    func normalized(requireModel:Bool=true) throws -> Self {
        var p=self
        p.name=name.trimmingCharacters(in:.whitespacesAndNewlines)
        p.model=model.trimmingCharacters(in:.whitespacesAndNewlines)
        p.endpoint=endpoint.trimmingCharacters(in:.whitespacesAndNewlines)
        guard var parts=URLComponents(string:p.endpoint),!p.host.isEmpty,
              parts.user==nil,parts.password==nil,parts.fragment==nil,parts.query==nil,
              !p.endpoint.contains("\\"), !p.endpoint.contains("%"),
              parts.scheme?.lowercased()=="https" || (parts.scheme?.lowercased()=="http" && p.isLocal),
              format != .ollama || p.isLocal else {
            throw ControlError.invalid("请填写 HTTPS 接口地址，不含账号、密钥或查询参数。仅本机可用 HTTP。")
        }
        var path=parts.path
        while path.hasSuffix("/") { path.removeLast() }
        for suffix in ["/chat/completions","/responses","/messages","/models"] where path.hasSuffix(suffix) {
            path.removeLast(suffix.count)
            break
        }
        guard !path.split(separator:"/").contains(where:{ $0==".." || $0=="." }),
              path.rangeOfCharacter(from:.whitespacesAndNewlines)==nil else { throw ControlError.invalid("接口路径无效") }
        parts.path=path.isEmpty ? (format == .gemini ? "/v1beta" : "/v1") : path
        guard let url=parts.url else { throw ControlError.invalid("接口地址无效") }
        p.endpoint=url.absoluteString
        if p.name.isEmpty { p.name=p.host }
        if p.format == .gemini,p.model.hasPrefix("models/") { p.model.removeFirst(7) }
        if requireModel {
            guard !p.model.isEmpty,p.model.count<=256,p.model.rangeOfCharacter(from:.whitespacesAndNewlines)==nil,
                  p.format != .gemini || p.model.range(of:"^[A-Za-z0-9_.-]+$",options:.regularExpression) != nil
            else { throw ControlError.invalid("请填写有效的模型 ID，或从列表选择。") }
        }
        return p
    }

    // A pasted link is just form input. Never launch its URL, run scripts or import settings files.
    static func fromLink(_ input:String) throws -> (Self,String) {
        guard input.utf8.count<=65536,
              let parts=URLComponents(string:input.trimmingCharacters(in:.whitespacesAndNewlines)),
              parts.scheme=="ccswitch",parts.host=="v1",parts.path=="/import",
              let items=parts.queryItems else { throw ControlError.invalid("请粘贴 ccswitch://v1/import 格式的供应商链接。") }
        var values=[String:String]()
        for item in items where ["resource","app","apiFormat","endpoint","name","model","apiKey"].contains(item.name) {
            guard let value=item.value,values.updateValue(value,forKey:item.name)==nil else {
                throw ControlError.invalid("链接中的字段无效或重复。")
            }
        }
        guard values["resource"]=="provider",let endpoint=values["endpoint"],!endpoint.contains(",") else {
            throw ControlError.invalid("仅支持包含单个 endpoint 的供应商链接。")
        }
        let defaultFormat=["codex":"openai_responses","claude":"anthropic","gemini":"gemini_native"][values["app"] ?? ""] ?? "openai_chat"
        guard let format=AIFormat(rawValue:values["apiFormat"] ?? defaultFormat) else { throw ControlError.invalid("暂不支持这个接口协议。") }
        let provider=Self(name:values["name"] ?? "",format:format,endpoint:endpoint,model:values["model"] ?? "")
        return (try provider.normalized(requireModel:false),values["apiKey"] ?? "")
    }
}

struct AIKeychain {
    var service="local.lab.pipetter9210.maccontrol.ai"
    private func query(_ provider:AIProvider) throws -> [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:service,
         kSecAttrAccount as String:try provider.account,kSecAttrSynchronizable as String:false]
    }
    func read(_ provider:AIProvider) throws -> String {
        guard provider.hasKey else { return "" }
        var attributes=try query(provider)
        attributes[kSecReturnData as String]=true
        var result:CFTypeRef?
        let status=SecItemCopyMatching(attributes as CFDictionary,&result)
        guard status==errSecSuccess,let data=result as? Data,let value=String(data:data,encoding:.utf8) else {
            throw ControlError.invalid("无法从本机钥匙串读取 API Key，请在模型设置中重新填写。")
        }
        return value
    }
    func add(_ key:String,for provider:AIProvider) throws {
        var attributes=try query(provider)
        attributes[kSecAttrLabel as String]="9210 Pro · "+provider.name
        attributes[kSecValueData as String]=Data(key.utf8)
        guard SecItemAdd(attributes as CFDictionary,nil)==errSecSuccess else {
            throw ControlError.invalid("钥匙串写入失败，未保存配置。")
        }
    }
    func remove(_ provider:AIProvider) throws {
        guard provider.hasKey else { return }
        let result=SecItemDelete(try query(provider) as CFDictionary)
        guard result==errSecSuccess || result==errSecItemNotFound else {
            throw ControlError.invalid("已更新配置，旧密钥未能移除，请在钥匙串中检查 9210 Pro。")
        }
    }
}

@MainActor final class AIProviders: ObservableObject {
    struct List:Codable {
        var items:[AIProvider]=[]
        var active:UUID?
    }
    @Published private(set) var list=List()
    @Published var warning:String?
    private let file:URL
    let keys:AIKeychain
    var current:AIProvider? { list.items.first(where:{ $0.id==list.active }) }
    init(directory:URL,keys:AIKeychain=AIKeychain()) {
        file=directory.appendingPathComponent("ai-providers.json")
        self.keys=keys
        if FileManager.default.fileExists(atPath:file.path) {
            do {
                let saved=try JSONDecoder().decode(List.self,from:Data(contentsOf:file))
                guard Set(saved.items.map(\.id)).count==saved.items.count,
                      try saved.items.allSatisfy({ try $0.normalized()==$0 }) else { throw ControlError.invalid("配置无效") }
                list=saved
            } catch { warning="模型配置文件读取失败。保存新配置前请备份 ai-providers.json。" }
        }
    }
    private func persist(_ value:List) throws {
        try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        try JSONEncoder().encode(value).write(to:file,options:.atomic)
        list=value
    }
    func select(_ id:UUID) throws {
        guard list.items.contains(where:{ $0.id==id }) else { return }
        var next=list
        next.active=id
        try persist(next)
    }
    func key(for p:AIProvider,entered:String) throws -> String {
        let key=entered.trimmingCharacters(in:.whitespacesAndNewlines)
        if !key.isEmpty {
            guard key.rangeOfCharacter(from:.whitespacesAndNewlines.union(.controlCharacters))==nil else {
                throw ControlError.invalid("API Key 不能包含空格或换行。")
            }
            return key
        }
        if let existing=list.items.first(where:{ $0.id==p.id }),existing.hasKey {
            guard existing.endpoint==p.endpoint,existing.format==p.format else {
                throw ControlError.invalid("接口地址或协议发生变化，请重新填写 API Key。")
            }
            return try keys.read(existing)
        }
        guard p.isLocal else { throw ControlError.invalid("请填写 API Key。") }
        return ""
    }
    func save(_ input:AIProvider,entered:String) throws {
        var p=try input.normalized()
        let old=list.items.first(where:{ $0.id==p.id })
        let key=try key(for:p,entered:entered)
        let replace = !entered.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
        p.hasKey = !key.isEmpty
        // Write a fresh item first so failed metadata writes leave the old account usable.
        if replace { p.id=UUID();try keys.add(key,for:p) }
        var next=list
        if let index=next.items.firstIndex(where:{ $0.id==input.id }) { next.items[index]=p }
        else { next.items.append(p) }
        next.active=p.id
        do { try persist(next) }
        catch { if replace { try? keys.remove(p) };throw error }
        if replace,let old { try keys.remove(old) }
    }
    func delete(_ provider:AIProvider) throws {
        var next=list
        next.items.removeAll { $0.id==provider.id }
        if next.active==provider.id { next.active=next.items.first?.id }
        try persist(next)
        try keys.remove(provider)
    }
}
