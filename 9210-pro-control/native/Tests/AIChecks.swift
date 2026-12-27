import Foundation
import AVFoundation

// Keep all voice tests off the microphone and out of system privacy prompts.
@MainActor private final class TestDictationSource:DictationSource {
    var emit:(@MainActor (DictationEvent)->Void)?
    var finishes=0,cancels=0
    var denied=false
    func start(_ report:@escaping @MainActor (DictationEvent)->Void) async throws {
        if denied { throw ControlError.invalid("模拟权限未开启") }
        emit=report
        report(.listening)
    }
    func finish() { finishes+=1 }
    func cancel() { cancels+=1 }
}

private final class CompatibilityProbe:URLProtocol {
    static var attempts=0
    override class func canInit(with request:URLRequest)->Bool { true }
    override class func canonicalRequest(for request:URLRequest)->URLRequest { request }
    override func startLoading() {
        Self.attempts+=1
        guard let url=request.url,url.host=="compat.invalid",request.httpMethod=="POST" else {
            client?.urlProtocol(self,didFailWithError:URLError(.badURL))
            return
        }
        // URLSession may convert a request body into an opaque upload
        // stream. The body shape is verified separately before transport.
        let accept=request.value(forHTTPHeaderField:"Accept") ?? ""
        let first=Self.attempts==1 && accept.contains("text/event-stream")
        let plain=Self.attempts==2 && accept=="application/json"
        let status=first ? 422 : (plain ? 200 : 500)
        let reply=HTTPURLResponse(url:url,statusCode:status,httpVersion:nil,headerFields:["Content-Type":"application/json"])!
        client?.urlProtocol(self,didReceive:reply,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:Data(#"{"status":"completed","output_text":"{\"message\":\"兼容回复\"}"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main struct AIChecks {
    @MainActor static func main() async throws {
        guard CommandLine.arguments.contains("--workspace"),CommandLine.arguments.contains("--no-auto-connect") else { fatalError("Isolated only") }
        var count=0
        func check(_ value:@autoclosure () throws -> Bool,_ description:String) throws {
            guard try value() else { throw ControlError.invalid("FAIL "+description) }
            count+=1
        }
        func reject(_ description:String,_ test:() throws -> Void) throws {
            do { try test() } catch { count+=1;return }
            throw ControlError.invalid("Did not reject "+description)
        }
        let model=AppModel()
        let directory=model.dataDirectory
        let file=directory.appendingPathComponent("workspace.json")
        guard directory != AppModel.defaultDataDirectory,!FileManager.default.fileExists(atPath:file.path) else { fatalError("Requires fresh workspace") }
        var program=Program.blank(name:"private-title")
        program.motionSpeeds=model.workspace.defaultMotionSpeeds
        var first=Step.blank(7),second=Step.blank(7)
        first.raw["remark"]="private-text"
        second.raw["wait_time"]="3.5"
        program.steps=[first,second]
        model.workspace.programs=[program]
        model.select(program.id)
        model.selectStep(second.id)
        try model.flush()
        let before=try Data(contentsOf:file)
        let selected=try AIProgramDraft(model,scope:.selection)
        let context=pretty(selected.context(in:model.workspace))
        try check(!context.contains(first.id) && !context.contains("private-") && !context.contains("tables") && !context.contains("XPos"),"minimal selected context")
        try check(selected.context(in:model.workspace).array("rows").count==1 && selected.context(in:model.workspace).array("rows").first?.integer("row")==2,"original row numbers")
        let answer=try AIReply("""
        ```json
        {"message":"提议","edits":[{"op":"set","rows":[2],"values":{"wait_time":"7.5"}},{"op":"copy","rows":[2],"after":-1}]}
        ```
        """)
        let draft=try selected.applying(answer.edits,workspace:model.workspace)
        try check(draft.program.steps.count==3 && draft.program.steps[2].id != second.id && draft.program.steps[2].raw.number("wait_time")==7.5,"copy in planned order")
        try check(draft.changes.count==2 && draft.changes[0].detail.contains("3.5 → 7.5"),"local diff")
        let next=try draft.applying([["op":"set","rows":[3],"values":["wait_time":1]]],workspace:model.workspace)
        try check(next.program.steps.last?.raw.integer("wait_time")==1,"follow up on draft")
        try check(try next.preview(model)==3 && Data(contentsOf:file)==before,"preview does not write")
        for bad:JSONObject in [
            ["op":"delete","rows":[1]],["op":"move","rows":[2],"after":1],["op":"delete","rows":[true]],
            ["op":"run","rows":[2]],["op":"copy","rows":[2,2],"after":0],["op":"copy","rows":[2],"after":99],
            ["op":"set","rows":[2],"values":["event_type":1]],["op":"set","rows":[2],"values":["wait_time":-1]],
            ["op":"set","rows":[2],"values":["wait_time":true]],["op":"set","rows":[2],"values":["wait_time":"NaN"]],
            ["op":"set","rows":[2],"values":["dose":2]],["op":"insertWait","after":-1,"values":["wait_time":86401]],
            ["op":"copy","rows":[2],"after":0,"command":"bad"]] {
            try reject("invalid edit"){ _=try selected.applying([bad],workspace:model.workspace) }
        }
        try reject("malformed JSON"){ _=try AIReply("{\"edits\":[") }
        try reject("commands"){ _=try AIReply(#"{"message":"x","shell":true}"#) }
        try check(try AIReply("普通回复").edits.isEmpty,"no edits for plain text")
        let whole=try AIProgramDraft(model,scope:.program)
        let arranged=try whole.applying([["op":"move","rows":[2],"after":0],["op":"delete","rows":[1]],
                                         ["op":"insertWait","after":-1,"values":["wait_time":2]]],workspace:model.workspace)
        try check(arranged.program.steps.first?.id==second.id && arranged.changes.count==3,"moves and deletes use stable indices")
        try reject("empty"){ _=try whole.applying([["op":"delete","rows":[1,2]]],workspace:model.workspace) }
        model.isRunning=true
        try reject("busy"){ try next.commit(model,copy:false) }
        model.isRunning=false
        try check(try Data(contentsOf:file)==before,"rejections do not write")
        try next.commit(model,copy:false)
        try check(model.program?.steps.count==3 && model.program?.steps[1].id==second.id && model.canUndo,"update preserves IDs and can undo")
        let backups=try FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil).filter { $0.lastPathComponent.hasPrefix("workspace-backup-") }
        try check(try backups.count==1 && fingerprint(jsonObject(Data(contentsOf:backups[0])))==fingerprint(jsonObject(before)),"full workspace backup")
        try reject("stale original"){ try next.commit(model,copy:false) }
        try reject("stale copy"){ try next.commit(model,copy:true) }
        model.undoEdit()
        try check(try model.canRedo && fingerprint(model.program!.saved)==fingerprint(program.saved),"undo restores original")
        try next.commit(model,copy:true)
        try check(try model.workspace.programs.count==2 && fingerprint(model.workspace.programs[0].saved)==fingerprint(program.saved),"original stays intact")
        try check(model.selection != program.id && model.program?.name=="private-title · AI 副本","new copy")
        let fresh=AppModel()
        try check(try fingerprint(fresh.workspace.saved)==fingerprint(model.workspace.saved),"persisted copy")
        try check(!model.bluetooth.hasStartedBluetooth && model.console.isEmpty && !model.isRunning,"no hardware operations")
        let saved=try Data(contentsOf:file)
        let (provider,key)=try AIProvider.fromLink("ccswitch://v1/import?resource=provider&app=codex&endpoint=https%3A%2F%2Fexample.org%2Fv1&apiKey=dummy%2Btest&model=test&usageScript=ignored")
        try check(provider.format == .responses && key=="dummy+test" && provider.endpoint=="https://example.org/v1","provider link")
        try reject("non-provider"){ _=try AIProvider.fromLink("ccswitch://v1/import?resource=mcp&endpoint=https://example.org") }
        try reject("duplicate fields"){ _=try AIProvider.fromLink("ccswitch://v1/import?resource=provider&endpoint=https://example.org&endpoint=http://localhost") }
        for url in ["http://example.org","file:///tmp/test","https://user:pwd@example.org","https://example.org/?key=1","https://example.org/#fragment","http://127.0.0.1.example.org/"] {
            try reject("unsafe endpoint"){ _=try AIProvider(endpoint:url,model:"m").normalized() }
        }
        for format in AIFormat.allCases {
            let p=AIProvider(format:format,endpoint:format.base,model:"test")
            let client=AIClient(provider:p,key:key)
            let list=try client.request(),ask=try client.request(system:"S",input:"Q")
            let path:String,header:String,reply:JSONObject
            switch format {
            case .responses:
                path="/responses";header="Authorization"
                reply=["output":[["type":"message","content":[["type":"output_text","text":"A"]]]]]
            case .chat,.ollama:
                path="/chat/completions";header="Authorization"
                reply=["choices":[["message":["content":"A"]]]]
            case .anthropic:
                path="/messages";header="x-api-key"
                reply=["content":[["type":"text","text":"A"]]]
            case .gemini:
                path="/models/test:generateContent";header="x-goog-api-key"
                reply=["candidates":[["content":["parts":[["text":"A"]]]]]]
            }
            try check(ask.url?.absoluteString==format.base+path && list.url?.absoluteString==format.base+"/models","URL "+format.rawValue)
            try check(ask.value(forHTTPHeaderField:header)?.hasSuffix(key)==true && !String(decoding:ask.httpBody!,as:UTF8.self).contains(key),"header credential")
            try check(try AIClient.extract(reply,format:format)=="A","response "+format.rawValue)
            try reject("empty response"){ _=try AIClient.extract([:],format:format) }
            let structured=AIClient(provider:p,key:key,libraryMode:true)
            let wire=try jsonObject(structured.request(system:"JSON",input:"Q",stream:true).httpBody!) as! JSONObject
            let fallback=try jsonObject(structured.request(system:"JSON",input:"Q",jsonMode:false).httpBody!) as! JSONObject
            let ordinary=try jsonObject(ask.httpBody!) as! JSONObject
            try check(ordinary["text"]==nil && ordinary["response_format"]==nil && fallback["text"]==nil && fallback["response_format"]==nil,"no structured-only features on ordinary or compatibility path")
            if format == .responses {
                try check(wire.object("text").object("format").text("type")=="json_object" && wire["store"] as? Bool==false,"Responses JSON mode")
            } else if format == .ollama || format == .chat {
                try check(wire.object("response_format").text("type")=="json_object","Chat JSON mode")
            }
        }
        let config=URLSessionConfiguration.ephemeral
        config.protocolClasses=[CompatibilityProbe.self]
        let probe=AIProvider(format:.responses,endpoint:"https://compat.invalid/v1",model:"fixture")
        let legacy=AIClient(provider:probe,key:"",configuration:config,libraryMode:true)
        let compatible=try await legacy.ask(system:"JSON",input:"test",progress:{ _ in })
        try check(CompatibilityProbe.attempts==2 && compatible.contains("兼容回复"),"single HTTP 422 compatibility fallback")
        let vault=AIKeychain(service:"local.lab.pipetter9210.test."+UUID().uuidString)
        let store=AIProviders(directory:directory,keys:vault)
        let local=AIProvider(name:"local",format:.ollama,endpoint:AIFormat.ollama.base,model:"sample")
        try store.save(local,entered:"")
        try check(AIProviders(directory:directory,keys:vault).current==local,"local no-key persistence")
        if ProcessInfo.processInfo.environment["TEST_KEYCHAIN"]=="1" {
            try store.save(provider,entered:key)
            let stored=store.current!
            defer { try? vault.remove(stored) }
            try check(try vault.read(stored)==key,"keychain roundtrip")
            let data=try Data(contentsOf:directory.appendingPathComponent("ai-providers.json"))
            try check(!String(decoding:data,as:UTF8.self).contains(key),"key not in metadata")
            var changed=stored
            changed.endpoint="https://example.net/v1"
            try reject("endpoint change"){ _=try store.key(for:changed,entered:"") }
            try store.select(local.id)
            try check(store.current==local,"switch active provider")
            try store.delete(stored)
            try reject("credential deletion"){ _=try vault.read(stored) }
        }
        try check(try Data(contentsOf:file)==saved,"provider writes independent of workspace")
        // Library calls use a virtual model and assert disk state before user approval.
        let agent=AIConversation()
        try check(agent.scope == .library,"default global scope")
        let group=try model.workspace.createProgramFolder("tips-arrangement")
        model.workspace.moveProgram(program.id,toFolder:group)
        model.select(program.id)
        model.selectStep(second.id)
        try model.flush()
        let live=try Data(contentsOf:file),originals=try fingerprint(model.workspace.programs.map(\.saved))
        let base=try AILibraryAgent(model)
        let catalog=base.catalog(model)
        try check(!pretty(catalog).contains("private-text") && !pretty(catalog).contains("XPos"),"catalog does not disclose step details or coordinates")
        try check(try base.inspect("P1").array("rows").count==2,"on demand read")
        try reject("invalid source"){ _=try base.inspect("P0") }
        let create:JSONObject=["op":"create","name":"Demo","folder":"tips","table":8,
                               "edits":[["op":"insert","after":-1,"steps":[["action":"等待","wait_time":3]]]]]
        let copy:JSONObject=["op":"copy","source":"P2","name":"Copy","folder":"tips"]
        let update:JSONObject=["op":"update","source":"P2","folder":"New","newFolder":true,"name":"Other",
                               "edits":[["op":"set","rows":[1],"values":["wait_time":5]]]]
        let plan=try base.planning([create,copy,update],schema:model.schema)
        try check(plan.items.count==3 && plan.items[0].folder=="tips-arrangement" && plan.items[1].program.id != model.workspace.programs[1].id,"new, copy, cross-program edit")
        try check(plan.items[1].program.steps[0].id != model.workspace.programs[1].steps[0].id,"copied rows have new IDs")
        let revised=try plan.planning([["op":"update","source":"D1","edits":[["op":"set","rows":[1],"values":["wait_time":8]]]]],schema:model.schema)
        try check(revised.items.count==3 && revised.items[0].program.steps[0].raw.integer("wait_time")==8,"multi-turn drafts")
        try reject("unsafe operation"){ _=try base.planning([create,["op":"run","source":"P2"]],schema:model.schema) }
        try reject("unknown field"){ _=try base.planning([["op":"create","name":"x","table":8,"raw":["unexpected":0]]],schema:model.schema) }
        try reject("duplicate destination"){ _=try base.planning([create,create],schema:model.schema) }
        try reject("missing table"){ _=try base.planning([["op":"create","name":"x","table":999]],schema:model.schema) }
        try reject("unknown folder"){ _=try base.planning([["op":"copy","source":"P1","folder":"nowhere","name":"x"]],schema:model.schema) }
        let synthetic:[JSONObject]=(1...3).map { ["Number":$0,"Material":["HoleRow":8,"HoleColum":12]] }
        let decks=Workspace(tables:["WorkTable":[["id":8,"WorkTablets":synthetic]]],programs:[],source:"test")
        let independent=try AIProgramDraft(libraryProgram:Program.blank(),identity:UUID())
        let mapping:JSONObject=["op":"tipPairs","after":-1,"from":1,"to":3,"pairs":[["A1","A1"],["B2","B2"]]]
        let moved=try independent.applying([mapping],workspace:decks)
        try check(moved.program.steps.map(\.event)==[1,2,1,2] && moved.program.steps.map(\.plate)==[1,3,1,3],"individual tip positions")
        try check(moved.program.steps[0].holes.count==96 && moved.program.steps[3].raw.integer("holeId")==13,"well positions use editor indexing")
        for pair in [[["A1","Z1"]],[["A1","A1"],["A2","A1"]],[["A1","A1"],["A1","B1"]]] {
            var bad=mapping
            bad["pairs"]=pair
            try reject("invalid mapping"){ _=try independent.applying([bad],workspace:decks) }
        }
        var calls=0
        try await agent.runAgent(model,body:["request":"read"]) { _,body,_ in
            calls+=1
            if calls==1 {
                try check(!body.contains("private-text"),"first request has no program content")
                return #"{"message":"查阅","read":["P1"]}"#
            }
            try check(body.contains("private-text"),"second request includes requested data")
            return #"{"message":"放在哪里？","options":["根目录","新文件夹"]}"#
        }
        try check(calls==2 && !agent.hasBatch && agent.options.count==2,"agent waits for user")
        try await agent.runAgent(model,body:["request":"保留原程序"]) { _,body,_ in
            calls+=1
            if calls==3 { return #"{"message":"测试无效计划","plans":[{"op":"run"}]}"# }
            try check(body.contains("validationError"),"validation retry")
            return pretty(["message":"准备","plans":[create]])
        }
        try check(calls==4 && agent.hasBatch,"retry accepted")
        try check(try Data(contentsOf:file)==live && fingerprint(model.workspace.programs.map(\.saved))==originals,"plan remains read-only")
        model.isRunning=true
        try reject("running locks agent commit"){ try plan.commit(model) }
        model.isRunning=false
        try revised.commit(model)
        try check(model.selection==program.id && model.chosenStepIDs==[second.id],"preserves editor focus")
        try check(try model.workspace.programs.count==4 && fingerprint(model.workspace.programs[0].saved)==fingerprint(program.saved),"current stays unchanged")
        try check(model.workspace.programs[1].name=="Other" && model.workspace.programs[1].steps[0].raw.integer("wait_time")==5,"non-current target updated")
        try check(model.workspace.programFolderAssignments[model.workspace.programs[2].id]==group && model.workspace.programFolders.contains { $0.name=="New" },"folder assignments saved")
        try reject("stale library"){ try plan.commit(model) }
        try check(try fingerprint(AppModel().workspace.saved)==fingerprint(model.workspace.saved),"library round trip")
        try check(!model.bluetooth.hasStartedBluetooth && !model.isRunning,"no hardware side effects")
        for format in AIFormat.allCases {
            var stream=AIStream(format:format)
            let events:[JSONObject]
            switch format {
            case .chat,.ollama:events=[["choices":[["delta":["reasoning_content":"hidden"]]]],["choices":[["delta":["content":"好"],"finish_reason":"stop"]]]]
            case .responses:events=[["type":"response.output_text.delta","delta":"好"],["type":"response.completed"]]
            case .gemini:events=[["candidates":[["content":["parts":[["text":"hidden","thought":true],["text":"好"]]],"finishReason":"STOP"]]]]
            case .anthropic:events=[["type":"content_block_delta","delta":["type":"thinking_delta","thinking":"hidden"]],["type":"content_block_delta","delta":["type":"text_delta","text":"好"]],["type":"message_stop"]]
            }
            for value in events {
                let data=try JSONSerialization.data(withJSONObject:value)
                for b in Data("data: ".utf8)+data+Data("\r\n\r\n".utf8) { _=try stream.consume(b) }
            }
            try check(try stream.finish()=="好","stream decode "+format.rawValue)
            let request=try AIClient(provider:AIProvider(format:format,endpoint:format.base,model:"m"),key:"").request(system:"test",stream:true)
            try check(request.value(forHTTPHeaderField:"Accept")?.contains("text/event-stream")==true,"stream negotiation")
        }
        var interrupted=AIStream(format:.responses)
        _=try interrupted.event(#"data: {"type":"response.output_text.delta","delta":"partial"}"#)
        try reject("partial streaming answer"){ _=try interrupted.finish() }
        try check(AIStream.display(#"{"message":"正在查"#,chat:false)=="正在查","incremental user-facing text")
        try check(AIStream.display(#"{"message":"完成","plans":[{"op":"create"}]}"#,chat:false)=="完成","never render operation JSON")
        try check(AIStream.answer("<think>hidden</think>答复")=="答复","only public answer")
        let tagged="""
        先查看参考内容。 <tool_call_24b82c79>
        <function=read>
        ["P34","P35","P36"]
        </function>
        </tool_call_24b82c79>
        """
        let refs=["P34","P35","P36"]
        func verifyRead(_ answer:String) throws {
            guard case let .read(note,ids)=try AIAgentReply(answer) else { throw ControlError.invalid("Call shown as prose") }
            try check(ids==refs && note=="先查看参考内容。","read exact refs without tags")
        }
        try verifyRead(tagged)
        try verifyRead(tagged.replacingOccurrences(of:"<function=read>",with:"<function=read><parameter=refs>").replacingOccurrences(of:"</function>",with:"</parameter></function>"))
        try verifyRead(pretty(["message":tagged]))
        try verifyRead(#"{"message":"先查看参考内容。","read":{"refs":["P34","P35","P36"]},"options":null,"plans":[]}"#)
        try verifyRead(#"{"message":"先查看参考内容。","tool_calls":[{"name":"read","arguments":["P34"]},{"name":"read","arguments":["P35","P36"]}]}"#)
        try check(!AIAgentReply.summary("private-tool-output").contains("private"),"format diagnostics do not log model content")
        try verifyRead(tagged.replacingOccurrences(of:"24b82c79",with:"more-ids_8"))
        try verifyRead(#"先查看参考内容。<tool_call>{"name":"read","arguments":{"refs":["P34","P35","P36"]}}</tool_call>"#)
        try check(AIStream.display(tagged,chat:false)=="先查看参考内容。","hide tool markup while streaming")
        let native:JSONObject=["type":"function_call","name":"read","arguments":#"{"refs":["P34","P35","P36"]}"#]
        let result:JSONObject=["output_text":"先查看参考内容。","output":[native],"status":"completed"]
        try verifyRead(AIClient.extract(result,format:.responses,libraryMode:true))
        try reject("no tools outside library"){ _=try AIClient.extract(result,format:.responses) }
        func event(_ value:JSONObject) throws -> String {
            "data: "+String(decoding:try JSONSerialization.data(withJSONObject:value),as:UTF8.self)
        }
        var nativeStream=AIStream(format:.responses,libraryMode:true)
        _=try nativeStream.event(event(["type":"response.output_text.delta","delta":"先查看参考内容。"]))
        _=try nativeStream.event(event(["type":"response.output_item.done","item":native]))
        try reject("no dispatch before completed"){ _=try nativeStream.finish() }
        _=try nativeStream.event(event(["type":"response.completed","response":result]))
        try verifyRead(nativeStream.finish())
        for bad in [String(tagged.dropLast()),tagged+tagged,tagged+" appended",tagged.replacingOccurrences(of:"read",with:"run"),
                    tagged.replacingOccurrences(of:"P35",with:"P34"),tagged.replacingOccurrences(of:"P35",with:"file"),
                    tagged.replacingOccurrences(of:"P35",with:"P35\",\"P37\",\"P38"),"<function=read>",
                    #"{"message":"<tool_call>"}"#,#"{"message":"","read":["P1"],"plans":[{"op":"copy"}]}"#,
                    #"{"message":"x","read":["P1"],"unrecognized":true}"#,
                    #"{"message":"x","tool_calls":[{"name":"read","arguments":["P1"]},{"name":"plans","arguments":[]}]}"#] {
            try reject("malformed or mixed call"){ _=try AIAgentReply(bad) }
        }
        if case let .read(_,ids)=try AIAgentReply(#"{"message":"","read":["P1"],"plans":[]}"#) {
            try check(ids==["P1"],"empty list placeholders are not a second action")
        } else { throw ControlError.invalid("lost read with empty placeholder") }
        let archive=AIHistory(directory:directory)
        let firstSession=AIConversation(directory:directory)
        let query="重新查看 Demo"
        firstSession.messages=[.init(user:true,text:query)]
        let originalFile=try Data(contentsOf:file)
        let originalWorkspace=model.workspace
        var newProposal=create
        newProposal["name"]="Second demonstration"
        for index in 5...36 { model.workspace.programs.append(Program.blank(name:"样本 \(index)")) }
        var rounds=0
        try await firstSession.runAgent(model,body:["request":query]) { _,body,_ in
            rounds+=1
            if rounds==1 { return tagged }
            let next=try jsonObject(Data(body.utf8)) as! JSONObject
            try check(Set(next.object("details").keys)==Set(refs) && next["validationError"]==nil,"second request has all three results")
            return pretty(["message":"请核对新草稿","plans":[newProposal]])
        }
        try check(rounds==2 && firstSession.hasDraft && !firstSession.messages.contains { $0.text.contains("<") },"tagged call continues to preview")
        firstSession.checkpoint()
        let firstID=firstSession.threadID
        firstSession.reset()
        try check(!firstSession.hasDraft && firstSession.threadID != firstID,"new thread has fresh identity")
        var corrected=0
        try await firstSession.runAgent(model,body:["request":"问一下"]) { _,body,_ in
            corrected+=1
            if corrected==1 { return String(tagged.dropLast()) }
            try check(body.contains("validationError") && !body.contains("tool_call_"),"malformed calls trigger clean retry")
            return #"{"message":"重新选择？","options":["一","二"]}"#
        }
        try check(corrected==2 && firstSession.options.count==2,"retry waits for user")
        firstSession.messages.insert(.init(user:true,text:"另一个问题"),at:0)
        firstSession.checkpoint()
        let storedHistory=try archive.list()
        try check(storedHistory.threads.count==2 && storedHistory.threads.first?.id==firstSession.threadID,"history sorted by activity")
        let prior=storedHistory.threads.last!
        try check(prior.matches("demo") && prior.matches("样本 35") && prior.matches("新草稿") && !prior.matches("private-text"),"search questions, reads, replies only")
        let restored=AIConversation(directory:directory)
        restored.resume(prior)
        try check(restored.threadID==firstID && restored.restored?.pending==true && !restored.hasDraft && !restored.busy,"reopen without reviving draft or running")
        restored.messages.append(.init(user:true,text:"接着问"))
        restored.checkpoint()
        try check(try archive.list().threads.count==2 && archive.list().threads.first?.matches("接着问")==true,"continue in same thread")
        restored.resume(storedHistory.threads.first!)
        try check(restored.options==["一","二"] && restored.input.isEmpty,"restored question options")
        let restricted=AIHistory.Thread(id:UUID(),scope:.selection,messages:[],programID:program.id,selection:[first.id])
        try check(!restricted.fits(model),"old selection cannot target new selection")
        let folder=directory.appendingPathComponent("AIHistory")
        let content=try String(contentsOf:folder.appendingPathComponent(firstID.uuidString+".json"),encoding:.utf8)
        try check(!content.contains("tool_call") && !content.contains("private-text") && !content.contains("plans") && !content.contains("insertWait"),"no raw payloads in history")
        try Data("broken".utf8).write(to:folder.appendingPathComponent("broken.json"))
        try archive.remove(firstID)
        try check(try archive.list().threads.count==1 && archive.list().skipped==1,"delete only selected thread and isolate corrupt files")
        try check(try Data(contentsOf:file)==originalFile && !model.bluetooth.hasStartedBluetooth,"history and replay do not modify programs or connect hardware")
        let formatted="已生成 **D1：Demo-06**，待确认。\n\n**顺序：**请核对\n- 甲 **红 → 蓝**\n- 乙 **A → B**\n\n最后一段\n下一行"
        let document=AIReplyMarkdown(formatted)
        try check(document.blocks.count==5 && document.blocks.map(\.marker)==["","","•","•",""],"Markdown paragraphs and list markers")
        try check(document.blocks[0].text.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized)==true },"assistant emphasis")
        try check(!document.plain.contains("**") && document.plain.contains("顺序：请核对") && document.plain.hasSuffix("最后一段\n下一行"),"Chinese punctuation and line breaks")
        let numbered=AIReplyMarkdown("### 标题\n\n3. 选择\n   - 条目\n4. 完成\n\n> 备注")
        try check(numbered.blocks.map(\.marker)==["","3.","•","4.",""] && numbered.blocks[2].depth==2,"numbered and nested list")
        try check(numbered.blocks.first?.heading==3 && numbered.blocks.last?.quoted==true,"headings and quotations")
        let codeSample=AIReplyMarkdown("`**名称：**示例`\n\n```text\n**名称：**示例\n  a_b_c\n```")
        try check(codeSample.blocks.last?.code==true && codeSample.plain=="**名称：**示例 **名称：**示例\n  a_b_c","literal code, indentation and symbols")
        let tableSample=AIReplyMarkdown("|名称|数量|\n|---|---|\n|甲|**12**|\n|乙|7|")
        try check(tableSample.blocks.first?.table.map(\.count)==[2,2,2] && tableSample.plain=="名称 数量 甲 12 乙 7","Markdown table rows")
        let richLinks=AIReplyMarkdown("[本机](file:///tmp/a) ![插图](https://fixture.invalid/test.png)")
        try check(richLinks.blocks[0].text.runs.allSatisfy { $0.link==nil && $0.imageURL==nil },"no local links or external images")
        let pieces=formatted.indices.map { AIReplyMarkdown(String(formatted[...$0])) }
        try check(pieces.last?.plain==document.plain && pieces.allSatisfy { !$0.blocks.isEmpty },"partial replies converge to the same display")
        let historySample=AIHistory.Thread(id:UUID(),scope:.chat,messages:[.init(user:true,text:"**保留原文**"),.init(user:false,text:formatted)])
        try check(historySample.preview("顺序").contains("顺序：请核对") && !historySample.preview("").contains("**"),"readable history excerpts")
        try check(historySample.preview("保留")=="**保留原文**" && historySample.messages.last?.text==formatted,"user input and stored Markdown unchanged")
        let voice=AIDictation(),speechChat=AIConversation(directory:directory)
        speechChat.input="已输入"
        let appendSpeech:(String)->Void={ speechChat.input=AIDictation.appending($0,to:speechChat.input) }
        func capture() async throws -> TestDictationSource {
            let mic=TestDictationSource()
            voice.start(using:mic,commit:appendSpeech)
            for _ in 0..<50 where mic.emit==nil { await Task.yield() }
            guard mic.emit != nil else { throw ControlError.invalid("test capture failed to start") }
            return mic
        }
        let firstMic=try await capture()
        firstMic.emit?(.phrase("第一",range:0..<1,isFinal:false))
        firstMic.emit?(.phrase("第二版",range:0..<1,isFinal:false))
        try check(voice.transcript=="第二版" && speechChat.input=="已输入" && voice.phase == .listening,"partial voice revisions preserve typing")
        voice.finish()
        voice.finish()
        try check(firstMic.finishes==1 && voice.phase == .finishing && speechChat.input=="已输入","stop waits for final result once")
        firstMic.emit?(.phrase("  最终版。 ",range:0..<1,isFinal:true))
        firstMic.emit?(.finished)
        firstMic.emit?(.phrase("重复",range:0..<1,isFinal:true))
        try check(!voice.active && speechChat.input=="已输入 最终版。" && firstMic.cancels==1,"dictation commits once without a duplicated prefix")
        let discarded=try await capture()
        discarded.emit?(.phrase("放弃这段",range:0..<1,isFinal:false))
        voice.cancel()
        try check(!voice.active && voice.transcript.isEmpty && discarded.cancels==1 && speechChat.input=="已输入 最终版。","cancel restores draft")
        let nextMic=try await capture()
        discarded.emit?(.phrase("延迟回调",range:0..<1,isFinal:true))
        try check(voice.active && voice.transcript.isEmpty && speechChat.input=="已输入 最终版。","stale callback cannot write into another session")
        nextMic.emit?(.phrase("部分结果",range:0..<1,isFinal:false))
        nextMic.emit?(.interrupted)
        try check(nextMic.finishes==1 && voice.phase == .finishing,"losing window focus stops input")
        nextMic.emit?(.failed("中断"))
        try check(!voice.active && voice.issue != nil && speechChat.input=="已输入 最终版。 部分结果","interruption preserves words for review")
        let quiet=try await capture()
        quiet.emit?(.phrase("  ",range:0..<1,isFinal:true))
        quiet.emit?(.finished)
        try check(voice.issue != nil && !voice.active && speechChat.input=="已输入 最终版。 部分结果","empty audio never changes draft")
        let denied=TestDictationSource()
        denied.denied=true
        voice.start(using:denied,commit:appendSpeech)
        for _ in 0..<50 where voice.active { await Task.yield() }
        try check(voice.issue=="模拟权限未开启" && !voice.active && denied.cancels==1,"denied microphone returns control")
        try check(AIDictation.appending("词",to:"")=="词" && AIDictation.appending("词",to:"原文\n")=="原文\n词","empty and multiline drafts")
        speechChat.input="原文"
        let longMic=try await capture()
        longMic.emit?(.phrase("第一",range:0..<0.5,isFinal:false))
        longMic.emit?(.phrase("第一句。",range:0..<1,isFinal:true))
        longMic.emit?(.phrase("第二",range:5..<6,isFinal:false))
        try check(voice.phase == .listening && voice.transcript=="第一句。 第二" && speechChat.input=="原文","a sentence boundary never commits or restarts the session")
        longMic.emit?(.phrase("第二句。",range:5..<6.5,isFinal:true))
        longMic.emit?(.phrase("旧结果",range:5..<6,isFinal:false))
        longMic.emit?(.phrase("第二句。",range:5..<6.5,isFinal:true))
        longMic.emit?(.phrase("第三句",range:62..<63,isFinal:false))
        longMic.emit?(.phrase("第二句。",range:100..<101,isFinal:true))
        try check(voice.transcript=="第一句。 第二句。 第三句 第二句。","pauses retain earlier clauses, repeated speech is preserved, duplicate callbacks ignored")
        longMic.emit?(.phrase("第三句。",range:62..<64,isFinal:true))
        longMic.emit?(.phrase("",range:105..<106,isFinal:false))
        try check(voice.transcript=="第一句。 第二句。 第三句。 第二句。","late final changes only its audio range")
        voice.finish()
        longMic.emit?(.phrase("最后。",range:110..<111,isFinal:true))
        longMic.emit?(.finished)
        longMic.emit?(.finished)
        try check(!voice.active && speechChat.input=="原文 第一句。 第二句。 第三句。 第二句。 最后。","waits for the last words and commits the entire session once")
        let cancelMic=try await capture()
        cancelMic.emit?(.phrase("新内容",range:0..<1,isFinal:true))
        voice.cancel()
        try check(!speechChat.input.contains("新内容") && voice.transcript.isEmpty,"escape discards only the latest session")
        let nextSession=try await capture()
        nextSession.emit?(.phrase("继续",range:0..<1,isFinal:true))
        nextSession.emit?(.phrase("还有",range:2..<3,isFinal:false))
        nextSession.emit?(.failed("中断"))
        try check(speechChat.input=="原文 第一句。 第二句。 第三句。 第二句。 最后。 继续 还有","interrupt retains completed and unfinished phrases without duplicating previous dictation")
        // Exercise the capture format converter with silent input, never a microphone.
        let target=AVAudioFormat(commonFormat:.pcmFormatInt16,sampleRate:16000,channels:1,interleaved:false)!
        let converter=DictationAudioConverter(target:target)
        for rate in [48000.0,44100.0] {
            let format=AVAudioFormat(standardFormatWithSampleRate:rate,channels:2)!
            let frames=AVAudioFrameCount(rate/100)
            let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:frames)!
            buffer.frameLength=frames
            for channel in 0..<2 { buffer.floatChannelData![channel].update(repeating:0,count:Int(frames)) }
            var consumed=0
            for _ in 0..<100 { consumed+=Int(converter.convert(buffer)?.frameLength ?? 0) }
            try check((15900...16020).contains(consumed),"continuous PCM conversion from \(rate) Hz")
        }
        try check(try speechChat.messages.isEmpty && !speechChat.busy && !speechChat.hasDraft && Data(contentsOf:file)==originalFile && !model.bluetooth.hasStartedBluetooth,"dictation alone cannot send, save or run")
        // Real step-5 public replies from an isolated, fictitious 36-document library.
        let sampleIDs=["Sample-24-red","Sample-24-blue","Sample-24-green"]
        for (i,name) in sampleIDs.enumerated() {
            var sample=Program.blank(name:name)
            sample.motionSpeeds=model.workspace.defaultMotionSpeeds
            var row=Step.blank(7)
            row.raw["wait_time"]="\(i+3)"
            sample.steps=[row]
            model.workspace.programs[i+33]=sample
        }
        let samples=try AILibraryAgent(model)
        try check(samples.references(for:"新建一份，类似Sample-24，另存副本")==refs,"match a named reference family")
        try check(samples.references(for:"请参考 Sample-24-blue。")==["P35"],"explicit reference takes priority")
        try check(samples.references(for:"有哪些 Sample-24？").isEmpty && samples.references(for:"不要参考 Sample-24").isEmpty,"no inferred read on unrequested references")
        let liveRead=#"{"message":"我先查看 Sample-24 三个同系列程序的步骤，核对等待时间后再复制最短的一份。","read":["P34","P35","P36"]}"#
        var completeOnly=AIStream(format:.responses,libraryMode:true)
        _=try completeOnly.event(event(["type":"response.output_text.done","text":liveRead]))
        try reject("done text still needs completion"){ _=try completeOnly.finish() }
        _=try completeOnly.event(event(["type":"response.completed","response":["status":"completed"]]))
        try check(try completeOnly.finish()==liveRead,"terminal response without deltas")
        var partialJSON=AIStream(format:.responses,libraryMode:true)
        _=try partialJSON.event(event(["type":"response.output_text.delta","delta":"{"]))
        _=try partialJSON.event(event(["type":"response.completed","response":["status":"completed","output_text":liveRead]]))
        try check(try partialJSON.finish()==liveRead,"complete server text supersedes truncated delta")
        let liveDraft=#"{ "message": "三个 Sample-24 同系列程序的等待时间分别为：red 3 秒、blue 4 秒、green 5 秒，最短的是 Sample-24-red（P34）。现在复制它为「测试副本」，保留原件。", "plans": [{ "op": "copy", "source": "P34", "name": "测试副本", "folder": "samples", "edits": [] }] }"#
        let sampleFolder=try model.workspace.createProgramFolder("samples")
        for sample in model.workspace.programs.suffix(3) { model.workspace.moveProgram(sample.id,toFolder:sampleFolder) }
        for prefetch in [false,true] {
            let liveSession=AIConversation()
            var attempts=0
            try await liveSession.runAgent(model,body:["request":prefetch ? "类似Sample-24，保留原件" : "请比较同系列文档，保留原件"]) { prompt,text,_ in
                attempts+=1
                if !prefetch && attempts==1 { return liveRead }
                let payload=try jsonObject(Data(text.utf8)) as! JSONObject
                try check(Set(payload.object("details").keys)==Set(refs) && prompt.contains("本机已查阅"),"real replies receive required references")
                return liveDraft
            }
            try check(attempts==(prefetch ? 1 : 2) && liveSession.library?.items.first?.program.name=="测试副本" && liveSession.hasDraft,"step-5 produces a pending copy")
        }
        let retried=AIConversation()
        retried.messages=[.init(user:true,text:query),.init(user:false,text:"失败",activity:true),.init(user:true,text:query)]
        try check(retried.recentHistory(for:query).isEmpty && retried.messages.count==3,"do not duplicate failed turns in API input")
        var repairPrompts=Set<String>()
        do {
            try await retried.runAgent(model,body:["request":"测试异常回复"]) { prompt,body,_ in
                repairPrompts.insert(prompt)
                try check(!body.contains("not-public"),"never echo rejected content")
                return #"{"message":"not-public","unexpected":true}"#
            }
            throw ControlError.invalid("malformed reply was accepted")
        } catch {
            try check(repairPrompts.count==3 && error.localizedDescription.contains("停止重试"),"bounded distinct corrections")
        }
        try check(!retried.hasDraft && retried.messages.contains(where:{ $0.text.contains("未知字段") }) && !retried.messages.contains(where:{ $0.text.contains("not-public") }),"redacted actionable errors with no draft")
        try check(try Data(contentsOf:file)==originalFile && !model.bluetooth.hasStartedBluetooth,"both step-5 playback paths stay read-only")
        model.workspace=originalWorkspace
        let piQuery="检查测试文档"
        let imitation="查阅中 <tool_call_1234><function=read>...</function></tool_call_1234>"
        try check(PiRPC.visibleText(imitation,scope:.library)=="查阅中","Pi suppresses pseudo commands")
        try check(PiRPC.visibleText(imitation,scope:.chat)==imitation,"Pi chat can explain literal text")
        try check(AIConversation.protectOriginal("帮我创建一个新程序"),"explicit new program protects original")
        let bridge=try PiWorkspace(model,scope:.library,query:piQuery,library:nil,draft:nil)
        try reject("Pi cannot access shell"){ _=try bridge.call("bash",["command":"none"]) }
        try reject("Pi cannot run device"){ _=try bridge.call("run",[:]) }
        try reject("Pi cannot save"){ _=try bridge.call("save",[:]) }
        try reject("Pi must inspect source"){ _=try bridge.call("studio_preview",["plans":[copy]]) }
        let restrictedChat=try PiWorkspace(model,scope:.chat,query:piQuery,library:nil,draft:nil)
        try reject("Pi chat has no library"){ _=try restrictedChat.call("studio_catalog",[:]) }
        let localScope=try AIProgramDraft(model,scope:.selection)
        let localPi=try PiWorkspace(model,scope:.selection,query:piQuery,library:nil,draft:localScope)
        try reject("Pi selection cannot list library"){ _=try localPi.call("studio_catalog",[:]) }
        try check(try localPi.call("studio_steps",[:]).array("rows").count==1,"Pi selection uses projected steps")
        let localEdit:JSONObject=["op":"set","rows":[2],"values":["wait_time":6]]
        _=try localPi.call("studio_preview_steps",["edits":[localEdit]])
        try check(localPi.proposal?.changes.count==1 && localPi.changed,"Pi stages local modifications")
        let protected=try PiWorkspace(model,scope:.library,query:"保留原程序",library:nil,draft:nil)
        _=try protected.call("studio_read",["refs":["P2"]])
        try reject("Pi protects original"){ _=try protected.call("studio_preview",["plans":[update]]) }
        try check(try Data(contentsOf:file)==originalFile,"Pi tools cannot persist a proposal")
        if let fixture=ProcessInfo.processInfo.environment["STUDIO_PI_TEST_DIRECTORY"] {
            let directory=URL(fileURLWithPath:fixture,isDirectory:true)
            let rpc=PiRPC(scope:.library,testDirectory:directory)
            var progress=[String]()
            let streamed=try await rpc.ask(piQuery,history:[],progress:{ event in
                if case .partial(let value)=event { progress.append(value) }
            },tool:bridge.call)
            try check(streamed.contains("测试副本") && progress.contains("已生") && bridge.changed,"live Pi RPC preview with local mock")
            try check(bridge.library?.items.first?.program.name=="测试副本","Pi proposed a real local copy")
            let next=try PiWorkspace(model,scope:.library,query:"继续",library:bridge.library,draft:nil)
            _=try await rpc.ask("继续",history:[],progress:{ _ in },tool:next.call)
            try check(next.question=="你要继续吗？" && next.choices==["继续","停止"],"Pi persistent round trip with choices")
            do {
                _=try await rpc.ask("模拟错误标签",history:[],progress:{ _ in },tool:next.call)
                throw ControlError.invalid("unexpected success")
            } catch {
                try check(error.localizedDescription.contains("工具调用") && !next.changed,"Pi rejects simulated commands")
            }
            rpc.stop()
            let selected=PiRPC(scope:.selection,testDirectory:directory)
            let limited=try PiWorkspace(model,scope:.selection,query:piQuery,library:nil,draft:localScope)
            _=try await selected.ask(piQuery,history:[],progress:{ _ in },tool:limited.call)
            try check(limited.proposal?.changes.count==1 && limited.changed,"Pi selection round trip")
            selected.stop()
            let chat=PiRPC(scope:.chat,testDirectory:directory)
            let reply=try await chat.ask("Hi",history:[],progress:{ _ in },tool:restrictedChat.call)
            try check(reply=="聊天完成","Pi chat with no tools")
            chat.stop()
            let interrupt=PiRPC(scope:.library,testDirectory:directory)
            let job=Task { try await interrupt.ask("stop",history:[],progress:{ _ in },tool:bridge.call) }
            await Task.yield()
            job.cancel()
            let cancelled=await job.result
            if case .success=cancelled { throw ControlError.invalid("Pi did not cancel") }
            interrupt.stop()
            try check(try interrupt.closed && Data(contentsOf:file)==originalFile && !model.bluetooth.hasStartedBluetooth,"Pi abort remains read-only")
        }
        // A separate, synthetic program. No provider, device or real workspace.
        var sample=Program.blank(name:"编辑器测试")
        sample.motionSpeeds=model.workspace.defaultMotionSpeeds
        var dispensing=Step.blank(4),mix=Step.blank(5)
        dispensing.raw["dose"]="7"
        dispensing.raw["auxiliary_functions"]=[["id":1,"mDose":"0.1","extra":"keep"]]
        mix.raw["remark"]="inside"
        sample.steps=[dispensing,mix,Step.blank(7)]
        _=try sample.group(from:2,to:3,count:2)
        model.workspace.programs=[sample]
        model.select(sample.id)
        model.selectStep(dispensing.id)
        try model.flush()
        let untouched=try Data(contentsOf:file)
        let params=try AIProgramDraft(model,scope:.program)
        let projection=params.context(in:model.workspace)
        let opts=projection["editable"] as! [String:[String]]
        try check(opts["排液"]!.contains("blowout") && opts["混匀"]!.contains("pre_blow_wait_s"),"disabled auxiliaries discoverable")
        try check(projection.array("rows")[1].array("steps")[0].object("values").text("remark")=="inside","inspect unexpanded loop body")
        try check(projection.object("motion")["BlowSpeed"] != nil && !pretty(projection).contains("XPos") && !pretty(projection).contains("parameter1"),"motion without global calibration")
        let limited=try AIProgramDraft(model,scope:.selection)
        let only=limited.context(in:model.workspace)
        try check(only["motion"]==nil && only["tables"]==nil && !pretty(only).contains("inside"),"selected range does not leak loop or motion")
        func setFields(_ fields:JSONObject)->JSONObject { ["op":"set","rows":[1],"values":fields] }
        let add=setFields(["吹样量":"2","吹样前上抬":1,"吹样前等待":0.5])
        let child:JSONObject=["op":"set","rows":[2],"children":[1],"values":["blowout":1.5,"mix_times":4]]
        let motion:JSONObject=["op":"motion","values":["BlowSpeed":["gear":4,"speed":32,"acceleration":17]]]
        let edited=try params.applying([add,child,motion],workspace:model.workspace)
        let firstResult=edited.program.steps[0]
        let blow=firstResult.raw.array("auxiliary_functions")[1]
        try check(blow.integer("id")==4 && blow.text("assistEvent")=="Blow_Sample" && blow.number("mDose")==2 && firstResult.dose==7,"blowout separate from transfer volume")
        try check(firstResult.raw.array("auxiliary_functions")[0].text("extra")=="keep","unrelated phases and metadata preserved")
        try check(edited.changes.count==3 && edited.changes.contains { $0.detail.contains("子步骤 1 · 混匀 · 吹样量") } && edited.changes[0].title.contains("吹样"),"review child and motion")
        try check(edited.program.motionSpeeds["BlowSpeed"]==ProgramSpeed(gear:4,acceleration:17,speed:32),"custom motion override")
        let compiled=try Compiler(workspace:model.workspace,schema:model.schema).compile(edited.program)
        try check(compiled.count==5 && compiled[0].deferredBlowout?.waitMS==500 && (compiled[0].deferredBlowout?.blowSteps ?? 0) > 0,"blowout reaches real compiler")
        try check(try edited.preview(model)==5 && Data(contentsOf:file)==untouched,"edits preview without writes")
        let delay=try edited.applying([setFields(["pre_blow_wait_s":"0.25"])],workspace:model.workspace)
        let phase=delay.program.steps[0].raw.array("auxiliary_functions")[1]
        try check(phase.number("mDose")==2 && phase.number("pre_blow_lift_mm")==1 && phase.number("pre_blow_wait_s")==0.25,"wait-only patch keeps amount and lift")
        let cleared=try edited.applying([setFields(["blowout":false,"hover_s":false])],workspace:model.workspace)
        try check(cleared.program.steps[0].raw.array("auxiliary_functions").isEmpty && cleared.changes.contains { $0.detail.contains("悬停 (秒)  0.1 → 未启用") },"removals visible")
        let turned=try params.applying([setFields(["against_left":true]),setFields(["touch_right":true])],workspace:model.workspace)
        try check(turned.program.steps[0].raw.array("auxiliary_functions").map { $0.integer("id") }==[1,9],"replace wall setting")
        let shift=try params.applying([setFields(["plate":"T3","well":"B2","liquid_id":"水","z_customized_pos":"12.5","compensate":"-0.1","raise_height":"0.2"])],workspace:model.workspace)
        try check(shift.program.steps[0].plate==3 && shift.program.steps[0].raw.integer("holeId")==13 && shift.program.steps[0].raw.text("liquid_type")=="水","combined plate, well and liquid")
        let recalled=try edited.applying([["op":"motion","values":["BlowSpeed":["gear":3]]]],workspace:model.workspace)
        try check(try recalled.program.motionSpeeds["BlowSpeed"]==model.workspace.checkedSpeedSetting("BlowSpeed",gear:3),"motion gear reloads both values")
        try reject("no program-wide changes in selection"){ _=try limited.applying([motion],workspace:model.workspace) }
        for edit:JSONObject in [setFields(["pre_blow_wait_s":1]),setFields(["blowout":-1]),setFields(["blowout":true]),
            setFields(["blowout":1,"吹样":1]),setFields(["blowout":2,"pre_blow_wait_s":66]),setFields(["liquid_id":999]),
            setFields(["plate":8,"well":"B2"]),setFields(["auxiliary_functions":[]]),setFields(["against_left":true,"touch_right":true]),
            ["op":"motion","values":["BlowSpeed":["gear":0]]],["op":"motion","values":["BlowSpeed":["speed":256]]],
            ["op":"program","values":["table":888]],["op":"set","rows":[2],"children":[0],"values":["remark":"bad"]],
            ["op":"set","rows":[2],"children":[2],"values":["blowout":1]],["op":"set","rows":[1],"children":[1],"values":["remark":"bad"]]] {
            try reject("invalid field or scope"){ _=try params.applying([edit],workspace:model.workspace) }
        }
        for event in 1...9 {
            var row=Step.blank(event)
            let patch:JSONObject
            switch event {
            case 1:patch=["raise_height":0.1,"lift_after":true]
            case 2:patch=["lift_after":true]
            case 3:patch=["speed":5,"front_air":1,"rear_air":0.1]
            case 4:patch=["compensate":0.1,"blowout":2]
            case 5:patch=["mix_imb_speed":6,"mix_trap_speed":7,"dose_after_mix":1,"compensate":0.5]
            case 6:patch=["module_number":0,"oscillation_switch":0,"oscillation_time":1,"oscillation_frequency":200]
            case 7:patch=["wait_time":0.75]
            case 8:patch=["loop_count":4]
            default:patch=["start_z":1,"end_z":2,"segments":3,"z_speed":2,"z_acc":3,"p_speed":7,"p_acc":4,"pause_ms":300]
            }
            try AIParameters.update(&row,values:patch,range:20,plates:[],liquids:[])
            let projected=AIParameters.values(row)
            try check(patch.keys.allSatisfy { projected[$0] != nil } && Set(AIParameters.keys(event)).isSubset(of:AIParameters.labels.keys),"editor round trip \(event)")
        }
        for text in ["不要把选中步骤的吹样改成2","把选中步骤的吹样改为2秒","第1步吹样改为2，先不要动","把选中步骤的吹样量改为2吗","把选中步骤的吹样改为2微升，等待改为1秒"] {
            try check(AIParameters.quickEdit(text,scope:.program,selected:[1])==nil,"compound, ambiguous or negated input not intercepted")
        }
        let noModel=AIProviders(directory:directory.appendingPathComponent("empty"))
        let quickWait=AIParameters.quickEdit("把当前程序第1步的吹样前等待时间改为0.5秒",scope:.library,selected:[])
        try check(try quickWait.map { try edited.applying([$0],workspace:model.workspace).changes.count }==3,"explicit program and wait-only shortcut")
        let quickOff=AIParameters.quickEdit("关闭选中步骤的吹样",scope:.library,selected:[1])
        try check(try quickOff.map { try edited.applying([$0],workspace:model.workspace).program.steps[0].raw.array("auxiliary_functions").count }==1,"remove only blowout, no provider")
        let quickGear=AIParameters.quickEdit("把当前程序的吹样速度改成4档",scope:.library,selected:[1])
        try check(quickGear?.object("values").object("BlowSpeed").text("gear")=="4","explicit program speed shortcut")
        try check(AIParameters.quickEdit("把吹样速度改成4档",scope:.selection,selected:[1])==nil,"no widening selected scope")
        let another=AIProgramDraft.tableOptions(model.workspace).first { $0.integer("table") != sample.worktableID }
        if let another {
            let changeTable:JSONObject=["op":"program","values":["table":another.integer("table")]]
            let switched=try params.applying([changeTable],workspace:model.workspace)
            try check(switched.program.worktableID==another.integer("table") && switched.program.range==another.integer("range_uL") && switched.changes.first?.title.contains("台面")==true,"table and range change together")
            try reject("selection cannot switch table") { _=try limited.applying([changeTable],workspace:model.workspace) }
        }
        var presetStep=Step.blank(4)
        let presetPlate:JSONObject=["Number":2,"zMorePosBean":[["name":"示例","pos":"10"]]]
        try AIParameters.update(&presetStep,values:["z_customized_pos":"示例"],range:20,plates:[presetPlate],liquids:[])
        try check(presetStep.raw.text("z_customized_pos")=="10","named Z preset resolves locally")
        try AIParameters.update(&presetStep,values:["z_customized_pos":""],range:20,plates:[presetPlate],liquids:[])
        try check(presetStep.raw.text("z_customized_pos").isEmpty,"restore default Z")
        let mixed=try params.applying([["op":"set","rows":[2],"children":[1],"values":["混匀后吸液补偿":0.1,"吸液速度档":6]]],workspace:model.workspace)
        try check(mixed.program.steps[1].raw.array("loop_steps")[0].integer("mix_imb_speed")==6,"context-sensitive manual labels")
        try reject("avoid confusing compensation fields") { _=try params.applying([setFields(["混匀后吸液补偿":0.1])],workspace:model.workspace) }
        for mode:AIContext in [.library,.program,.selection] {
            let fast=AIConversation()
            fast.scope=mode
            fast.input="把选中步骤的吹样量改成 2 微升"
            fast.send(model,providers:noModel)
            try check(fast.hasDraft && !fast.busy && fast.issue==nil && fast.messages.contains { $0.text.contains("未调用模型") },"instant offline preview \(mode)")
        }
        let direct=AIConversation()
        var editRounds=0
        try await direct.runAgent(model,body:["request":"调整第一个程序的吹样"]) { prompt,input,_ in
            editRounds+=1
            try check(prompt.contains("pre_blow_wait_s") && prompt.contains("BlowSpeed"),"direct API vocabulary")
            if editRounds==1 { return #"{"message":"查看","read":["P1"]}"# }
            try check(input.contains("blowout"),"direct API sees disabled option")
            return #"{"message":"核对","plans":[{"op":"update","source":"P1","edits":[{"op":"set","rows":[1],"values":{"blowout":2}}]}]}"#
        }
        try check(direct.library?.items.first?.draft.changes.first?.detail.contains("吹样量")==true,"direct API preview")
        if let fixture=ProcessInfo.processInfo.environment["STUDIO_PI_TEST_DIRECTORY"] {
            let rpc=PiRPC(scope:.program,testDirectory:URL(fileURLWithPath:fixture,isDirectory:true))
            let request="验证吹样字段"
            let bridge=try PiWorkspace(model,scope:.program,query:request,library:nil,draft:params)
            _=try await rpc.ask(request,history:[],progress:{ _ in },tool:bridge.call)
            rpc.stop()
            try check(bridge.proposal?.changes.count==3 && bridge.proposal?.draft.program.motionSpeeds["BlowSpeed"]?.speed==32,"Pi extension end-to-end parameter preview")
        }
        try check(try Data(contentsOf:file)==untouched && !model.bluetooth.hasStartedBluetooth,"all parameter previews stay offline")
        let oldTables=model.workspace.tables
        model.workspace.tables["LiquidParameters"]=[]
        try reject("stale liquid settings") { try edited.commit(model,copy:false) }
        model.workspace.tables=oldTables
        try edited.commit(model,copy:false)
        let stored=AppModel()
        try check(stored.program?.motionSpeeds["BlowSpeed"]?.speed==32 && stored.program?.steps[0].id==dispensing.id,"approved program and speed persisted together")
        model.undoEdit()
        try check(try fingerprint(model.program!.saved)==fingerprint(sample.saved),"undo parameter transaction")
        print("PASS \(count) AI assistant checks")
    }
}
