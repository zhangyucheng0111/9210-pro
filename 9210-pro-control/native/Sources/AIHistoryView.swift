import SwiftUI

struct AIHistoryView:View {
    @ObservedObject var chat:AIConversation
    let store:AIHistory
    let close:()->Void
    let open:(AIHistory.Thread,UUID?)->Void
    @Environment(\.studioAccent) private var accent
    @FocusState private var searching:Bool
    @State private var search=""
    @State private var threads=[AIHistory.Thread]()
    @State private var loading=true
    @State private var error:String?
    @State private var deleting:AIHistory.Thread?
    @State private var switching:AIHistory.Thread?
    private var term:String { search.trimmingCharacters(in:.whitespacesAndNewlines) }
    private var results:[AIHistory.Thread] { threads.filter { $0.matches(term) } }

    private func show(_ thread:AIHistory.Thread) {
        open(thread,term.isEmpty ? nil : thread.hit(term)?.id)
    }
    private func row(_ thread:AIHistory.Thread)->some View {
        HStack(spacing:12) {
            Button { choose(thread) } label:{
                VStack(alignment:.leading,spacing:6) {
                    HStack {
                        Text(verbatim:thread.title).fontWeight(.medium).lineLimit(1)
                        Spacer()
                        if thread.id==chat.threadID { Text("当前").font(.caption).foregroundStyle(accent.ink) }
                        Text(thread.updated,format:.dateTime.month().day().hour().minute()).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(verbatim:thread.preview(term)).foregroundStyle(.secondary).lineLimit(2)
                    HStack {
                        Text(verbatim:thread.programName.map { thread.scope.rawValue+" · "+$0 } ?? thread.scope.rawValue)
                        if thread.interrupted { Text("上次未完成") }
                        else if thread.pending { Text("曾生成待确认草稿") }
                    }.font(.caption).foregroundStyle(accent.ink).lineLimit(1)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button { deleting=thread } label:{ Image(systemName:"trash").foregroundStyle(.secondary) }
                .buttonStyle(.borderless).help("删除这条对话").accessibilityLabel("删除这条对话")
        }.padding(.vertical,13).padding(.horizontal,16)
    }
    var body:some View {
        VStack(spacing:0) {
            HStack {
                Button(action:close) { Label("返回",systemImage:"chevron.left") }
                    .buttonStyle(.borderless).keyboardShortcut(.cancelAction)
                Spacer()
                Text("历史对话").font(.headline)
                Spacer()
                Text("仅本机").font(.caption).foregroundStyle(.secondary)
            }.padding(16)
            HStack {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索提问、回复或程序名",text:$search).textFieldStyle(.plain).focused($searching)
                    .defaultFocus($searching,true)
                    .onSubmit { if let first=results.first { choose(first) } }
                if !search.isEmpty {
                    Button { search="";searching=true } label:{ Image(systemName:"xmark.circle.fill") }
                        .buttonStyle(.borderless).accessibilityLabel("清除搜索")
                }
            }.padding(9).background(Color(nsColor:.textBackgroundColor),in:RoundedRectangle(cornerRadius:8))
                .padding(.horizontal,16).padding(.bottom,12)
            if let error { Text(error).foregroundStyle(.red).font(.callout).padding(.bottom,8) }
            Divider()
            let matches=results
            ScrollView {
                LazyVStack(spacing:0) {
                    if loading { ProgressView().padding(.top,60) }
                    else if matches.isEmpty {
                        ContentUnavailableView(term.isEmpty ? "暂无历史对话" : "没有找到相关对话",
                            systemImage:term.isEmpty ? "clock" : "magnifyingglass",
                            description:Text(term.isEmpty ? "从本版本开始，发送的对话会自动保存在这台 Mac 上。" : "试试程序名或更短的关键词。"))
                            .padding(.top,60)
                    }
                    ForEach(matches) { thread in
                        row(thread)
                        Divider().padding(.leading,16)
                    }
                }
            }.background(Color(nsColor:.textBackgroundColor))
        }
        .task {
            do {
                let result=try await Task.detached(priority:.userInitiated) { [store] in try store.list() }.value
                threads=result.threads
                if result.skipped>0 { error="有 \(result.skipped) 条对话无法读取，原文件已保留。" }
            } catch { self.error="无法读取本机聊天记录。" }
            loading=false
            searching=true
        }
        .alert("删除这条对话？",isPresented:Binding(get:{ deleting != nil },set:{ if !$0 { deleting=nil } }),presenting:deleting) { thread in
            Button("取消",role:.cancel) {}
            Button("删除",role:.destructive) {
                do {
                    try store.remove(thread.id)
                    threads.removeAll { $0.id==thread.id }
                    if chat.threadID==thread.id { chat.reset() }
                } catch { self.error="删除失败，原记录已保留。" }
            }
        } message:{ _ in Text("本机聊天记录和这条对话中的待确认草稿将被移除。已保存的程序不受影响。") }
        .alert("切换对话？",isPresented:Binding(get:{ switching != nil },set:{ if !$0 { switching=nil } }),presenting:switching) { thread in
            Button("取消",role:.cancel) {}
            Button("切换",role:.destructive) { show(thread) }
        } message:{ _ in Text("当前对话仍可查询，未发送的文字和未确认的草稿不会保留。") }
    }
    private func choose(_ thread:AIHistory.Thread) {
        if thread.id != chat.threadID && (chat.hasDraft || !chat.input.isEmpty) { switching=thread }
        else { show(thread) }
    }
}
