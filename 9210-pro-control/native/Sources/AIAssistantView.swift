import SwiftUI

struct AIAssistantView:View {
    @ObservedObject var model:AppModel
    @StateObject private var providers:AIProviders
    @StateObject private var chat:AIConversation
    @StateObject private var voice=AIDictation()
    @AppStorage(StudioAccent.preference) private var accent=StudioAccent.standard
    @AppStorage("ai.useLocalPi") private var usePi=PiRPC.executable != nil
    @State private var settings=false
    @State private var review=false
    @State private var typing=false
    @State private var browsing=false
    @State private var hit:UUID?

    init(model:AppModel) {
        self.model=model
        _chat=StateObject(wrappedValue:AIConversation(directory:model.dataDirectory))
        _providers=StateObject(wrappedValue:AIProviders(directory:model.dataDirectory))
    }
    private var wrongTarget:Bool { chat.restored?.fits(model)==false }
    private var locked:Bool {
        model.manualControlsLocked || model.isResetting || !model.workspaceLoadedSafely
    }
    private var canSend:Bool {
        !voice.active && !chat.busy && !wrongTarget && (usePi || providers.current != nil) && !chat.input.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty &&
        (chat.scope == .chat || !locked)
    }
    private func send() {
        guard canSend else { return }
        hit=nil
        chat.send(model,providers:providers,usePi:usePi)
        typing=true
    }
    private func newBackend() {
        voice.cancel()
        let input=chat.input
        chat.reset()
        chat.input=input
        review=false
        typing=true
    }
    private var backendTitle:String {
        if usePi { return chat.piModel.isEmpty ? "Pi · 本机默认模型" : "Pi · "+chat.piModel }
        return providers.current.map { "API · "+$0.name+" · "+$0.model } ?? "选择模型"
    }
    private var scope:Binding<AIContext> {
        Binding(get:{ chat.scope },set:{ value in
            guard value != chat.scope else { return }
            let text=chat.input
            chat.reset()
            chat.scope=value
            chat.input=text
        })
    }
    private var toolbar:some View {
        HStack(spacing:12) {
            Menu {
                Button { usePi=true } label:{
                    Label("Pi · 本机 Agent",systemImage:usePi ? "checkmark" : "terminal")
                }
                Divider()
                ForEach(providers.list.items) { provider in
                    Button {
                        do {
                            if providers.current != provider { try providers.select(provider.id) }
                            usePi=false
                        }
                        catch { chat.issue=error.localizedDescription }
                    } label:{
                        let name="API · "+provider.name+" · "+provider.model
                        if !usePi && provider.id==providers.list.active { Label(name,systemImage:"checkmark") }
                        else { Text(verbatim:name) }
                    }
                }
                Divider()
                Button("管理直连 API…") { settings=true }
            } label:{
                Label(backendTitle,systemImage:usePi ? "terminal" : "sparkles")
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(accent.ink)
            }.menuStyle(.borderlessButton).frame(maxWidth:285,alignment:.leading).disabled(chat.busy)
            Spacer()
            Button { typing=false;browsing=true } label:{ Label("历史",systemImage:"clock.arrow.circlepath") }
                .labelStyle(.titleAndIcon).fixedSize().disabled(chat.busy)
                .keyboardShortcut("f",modifiers:[.command,.shift]).help("搜索历史对话 ⇧⌘F")
            Button { chat.reset();typing=true } label:{ Image(systemName:"square.and.pencil") }
                .help("新建对话，清除本次草稿").accessibilityLabel("新建对话")
            Button { settings=true } label:{ Image(systemName:"gearshape") }
                .help("直连 API 设置 · Pi 使用自己的配置").accessibilityLabel("直连 API 设置").disabled(chat.busy)
        }.buttonStyle(.borderless).font(.system(size:14)).padding(.horizontal,16).frame(height:46)
    }
    private var context:some View {
        VStack(alignment:.leading,spacing:9) {
            Picker("发送范围",selection:scope) {
                ForEach(AIContext.allCases,id:\.self) { item in Text(item.rawValue).tag(item) }
            }.pickerStyle(.segmented).labelsHidden().disabled(chat.busy)
                .help("切换范围会开始新对话")
            if chat.scope == .chat {
                Label("只发送对话，不附带程序信息",systemImage:"bubble.left")
            } else if chat.scope == .library && usePi {
                Label("Pi 可按需查阅程序、提交草稿 · 确认后才保存",systemImage:"books.vertical")
                    .help("Pi 使用本机的独立登录和模型配置。查阅结果可含步骤、循环子步骤、备注、液体名称和程序通用速度。未开放终端、通用文件工具或设备控制。")
            } else if chat.scope == .library {
                Label("发送目录和台面摘要，按需查阅参考程序 · 写入前确认",systemImage:"books.vertical")
                    .help("目录包含文件夹、程序名称和步数。点名参考时，首轮可附带最多 4 个匹配程序的可编辑步骤和备注。可查阅循环子步骤、液体名称和程序通用速度，不发送标定表。")
            } else {
                HStack {
                    Label(model.program?.name ?? "未选择程序",systemImage:"doc.text")
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text("已选 \(model.chosenStepIDs.count) / 共 \(model.program?.steps.count ?? 0) 步").monospacedDigit()
                }
                .help(chat.scope == .selection ? "仅提供所选步骤及其循环子步骤、适用的板位规格、Z 预设名称和液体选项。" : "提供当前程序的步骤和循环子步骤、液体选项、台面摘要、Z 预设名称与程序通用速度。")
            }
        }.font(.callout).foregroundStyle(.secondary).padding(.horizontal,16).padding(.bottom,12)
    }
    private var intro:some View {
        VStack(alignment:.leading,spacing:12) {
            if usePi && PiRPC.executable==nil {
                Text("没有找到本机 Pi").font(.title2.weight(.semibold))
                Text("安装 Pi 并在终端完成模型配置，或从左上角切换到直连 API。").foregroundStyle(.secondary)
            } else if !usePi && providers.current==nil {
                Text("连接你的模型").font(.title2.weight(.semibold))
                Text("填写服务商的 API 地址、密钥和模型 ID，也可以从 CC Switch 链接导入。")
                    .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                Button("设置模型…") { settings=true }.buttonStyle(.borderedProminent)
            } else if chat.scope == .chat {
                Text("仅聊天").font(.title2.weight(.semibold))
                Text("这里可以直接提问。要编辑程序，请切换到「所选步骤」或「当前程序」。").foregroundStyle(.secondary)
            } else {
                Text(chat.scope == .library ? "想在程序库里做什么？" : "想改哪些步骤？").font(.title2.weight(.semibold))
                Text(usePi ? "消息由本机 Pi 处理，沿用 Pi 的模型和登录。你可以在这里查看进度，核对草稿后再保存。" : (chat.scope == .library ? "可以跨文件夹查找、比较、新建和修改程序。切换主窗口的程序不会中断对话。" : "先生成草稿，逐项核对后再保存。助手不能启动工作站。")).foregroundStyle(.secondary)
                ForEach(chat.scope == .library ? ["看看程序库里有哪些文件夹，各有多少个程序","参照当前程序新建一份副本，保留原程序"] : ["把选中的步骤复制到程序末尾","检查哪些步骤启用了吹样，列出吹样量、上抬和等待"],id:\.self) { prompt in
                    Button { chat.input=prompt;typing=true } label:{
                        HStack {
                            Text(prompt).multilineTextAlignment(.leading)
                            Spacer()
                            Image(systemName:"arrow.down.left")
                        }.padding(11).contentShape(Rectangle())
                            .background(accent.canvas,in:RoundedRectangle(cornerRadius:9))
                    }.buttonStyle(.plain).foregroundStyle(accent.ink)
                }
            }
        }.frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,22)
    }
    private func reply(_ source:String,highlighted:Bool=false)->some View {
        VStack(alignment:.leading,spacing:6) {
            Label("助手",systemImage:"sparkles").font(.caption.weight(.medium)).foregroundStyle(accent.ink)
            AIReplyText(source).equatable()
                .background(highlighted ? accent.selection : Color.clear)
        }.padding(.vertical,4)
    }
    private var transcript:some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment:.leading,spacing:8) {
                    if let status=chat.status {
                        Label(status,systemImage:"checkmark.circle").foregroundStyle(accent.ink)
                    }
                    if chat.messages.isEmpty { intro }
                    ForEach(chat.messages) { message in
                        if message.activity {
                            Label { AIReplyText(message.text).equatable() } icon:{ Image(systemName:"list.bullet.indent") }
                                .foregroundStyle(.secondary).font(.callout)
                                .background(message.id==hit ? accent.selection : Color.clear)
                        } else if message.user {
                            HStack(spacing:8) {
                                Button {
                                    if wrongTarget { chat.reset() }
                                    chat.input=message.text
                                    typing=true
                                } label:{ Image(systemName:"pencil") }
                                    .buttonStyle(.borderless).foregroundStyle(.secondary)
                                    .accessibilityLabel("再次编辑").help("把这条提问填回输入框")
                                    .disabled(chat.busy || !chat.input.isEmpty)
                                Text(verbatim:message.text).textSelection(.enabled)
                                    .padding(11).background(accent.selection,in:RoundedRectangle(cornerRadius:12))
                                    .overlay(RoundedRectangle(cornerRadius:12).stroke(message.id==hit ? accent.fill : Color.clear))
                            }.frame(maxWidth:.infinity,alignment:.trailing).padding(.vertical,4)
                        } else {
                            reply(message.text,highlighted:message.id==hit)
                        }
                    }
                    if chat.busy {
                        if !chat.partial.isEmpty { reply(chat.partial) }
                        HStack {
                            ProgressView().controlSize(.small)
                            Text(chat.phase)
                            Spacer()
                            Text(chat.started,style:.timer).monospacedDigit()
                        }.foregroundStyle(.secondary).font(.callout)
                    }
                    if !chat.options.isEmpty {
                        ForEach(chat.options.indices,id:\.self) { index in
                            let answer=chat.options[index]
                            Button {
                                if chat.input.isEmpty {
                                    chat.input=answer
                                    send()
                                } else { chat.input+=answer;typing=true }
                            } label:{
                                HStack {
                                    Text("\(index+1)").monospacedDigit().foregroundStyle(.secondary)
                                    Text(verbatim:answer).multilineTextAlignment(.leading).fixedSize(horizontal:false,vertical:true)
                                    Spacer()
                                    Image(systemName:"arrow.up.right").font(.caption)
                                }.padding(10).contentShape(Rectangle()).background(accent.canvas,in:RoundedRectangle(cornerRadius:9))
                            }.buttonStyle(.plain).foregroundStyle(accent.ink).disabled(wrongTarget || chat.scope != .chat && locked)
                        }
                        Text("点选即可回复，也可以在下方补充。").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(chat.opened) { p in
                        Button("在主窗口选中「\(p.name)」") { model.select(p.id) }.disabled(model.programNavigationLocked)
                    }
                    Color.clear.frame(height:1).id("end")
                }.padding(18)
            }.background(accent.textSurface)
            .onAppear {
                DispatchQueue.main.async {
                    if let hit { proxy.scrollTo(hit,anchor:.center) }
                    else { proxy.scrollTo("end",anchor:.bottom) }
                }
            }
            .onChange(of:chat.messages.count) { _,_ in proxy.scrollTo("end",anchor:.bottom) }
            .onChange(of:chat.partial) { _,value in if !value.isEmpty { proxy.scrollTo("end",anchor:.bottom) } }
            .onChange(of:chat.busy) { _,busy in
                if !busy { DispatchQueue.main.async { proxy.scrollTo("end",anchor:.bottom) } }
            }
        }
    }

    private func startDictation() {
        guard !voice.active,!chat.busy else { return }
        if let editor=NSApp.keyWindow?.firstResponder as? AIComposer.Editor,editor.hasMarkedText() {
            voice.issue="请先完成输入法选词，再开始听写。"
            return
        }
        voice.start(using:MandarinDictation()) { [weak chat] text in
            guard let chat else { return }
            chat.input=AIDictation.appending(text,to:chat.input)
        }
    }
    private var voiceBar:some View {
        HStack(spacing:10) {
            if voice.phase == .listening {
                Image(systemName:"waveform").foregroundStyle(.red).accessibilityHidden(true)
                Text("正在听写")
                Text(voice.started,style:.timer).monospacedDigit().foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small)
                Text(voice.phase == .preparing ? "正在准备听写…" : "正在整理文字…")
            }
            Spacer()
            Button("取消") { voice.cancel() }.keyboardShortcut(.cancelAction).buttonStyle(.borderless)
                .help("放弃本次听写，保留原有文字 · Esc")
            if voice.phase == .listening {
                Button { voice.finish() } label:{
                    Label("完成",systemImage:"stop.circle.fill").fontWeight(.medium)
                }.buttonStyle(.borderedProminent).keyboardShortcut("d",modifiers:[.command,.shift])
                    .help("停止听写，核对后再发送 · ⇧⌘D")
            }
        }.font(.callout).frame(minHeight:30)
    }
    private var footer:some View {
        VStack(alignment:.leading,spacing:9) {
            if let library=chat.library,chat.hasBatch {
                HStack {
                    VStack(alignment:.leading,spacing:3) {
                        let n=library.items.filter { $0.existing }.count
                        Text("待确认 · 新建 \(library.items.count-n) 个，更新 \(n) 个").fontWeight(.medium)
                        Text(library.items.map { $0.program.name }.joined(separator:"、"))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Button("放弃") { chat.discard() }
                    Button("核对并确认…") { review=true }.buttonStyle(.borderedProminent)
                }.disabled(chat.busy || voice.active)
            } else if let item=chat.proposal {
                HStack {
                    VStack(alignment:.leading,spacing:3) {
                        Text("待确认 · \(item.changes.count) 处改动").fontWeight(.medium)
                        Text("\(item.draft.original.steps.count) → \(item.draft.program.steps.count) 步 · 已通过编译检查")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("放弃") { chat.reset() }
                    Button("查看修改…") { review=true }.buttonStyle(.borderedProminent)
                }.disabled(chat.busy || voice.active)
            }
            if chat.scope != .chat && locked {
                Text("工作站忙碌或工作区不可写，暂时不能修改程序。").font(.callout).foregroundStyle(.secondary)
            }
            if let thread=chat.restored {
                if wrongTarget {
                    Text("仅查看 · 请选回「\(thread.programName ?? "原程序")」和原步骤，或点提问旁的铅笔在当前范围新开对话。")
                        .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal:false,vertical:true)
                } else {
                    Text(thread.pending || thread.interrupted
                        ? "上次未完成。可点铅笔重新编辑要求，未保存的草稿需要重新生成。"
                        : "已打开历史对话。继续发送时，当前模型会收到最近的对话内容。")
                        .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal:false,vertical:true)
                }
            }
            if let error=chat.issue ?? chat.historyIssue ?? (usePi ? nil : providers.warning) {
                Text(error).foregroundStyle(.red).font(.callout).lineLimit(5).help(error).textSelection(.enabled)
            }
            if let issue=voice.issue {
                HStack(alignment:.firstTextBaseline) {
                    Label(issue,systemImage:"mic.slash").font(.callout).fixedSize(horizontal:false,vertical:true)
                    Spacer()
                    Button { voice.issue=nil } label:{ Image(systemName:"xmark") }
                        .buttonStyle(.borderless).accessibilityLabel("关闭听写提示")
                }.foregroundStyle(.secondary)
            }
            VStack(alignment:.leading,spacing:9) {
                ZStack(alignment:.topLeading) {
                    if chat.input.isEmpty && voice.transcript.isEmpty {
                        Text(voice.active ? "听写的文字会显示在这里…" : (chat.hasDraft ? "继续调整草稿…" : "输入问题或修改要求…")).font(.system(size:14))
                            .foregroundStyle(accent.isDark ? accent.secondary : Color(nsColor:.tertiaryLabelColor))
                            .padding(.top,2).allowsHitTesting(false)
                    }
                    AIComposer(text:$chat.input,focused:$typing,dictation:voice.active ? voice.transcript : nil,
                               cancelDictation:voice.cancel,submit:send).frame(height:54)
                }
                if voice.active { voiceBar }
                else {
                    HStack(spacing:10) {
                        if usePi {
                            Text("本机 Pi · Enter 发送 · ⇧Enter 换行").font(.caption).foregroundStyle(.secondary)
                        } else if let provider=providers.current {
                            Text(provider.host+" · Enter 发送 · ⇧Enter 换行").font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle).help(provider.endpoint)
                        }
                        Spacer()
                        if chat.busy {
                            Button("停止生成") { chat.cancel() }
                        } else {
                            Button(action:startDictation) {
                                Image(systemName:"mic.fill").font(.system(size:16,weight:.medium))
                                    .frame(width:30,height:30).background(accent.canvas,in:Circle()).contentShape(Circle())
                            }.buttonStyle(.borderless).foregroundStyle(accent.ink)
                                .keyboardShortcut("d",modifiers:[.command,.shift])
                                .accessibilityLabel("开始语音输入").help("本机普通话听写 · ⇧⌘D")
                            Button(action:send) {
                                Image(systemName:"arrow.up.circle.fill").font(.system(size:25))
                            }.buttonStyle(.borderless).foregroundStyle(accent.ink).accessibilityLabel("发送")
                                .keyboardShortcut(.return,modifiers:.command)
                                .disabled(!canSend)
                        }
                    }.frame(minHeight:30)
                }
            }.padding(11).background(accent.textSurface,in:RoundedRectangle(cornerRadius:12))
                .overlay(RoundedRectangle(cornerRadius:12).stroke(typing ? accent.fill : Color(nsColor:.separatorColor)))
        }.padding(14)
    }
    var body:some View {
        Group {
            if browsing,let store=chat.history {
                AIHistoryView(chat:chat,store:store,close:{ browsing=false;typing=true }) { record,match in
                    if record.id != chat.threadID { chat.resume(record) }
                    hit=match
                    browsing=false
                    typing=true
                }
            } else {
                VStack(spacing:0) {
                    toolbar.disabled(voice.active)
                    context.disabled(voice.active)
                    Divider()
                    transcript.disabled(voice.active)
                    Divider()
                    footer
                }
            }
        }
        .frame(minWidth:448,minHeight:560)
        .background(accent.worktop)
        .sheet(isPresented:$settings) { AIProviderSettings(providers:providers) }
        .sheet(isPresented:$review) {
            if let batch=chat.library,chat.hasBatch {
                AILibraryReview(model:model,batch:batch) {
                    chat.commitLibrary(model)
                    review=false
                }
            } else if let item=chat.proposal {
                AIReviewSheet(model:model,proposal:item) { copy in
                    chat.apply(model,copy:copy)
                    review=false
                }
            }
        }
        .onChange(of:usePi) { _,_ in newBackend() }
        .onChange(of:providers.current) { _,_ in if !usePi { newBackend() } }
        .onChange(of:model.selection) { _,_ in resetIfChanged() }
        .onChange(of:model.chosenStepIDs) { _,_ in resetIfChanged() }
        .onChange(of:model.workspaceIdentity) { _,_ in resetIfChanged() }
        .onChange(of:voice.phase) { _,phase in if phase == .idle { typing=true } }
        .onChange(of:chat.threadID) { _,_ in voice.cancel() }
        .onAppear { typing=true }
        .onDisappear { voice.cancel();chat.cancel() }
        .studioTheme(accent).preferredColorScheme(accent.scheme)
    }
    private func resetIfChanged() {
        if chat.contextChanged(model) { review=false;chat.reset();chat.status="已切换编辑范围，开始新对话。" }
    }
}

private struct AIReviewSheet:View {
    @ObservedObject var model:AppModel
    let proposal:AIConversation.Proposal
    let save:(Bool)->Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.studioAccent) private var accent
    @State private var confirm=false
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            Text("核对修改").font(.title2.weight(.semibold))
            Text(proposal.draft.original.name).lineLimit(1).truncationMode(.middle)
            Text("\(proposal.draft.original.steps.count) → \(proposal.draft.program.steps.count) 步    ·    \(proposal.actions) 个执行动作    ·    \(proposal.changes.count) 处改动")
                .monospacedDigit().foregroundStyle(.secondary)
            Divider()
            ScrollView {
                LazyVStack(alignment:.leading,spacing:10) {
                    ForEach(proposal.changes) { change in
                        VStack(alignment:.leading,spacing:6) {
                            Text(change.title).fontWeight(.semibold).foregroundStyle(change.before != nil && change.after==nil ? Color.red : accent.ink)
                            Text(verbatim:change.detail).monospacedDigit().textSelection(.enabled)
                            if change.before != nil || change.after != nil {
                                DisclosureGroup("查看完整参数") {
                                    if let before=change.before { raw("修改前",before) }
                                    if let after=change.after { raw("修改后",after) }
                                }.font(.callout).foregroundStyle(.secondary)
                            }
                        }.padding(.vertical,3)
                        Divider()
                    }
                }.padding(.trailing,6)
            }
            Text("已通过本机编译检查。实机运行前仍需核对耗材、位置及移动路径。建议先另存副本。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            HStack {
                Button("返回修改") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Group {
                    Button("更新原程序…") { confirm=true }
                    Button("另存为新程序") { save(true) }.buttonStyle(.borderedProminent)
                }.disabled(model.manualControlsLocked || model.isResetting)
            }
        }.padding(22).frame(width:526,height:548)
        .confirmationDialog("备份工作区后更新「\(proposal.draft.original.name)」的参数和步骤？",isPresented:$confirm,titleVisibility:.visible) {
            Button("备份并更新") { save(false) }
        }
    }
    private func raw(_ title:String,_ step:Step)->some View {
        VStack(alignment:.leading) {
            Text(title).bold()
            Text(verbatim:pretty(step.raw)).font(.system(.caption,design:.monospaced)).textSelection(.enabled)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}
