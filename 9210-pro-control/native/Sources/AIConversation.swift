import Foundation

@MainActor final class AIConversation:ObservableObject {
    typealias Message=AIHistory.Message
    struct Proposal:Identifiable {
        let id=UUID()
        let draft:AIProgramDraft
        let changes:[AIProgramDraft.Change]
        let actions:Int
    }
    @Published var messages=[Message]()
    @Published var input=""
    @Published var scope=AIContext.library
    @Published var proposal:Proposal?
    @Published var library:AILibraryAgent?
    @Published var options=[String]()
    @Published var opened=[Program]()
    @Published var issue:String?
    @Published var status:String?
    @Published private(set) var busy=false
    @Published private(set) var phase=""
    @Published private(set) var partial=""
    @Published private(set) var started=Date()
    @Published private(set) var threadID=UUID()
    @Published private(set) var historyIssue:String?
    @Published private(set) var restored:AIHistory.Thread?
    @Published private(set) var piModel=""
    private var pi:PiRPC?
    let history:AIHistory?
    private var request:Task<Void,Never>?
    private var token=UUID()
    private var snapshot:AIProgramDraft?
    private var sessionIdentity:UUID?
    var hasBatch:Bool { library?.items.isEmpty == false }
    var hasDraft:Bool { hasBatch || proposal != nil }
    init(directory:URL?=nil) { history=directory.map(AIHistory.init) }

    // Save at turn boundaries, not on every streamed token. An interrupted
    // request stays searchable even if the window or app closes mid-reply.
    func checkpoint() {
        guard let history,!messages.isEmpty else { return }
        let thread=AIHistory.Thread(id:threadID,scope:scope,messages:messages,options:options,
                                    programID:snapshot?.original.id,programName:snapshot?.original.name,
                                    selection:scope == .selection ? snapshot?.selection : nil,
                                    interrupted:busy,pending:hasDraft)
        do { try history.save(thread);historyIssue=nil }
        catch { historyIssue="这次对话未能保存到本机，请检查可用空间和文件权限。" }
    }
    func resume(_ thread:AIHistory.Thread) {
        guard !busy else { return }
        reset()
        threadID=thread.id
        scope=thread.scope
        messages=thread.messages
        restored=thread
        if !thread.pending && !thread.interrupted { options=thread.options }
    }

    private static let chatPrompt="用简体中文回答用户的问题。此模式不提供程序数据或任何操作权限。history 是历史对话，request 是本次问题。"

    private func log(_ note:String) {
        messages.append(Message(user:false,text:note,activity:true))
    }
    func cancel() {
        let stopped=busy
        if stopped { log("已停止本次生成，未写入。") }
        token=UUID()
        disconnectPi()
        request?.cancel()
        request=nil
        busy=false
        partial=""
        phase=""
        if stopped { checkpoint() }
    }
    func reset() {
        cancel()
        proposal=nil
        library=nil
        snapshot=nil
        sessionIdentity=nil
        restored=nil
        threadID=UUID()
        messages=[]
        options=[]
        opened=[]
        input=""
        issue=nil
        status=nil
        historyIssue=nil
    }
    func discard() {
        disconnectPi()
        if scope != .library {
            log("已放弃草稿，原程序未改变。")
            proposal=nil
            checkpoint()
            reset()
            return
        }
        library=nil
        issue=nil
        options=[]
        messages.append(Message(user:false,text:"已放弃待确认的全部草稿，程序库未改变。"))
        checkpoint()
    }
    func contextChanged(_ model:AppModel)->Bool {
        if let sessionIdentity,sessionIdentity != model.workspaceIdentity { return true }
        guard let draft=snapshot else { return false }
        return draft.original.id != model.selection || draft.identity != model.workspaceIdentity ||
            (draft.scope == .selection && draft.selection != model.chosenStepIDs)
    }
    // A restored or failed turn can end in an unanswered user message.
    // Keep that message locally, but do not send the same request twice.
    func recentHistory(for query:String)->[[String:String]] {
        var prior=messages.filter { !$0.activity }
        while let last=prior.last,last.user,last.text==query { prior.removeLast() }
        return prior.suffix(12).map { ["role":$0.user ? "user" : "assistant","text":String($0.text.prefix(3000))] }
    }
    private func disconnectPi() {
        pi?.stop()
        pi=nil
        piModel=""
    }
    static func protectOriginal(_ intent:String)->Bool {
        ["不要动","不改原","不动原","别动原","不修改原","保留原","不要修改","不要替换","不要覆盖",
         "新建程序","新建一个程序","创建一个新程序","另存为","新建一份副本"].contains(where:intent.contains)
    }
    private func quickPreview(_ query:String,model:AppModel,draft:AIProgramDraft?) throws -> Bool {
        guard scope != .chat,!hasBatch,options.isEmpty,restored==nil,let program=draft?.program ?? model.program else { return false }
        let ids=draft?.selection ?? model.chosenStepIDs
        let selected=program.steps.indices.filter { ids.contains(program.steps[$0].id) }.map { $0+1 }
        guard let edit=AIParameters.quickEdit(query,scope:scope,selected:selected) else { return false }
        let changes:[AIProgramDraft.Change]
        if let draft {
            let next=try draft.applying([edit],workspace:model.workspace)
            let actions=try next.preview(model)
            changes=next.changes
            snapshot=next
            proposal=changes.isEmpty ? nil : Proposal(draft:next,changes:changes,actions:actions)
        } else {
            let session=try AILibraryAgent(model)
            guard let ref=session.catalog(model)["current"] as? String else { return false }
            let next=try session.planning([["op":"update","source":ref,"edits":[edit]]],schema:model.schema)
            changes=next.items[0].draft.changes
            library=changes.isEmpty ? nil : next
        }
        disconnectPi()
        sessionIdentity=model.workspaceIdentity
        input=""
        issue=nil
        status=nil
        opened=[]
        messages.append(Message(user:true,text:query))
        log("本机直接预览 · 「\(program.name)」 · 未调用模型")
        let note=changes.isEmpty ? "与原程序一致，无需保存。" : "草稿共 \(changes.count) 处改动，请核对后再保存。"
        messages.append(Message(user:false,text:note))
        checkpoint()
        return true
    }
    func send(_ model:AppModel,providers:AIProviders,usePi:Bool=false) {
        let query=input.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !busy,!query.isEmpty else { return }
        do {
            guard query.utf8.count<=32000 else { throw ControlError.invalid("输入过长，请缩短后再发送。") }
            if restored?.fits(model)==false { throw ControlError.invalid("请先选回原程序或原步骤，或在新对话里重新提问。") }
            if contextChanged(model) { throw ControlError.invalid("程序或选择已更换，请新建对话。") }
            if scope != .chat,model.manualControlsLocked || model.isResetting || !model.workspaceLoadedSafely {
                throw ControlError.invalid("工作站忙碌或工作区不可用。")
            }
            let draft:AIProgramDraft?
            if scope == .chat || scope == .library { draft=nil }
            else if var current=snapshot {
                try current.verify(model)
                if scope == .program { current.selection=model.chosenStepIDs }
                draft=current
            } else { draft=try AIProgramDraft(model,scope:scope) }
            if try quickPreview(query,model:model,draft:draft) { return }
            let previous=recentHistory(for:query)
            var body:JSONObject=["request":query,"history":previous]
            if restored != nil {
                body["resumed"]=true
                body["historyNotice"]="历史对话仅作参考，之前未保存的草稿不可用。请按照本次最新数据重新核对。"
            }
            if !usePi,let draft { body["context"]=draft.context(in:model.workspace) }
            let client:AIClient?
            if usePi {
                guard PiRPC.executable != nil else { throw ControlError.invalid("未找到 Pi，请检查安装或在左上角切回 API。") }
                client=nil
            } else {
                guard let provider=providers.current else { throw ControlError.invalid("请先选择服务商。") }
                client=AIClient(provider:provider,key:try providers.key(for:provider,entered:""),libraryMode:scope == .library)
            }
            let id=UUID()
            token=id
            sessionIdentity=model.workspaceIdentity
            snapshot=draft
            restored=nil
            started=Date()
            busy=true
            phase=usePi ? "正在连接本机 Pi" : (scope == .library ? "正在整理程序目录" : "正在请求模型")
            input=""
            issue=nil
            status=nil
            options=[]
            opened=[]
            messages.append(Message(user:true,text:query))
            checkpoint()
            request=Task {
                defer { if token==id { request=nil;busy=false;partial="";phase="";checkpoint() } }
                do {
                    guard token==id,!Task.isCancelled else { return }
                    guard let client else {
                        try await relayToPi(model,query:query,previous:previous,id:id,draft:draft)
                        return
                    }
                    if scope == .library {
                        try await runAgent(model,body:body,id:id) { prompt,payload,progress in
                            try await client.ask(system:prompt,input:payload,progress:progress)
                        }
                        return
                    }
                    let prompt=draft==nil ? Self.chatPrompt : AIProgramDraft.instructions
                    let text=try await client.ask(system:prompt,input:Self.payload(body),progress:progress(id))
                    guard token==id,!Task.isCancelled,client.provider==providers.current else { return }
                    guard let draft else { messages.append(Message(user:false,text:text));return }
                    try draft.verify(model)
                    guard !contextChanged(model) else { throw ControlError.invalid("已更换选择，未采用这次回复。") }
                    let reply=try AIReply(text)
                    if !reply.edits.isEmpty {
                        let revision=try draft.applying(reply.edits,workspace:model.workspace)
                        let actions=try revision.preview(model)
                        let changes=revision.changes
                        proposal=changes.isEmpty ? nil : Proposal(draft:revision,changes:changes,actions:actions)
                        snapshot=revision
                        if changes.isEmpty { status="与原程序一致，无需保存。" }
                        else { log("本机校验通过 · \(actions) 个动作，等待确认") }
                    }
                    messages.append(Message(user:false,text:reply.message))
                } catch {
                    guard token==id else { return }
                    if usePi { disconnectPi() }
                    issue=error.localizedDescription+(hasDraft ? " 仍保留上次通过检查的草稿。" : "")
                    if input.isEmpty { input=query }
                    log("本次请求未完成，没有保存更改。")
                }
            }
        } catch { issue=error.localizedDescription }
    }

    private func relayToPi(_ model:AppModel,query:String,previous:[[String:String]],id:UUID,draft:AIProgramDraft?) async throws {
        let workspace=try PiWorkspace(model,scope:scope,query:query,library:library,draft:draft)
        if pi?.closed != false { pi=PiRPC(scope:scope) }
        guard let pi else { throw ControlError.invalid("无法启动 Pi。") }
        workspace.log={ [weak self] note in
            guard let self,self.token==id else { return }
            self.log(note)
        }
        let text=try await pi.ask(query,history:previous,progress:{ [weak self] event in
            guard let self,self.token==id else { return }
            switch event {
            case .connected(let model):self.piModel=model;self.phase="正在等待 Pi 回复"
            case .phase(let value):self.phase=value
            case .partial(let value):self.partial=value;self.phase=value.isEmpty ? "Pi 正在处理" : "Pi 正在回复"
            case .note(let note):self.log(note)
            }
        },tool:{ [weak self] name,params in
            guard let self,self.token==id,!self.contextChanged(model) else { throw CancellationError() }
            self.phase="Pi 正在调用 9210"
            return try workspace.call(name,params)
        })
        guard token==id,!Task.isCancelled else { throw CancellationError() }
        guard !contextChanged(model) else { throw ControlError.invalid("编辑范围已更改，本轮未写入。") }
        try workspace.verify()
        if workspace.changed {
            if scope == .library { library=workspace.library }
            else { snapshot=workspace.draft;proposal=workspace.proposal }
        }
        options=workspace.choices
        let fallback=workspace.changed ? "已完成本机检查，请核对草稿。" : "Pi 没有给出文字回复，本轮未写入。"
        messages.append(Message(user:false,text:workspace.question ?? (text.isEmpty ? fallback : text)))
    }

    private static func payload(_ body:JSONObject) throws -> String {
        let data=try JSONSerialization.data(withJSONObject:body)
        guard data.count<=256*1024 else { throw ControlError.invalid("上下文过长，请缩小查阅范围。") }
        return String(decoding:data,as:UTF8.self)
    }
    private func progress(_ id:UUID)->AIClient.Progress {
        { [weak self] text in
            guard let self,self.token==id else { return }
            let output=AIStream.display(text,chat:self.scope == .chat)
            if self.partial != output { self.partial=output }
            if text.isEmpty || text.hasPrefix("<think") && output.isEmpty {
                self.phase="模型正在分析请求"
            } else if self.scope == .library,AIAgentReply.hasCall(text) {
                self.phase="正在接收助手操作"
            } else if self.scope != .chat,text.contains("\"plans\"") || text.contains("\"edits\"") {
                self.phase="正在生成修改草稿"
            } else { self.phase="正在生成回复" }
        }
    }
    typealias Request = (String,String,@escaping AIClient.Progress) async throws -> String
    func runAgent(_ model:AppModel,body:JSONObject,id:UUID?=nil,ask:Request) async throws {
        let session=try library ?? AILibraryAgent(model)
        if library != nil { try session.verify(model) }
        let requestID=id ?? token
        var query=body
        query["catalog"]=session.catalog(model)
        var details=[String:JSONObject]()
        if session.items.count==1,let ref=session.items.first?.id {
            details[ref]=try session.inspect(ref)
            log("正在继续编辑草稿「\(session.items[0].program.name)」")
        }
        var failures=0
        log("已读取目录 · \(session.library.programFolders.count) 个文件夹，\(session.library.programs.count) 个程序")
        let templates=session.references(for:body.text("request"))
        if !templates.isEmpty {
            var prefetched=details
            for ref in templates { prefetched[ref]=try session.inspect(ref) }
            var trial=query
            trial["details"]=prefetched
            if let data=try? JSONSerialization.data(withJSONObject:trial),data.count<=128*1024 {
                details=prefetched
                for ref in templates {
                    if let item=details[ref] { log("已匹配并查阅「\(item.text("name"))」 · \(item.integer("count")) 步") }
                }
            }
        }
        var correcting=false
        for turn in 1...6 {
            try Task.checkCancellation()
            guard requestID==token else { throw CancellationError() }
            phase=correcting ? "正在修正回复格式 · 第 \(turn) 次请求" : "正在请求模型 · 第 \(turn) 次"
            partial=""
            query["details"]=details
            var prompt=AIAgentReply.instructions
            if !details.isEmpty {
                let ids=details.keys.sorted().joined(separator:", ")
                prompt+="\n本机已查阅 \(ids)，具体内容已在 details 中。直接使用这些数据，不要再次请求同一编号。"
            }
            if correcting {
                prompt+="\n修复上一轮格式错误。只输出一个 JSON 对象。需要补充信息就用 message 提问；查阅用 read 字符串数组；提交修改用 plans 对象数组。所有说明放在 message 字符串中。"
                if failures==2 {
                    prompt+="\n上次修正仍未通过。请去掉所有空字段和包装。无法可靠生成草稿时，用 {\"message\":\"需要用户补充的问题\"} 直接询问缺少的信息。"
                }
            }
            let text=try await ask(prompt,Self.payload(query),progress(requestID))
            try Task.checkCancellation()
            guard requestID==token else { throw CancellationError() }
            try session.verify(model)
            partial=""
            do {
                switch try AIAgentReply(text) {
                case .read(let note,let refs):
                    let fresh=refs.filter { details[$0]==nil }
                    guard !fresh.isEmpty,details.count+fresh.count<=8 else {
                        throw ControlError.invalid("程序已查阅或超过本轮查阅上限，请使用已有信息回答或提问。")
                    }
                    let records=try fresh.map { try session.inspect($0) }
                    if !note.isEmpty { log(note) }
                    for (ref,record) in zip(fresh,records) {
                        details[ref]=record
                        log("已查阅「\(record.text("name"))」 · \(record.integer("count")) 步")
                    }
                    query["validationError"]=nil
                    query["previousAttempt"]=nil
                    correcting=false
                case .answer(let note,let choices):
                    messages.append(Message(user:false,text:note))
                    options=choices
                    return
                case .plan(let note,let plans):
                    // Resolve source programs locally and feed them back before editing.
                    let missing=Set(plans.map { $0.text("source") }.filter { !$0.isEmpty && details[$0]==nil })
                    if !missing.isEmpty {
                        guard missing.count+details.count<=8 else { throw ControlError.invalid("本轮查阅程序过多，请缩小范围。") }
                        for ref in missing.sorted() {
                            let record=try session.inspect(ref)
                            details[ref]=record
                            log("已核对「\(record.text("name"))」 · \(record.integer("count")) 步")
                        }
                        query["validationError"]="已提供来源的最新内容，请核对后重新提交 plans。"
                        continue
                    }
                    let intent=body.text("request")
                    let protect=Self.protectOriginal(intent)
                    if protect,plans.contains(where:{ $0.text("op")=="update" && $0.text("source").hasPrefix("P") }) {
                        throw ControlError.invalid("用户要求保留原件，请仅新建或复制，不得更新原程序。")
                    }
                    phase="正在本机检查草稿"
                    let result=try session.planning(plans,schema:model.schema)
                    library=result
                    log("校验通过 · \(result.items.count) 个程序，\(result.items.reduce(0) { $0+$1.actions }) 个执行动作")
                    messages.append(Message(user:false,text:note.isEmpty ? "请核对待保存的草稿。" : note))
                    return
                }
            } catch {
                failures+=1
                let explanation=error.localizedDescription
                correcting=error is AIAgentReply.FormatIssue
                if correcting {
                    let shape=AIAgentReply.summary(text)
                    log("回复未通过检查 · \(explanation)（\(shape)）")
                }
                guard failures<=2,turn<6 else {
                    if correcting { throw ControlError.invalid("\(explanation)。已停止重试，提问已保留。可在「历史」中查看失败类型。") }
                    throw error
                }
                if !correcting { log("校验未通过 · \(explanation) 正在请求修正。") }
                query["validationError"]=explanation+" 仅返回 message 和 read、options、plans 中最多一项组成的 JSON，不要输出函数或标签。已查阅的内容在 details 中。"
                query["previousAttempt"]=correcting || AIAgentReply.hasCall(text) ? nil : String(text.prefix(12000))
            }
        }
        throw ControlError.invalid("达到本轮请求上限，请缩小任务后重试。")
    }

    func commitLibrary(_ model:AppModel) {
        guard let library,!busy else { return }
        do {
            try library.commit(model)
            disconnectPi()
            self.library=nil
            opened=library.items.map(\.program)
            issue=nil
            options=[]
            messages.append(Message(user:false,text:"已保存 "+opened.map { "「\($0.name)」" }.joined(separator:"、")+"。已备份工作区，未启动运行。"))
            checkpoint()
        } catch { issue=error.localizedDescription }
    }
    func apply(_ model:AppModel,copy:Bool) {
        guard let proposal,!busy else { return }
        do {
            guard !contextChanged(model) else { throw ControlError.invalid("程序或选择已更换，未写入。") }
            try proposal.draft.commit(model,copy:copy)
            self.proposal=nil
            log(copy ? "已另存为新程序，原程序未改动。" : "已备份并更新程序。")
            checkpoint()
            reset()
            status=copy ? "已另存为「\(model.program?.name ?? "")」，原程序未改动。" : "已备份并更新程序，未启动运行。"
        } catch { issue=error.localizedDescription }
    }
}
