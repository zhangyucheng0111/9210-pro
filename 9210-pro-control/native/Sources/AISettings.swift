import SwiftUI

struct AIProviderSettings:View {
    @ObservedObject var providers:AIProviders
    @Environment(\.dismiss) private var dismiss
    @Environment(\.studioAccent) private var accent
    @State private var draft:AIProvider
    @State private var secret=""
    @State private var link=""
    @State private var importing=false
    @State private var deleting=false
    @State private var models=[String]()
    @State private var work:Task<Void,Never>?
    @State private var issue:String?
    @State private var result:String?
    @State private var revision=UUID()

    init(providers:AIProviders) {
        self.providers=providers
        _draft=State(initialValue:providers.current ?? AIProvider())
    }
    private var existing:AIProvider? { providers.list.items.first { $0.id==draft.id } }
    private func stop() {
        revision=UUID()
        work?.cancel()
        work=nil
    }
    private func edit(_ value:AIProvider,key:String="") {
        stop()
        draft=value
        secret=key
        issue=nil
        result=nil
        models=[]
    }
    private var protocolBinding:Binding<AIFormat> {
        Binding(get:{ draft.format },set:{ format in
            if draft.endpoint==draft.format.base || draft.endpoint.isEmpty { draft.endpoint=format.base }
            draft.format=format
            draft.model=""
            secret=""
            models=[]
        })
    }
    private func check(list:Bool) {
        do {
            let p=try draft.normalized(requireModel:!list)
            let client=AIClient(provider:p,key:try providers.key(for:p,entered:secret))
            let id=UUID()
            revision=id
            result=nil
            issue=nil
            work=Task {
                defer { if id==revision { work=nil } }
                do {
                    let start=Date()
                    if list {
                        let items=try await client.models()
                        guard id==revision else { return }
                        models=items
                        if draft.model.isEmpty { draft.model=items[0] }
                        result="已获取 \(items.count) 个模型，可从列表选择。"
                    } else {
                        _=try await client.ask(system:"Reply only with OK.",input:"Ping")
                        guard id==revision else { return }
                        result=String(format:"模型连接成功，用时 %.2f 秒。",Date().timeIntervalSince(start))
                    }
                } catch { if id==revision { issue=error.localizedDescription } }
            }
        } catch { issue=error.localizedDescription;result=nil }
    }
    private var sidebar:some View {
        VStack(alignment:.leading,spacing:12) {
            Text("服务商").font(.headline).padding(.horizontal,8)
            ScrollView {
                VStack(spacing:4) {
                    ForEach(providers.list.items) { p in
                        Button { edit(p) } label:{
                            HStack {
                                VStack(alignment:.leading,spacing:4) {
                                    Text(verbatim:p.name).fontWeight(.medium)
                                    Text(verbatim:p.model).font(.caption).foregroundStyle(.secondary)
                                }.lineLimit(1).truncationMode(.middle)
                                Spacer(minLength:2)
                                if p.id==providers.list.active { Image(systemName:"checkmark").foregroundStyle(accent.ink).accessibilityLabel("正在使用") }
                            }.padding(9).contentShape(Rectangle())
                                .background(p.id==draft.id ? accent.selection : Color.clear,in:RoundedRectangle(cornerRadius:8))
                        }.buttonStyle(.plain)
                    }
                    if existing==nil {
                        Label("新服务商",systemImage:"plus.circle").frame(maxWidth:.infinity,alignment:.leading)
                            .padding(9).background(accent.selection,in:RoundedRectangle(cornerRadius:8))
                    }
                }
            }
            Divider()
            Button { edit(AIProvider()) } label:{ Label("添加服务商",systemImage:"plus") }
            Button { link="";importing=true } label:{ Label("从链接导入…",systemImage:"link") }
        }.buttonStyle(.plain).padding(14).frame(width:190).background(accent.canvas)
    }
    private var form:some View {
        VStack(alignment:.leading,spacing:16) {
            Text("模型设置").font(.title3.weight(.semibold))
            Grid(alignment:.leading,horizontalSpacing:16,verticalSpacing:14) {
                GridRow {
                    Text("名称")
                    TextField("例如 我的 API",text:$draft.name)
                }
                GridRow {
                    Text("接口协议")
                    Picker("接口协议",selection:protocolBinding) {
                        ForEach(AIFormat.allCases,id:\.self) { Text($0.label).tag($0) }
                    }.labelsHidden()
                }
                GridRow {
                    Text("接口地址")
                    TextField(draft.format.base,text:Binding(get:{ draft.endpoint },set:{ value in
                        if value != draft.endpoint { secret="";models=[] }
                        draft.endpoint=value
                    }))
                }
                GridRow {
                    Text("API Key")
                    SecureField(draft.hasKey ? "已保存，留空沿用原密钥" : "仅本机服务可留空",text:$secret)
                }
                GridRow {
                    Text("模型 ID")
                    HStack(spacing:5) {
                        TextField("输入或获取模型",text:Binding(get:{ draft.model },set:{ value in
                            draft.model=value;result=nil;issue=nil
                        }))
                        if !models.isEmpty {
                            Menu {
                                ForEach(models,id:\.self) { name in Button(name) { draft.model=name;result=nil;issue=nil } }
                            } label:{ Image(systemName:"list.bullet") }.fixedSize().help("选择模型").accessibilityLabel("选择模型")
                        }
                        Button("获取模型") { check(list:true) }
                    }
                }
            }.textFieldStyle(.roundedBorder).disabled(work != nil)
            Text("密钥只保存在这台 Mac 的钥匙串。测试连接会发送一条简短请求，可能产生费用，不附带程序。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            HStack {
                if work != nil {
                    ProgressView().controlSize(.small)
                    Button("取消请求") { stop() }
                } else { Button("测试连接") { check(list:false) } }
                if let result { Text(result).foregroundStyle(accent.ink).font(.callout) }
            }
            if let problem=issue ?? providers.warning {
                Text(problem).foregroundStyle(.red).font(.callout).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
            }
            Spacer(minLength:2)
            HStack {
                if existing != nil {
                    Button("删除…",role:.destructive) { deleting=true }.disabled(work != nil)
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存并使用") {
                    do { try providers.save(draft,entered:secret);providers.warning=nil;dismiss() }
                    catch { issue=error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(work != nil)
            }
        }.padding(24).frame(width:478)
    }
    var body:some View {
        HStack(spacing:0) { sidebar;Divider();form }
            .frame(height:466)
            .onDisappear { stop();secret="";link="" }
            .onChange(of:draft.endpoint) { _,_ in issue=nil;result=nil }
            .onChange(of:draft.format) { _,_ in issue=nil;result=nil }
            .onChange(of:secret) { _,_ in issue=nil;result=nil }
            .confirmationDialog("删除服务商和这台 Mac 上对应的 API Key？",isPresented:$deleting,titleVisibility:.visible) {
                Button("删除",role:.destructive) {
                    guard let existing else { return }
                    do { try providers.delete(existing);edit(providers.current ?? AIProvider()) }
                    catch { issue=error.localizedDescription }
                }
            }
            .sheet(isPresented:$importing) { linkSheet }
    }
    @State private var linkIssue:String?
    private var linkSheet:some View {
        VStack(alignment:.leading,spacing:14) {
            Text("导入 CC Switch 供应商").font(.headline)
            SecureField("粘贴 ccswitch://v1/import?resource=provider…",text:$link).textFieldStyle(.roundedBorder)
            Text("只读取名称、协议、接口地址、密钥和模型，不运行链接中的脚本。导入后请核对地址再使用。")
                .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if let linkIssue { Text(linkIssue).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { importing=false }.keyboardShortcut(.cancelAction)
                Button("填入设置") {
                    do { let (p,key)=try AIProvider.fromLink(link);edit(p,key:key);importing=false }
                    catch { linkIssue=error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(link.isEmpty)
            }
        }.padding(22).frame(width:440).onDisappear { link="";linkIssue=nil }
    }
}
