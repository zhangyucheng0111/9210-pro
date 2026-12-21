import SwiftUI
import AppKit

struct ProgramLibraryView:View {
    @Environment(\.studioAccent) private var accent
    @ObservedObject var model:AppModel
    let resetWidths:()->Void
    @State private var search=""
    @FocusState private var searchFocused:Bool
    @State private var expandedFolders:Set<String>=[]
    @State private var sidebarSelection=ProgramLibraryTable.Selection()
    @State private var folderEdit:FolderEdit?
    @State private var moveRequest:Program?
    @State private var pendingDeletion:Deletion?

    private struct FolderEdit:Identifiable {
        var folder:ProgramFolder?=nil
        var movingProgram:String?=nil
        let id=UUID()
    }
    private enum Deletion {
        case programs([Program]),folder(ProgramFolder)
        var title:String {
            switch self {
            case .programs(let programs):
                if programs.count==1,let program=programs.first { return "删除「\(program.name)」？" }
                return "删除所选 \(programs.count) 个程序？"
            case .folder(let folder):return "移除文件夹「\(folder.name)」？"
            }
        }
        var message:String {
            switch self {
            case .programs(let programs):return programs.count==1 ? "此程序及其步骤将被移除。" : "这些程序及其步骤将被移除。"
            case .folder:return "里面的程序会移回根目录。"
            }
        }
        var action:String { if case .folder=self { return "移除文件夹" };return "删除程序" }
    }
    private var query:String { search.trimmingCharacters(in:.whitespacesAndNewlines) }
    private var activeProgramFolder:String? { model.selection.flatMap { model.workspace.programFolderAssignments[$0] } }
    private var rows:[ProgramLibraryTable.Row] {
        let workspace=model.workspace,q=query
        let validFolders=Set(workspace.programFolders.map(\.id))
        let groups=Dictionary(grouping:workspace.programs) { program in
            workspace.programFolderAssignments[program.id].flatMap { validFolders.contains($0) ? $0 : nil }
        }
        func matches(_ p:Program)->Bool { q.isEmpty || p.name.localizedCaseInsensitiveContains(q) }
        var result:[ProgramLibraryTable.Row]=[]
        for folder in workspace.programFolders {
            let matchesFolder=q.isEmpty || folder.name.localizedCaseInsensitiveContains(q)
            let children=(groups[folder.id] ?? []).filter { matchesFolder || matches($0) }
            guard matchesFolder || !children.isEmpty else { continue }
            let expanded = !q.isEmpty || expandedFolders.contains(folder.id)
            result.append(.init(id:folder.id,name:folder.name,kind:.folder(expanded:expanded)))
            if expanded { result+=children.map { .init(id:$0.id,name:$0.name,kind:.program(range:$0.range,indented:true)) } }
        }
        let root=(groups[nil] ?? []).filter(matches),hasFolders = !result.isEmpty
        result+=root.enumerated().map { index,program in
            .init(id:program.id,name:program.name,kind:.program(range:program.range,indented:false),showSeparator:hasFolders && index==0)
        }
        if q.isEmpty,hasFolders,root.isEmpty {
            result.append(.init(id:"root",name:"根目录",kind:.emptyRoot,showSeparator:true))
        }
        return result
    }
    var body:some View {
        let visible=rows
        VStack(alignment:.leading,spacing:0) {
            HStack {
                Text("程序库").font(StudioTypography.paneTitle)
                Spacer()
                Button { folderEdit=FolderEdit() } label:{ Image(systemName:"folder.badge.plus").frame(width:30,height:30) }
                    .buttonStyle(StudioChoiceStyle(selected:false)).help("新建文件夹").accessibilityLabel("新建文件夹")
                    .disabled(model.programLibraryLocked)
            }.padding(.leading,16).padding(.trailing,10).padding(.top,12).padding(.bottom,8)
            HStack(spacing:7) {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("查找程序",text:$search).textFieldStyle(.plain).focused($searchFocused)
                if !search.isEmpty {
                    Button { search="";searchFocused=true } label:{ Image(systemName:"xmark.circle.fill").frame(width:22,height:24).contentShape(Rectangle()) }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("清空搜索")
                }
            }.font(StudioTypography.metadata).padding(.leading,10).padding(.trailing,6).frame(height:34)
                .background(Style.surface,in:RoundedRectangle(cornerRadius:10))
                .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(searchFocused ? accent.fill : Style.line).allowsHitTesting(false))
                .padding(.horizontal,12).padding(.bottom,9)
            ProgramLibraryTable(model:model,rows:visible,searching:!query.isEmpty,sidebarSelection:$sidebarSelection,toggleFolder:{ id in
                if expandedFolders.contains(id) { expandedFolders.remove(id) } else { expandedFolders.insert(id) }
            },actions:rowActions,expandFolder:{ expandedFolders.insert($0) })
                .overlay { if visible.isEmpty { Text(query.isEmpty ? "还没有程序" : "没有匹配的程序或文件夹").font(StudioTypography.caption).foregroundStyle(.secondary).allowsHitTesting(false) } }
            if query.isEmpty,!visible.isEmpty {
                Text(model.isRunning ? "可切换程序，运行中的程序只读" : "拖动文件夹或程序 · ⌘ 多选 · ⇧ 连选").font(StudioTypography.caption).foregroundStyle(.secondary)
                    .lineLimit(1).padding(.horizontal,14).padding(.vertical,7)
            }
            Divider()
            HStack {
                Button { model.showNewProgram=true } label:{ Label("新建程序",systemImage:"plus").frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,8).frame(height:32) }
                    .buttonStyle(StudioChoiceStyle(selected:false))
                Spacer(minLength:8)
                Menu {
                    let selection=sidebarSelection
                    let selected=selectedPrograms(selection)
                    if let folder=selectedFolder(selection) {
                        Button("重命名文件夹…") { folderEdit=FolderEdit(folder:folder) }
                        Button("移除文件夹…",role:.destructive) { pendingDeletion = .folder(folder) }
                        Divider()
                    } else if !selected.isEmpty {
                        Button(copyTitle(selected.count)) { model.duplicatePrograms(Set(selected.map(\.id))) }
                        if let program=selected.first,selected.count==1 {
                            Button("移动到文件夹…") { moveRequest=program }
                        }
                        Button(deleteTitle(selected.count),role:.destructive) { pendingDeletion = .programs(selected) }
                        Divider()
                    }
                    Button("导入程序…") { model.importPrograms() }
                    Button(exportTitle(selection)) { export(selection) }
                        .disabled(exportedProgramIDs(selection).isEmpty)
                    Divider()
                    Button("恢复默认栏宽",action:resetWidths)
                } label:{ Image(systemName:"ellipsis.circle").frame(width:28,height:28) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("程序更多操作")
            }.padding(.horizontal,10).padding(.vertical,8).disabled(model.programLibraryLocked)
        }
        .background(accent.canvas).disabled(model.programNavigationLocked)
        .onChange(of:activeProgramFolder) { _, id in if let id=id { expandedFolders.insert(id) } }
        .onChange(of:model.workspaceIdentity) { _,_ in expandedFolders=[];search="";folderEdit=nil;moveRequest=nil;pendingDeletion=nil }
        .sheet(item:$folderEdit) { edit in
            FolderNameSheet(original:edit.folder?.name ?? "",title:edit.folder==nil ? "新建文件夹" : "重命名文件夹") { name in
                if let folder=edit.folder { return model.renameProgramFolder(folder.id,to:name) }
                guard let id=model.createProgramFolder(name) else { return false }
                if let program=edit.movingProgram { model.moveProgram(program,toFolder:id) }
                expandedFolders.insert(id);return true
            }
        }
        .sheet(item:$moveRequest) { program in
            ProgramMoveSheet(program:program,folders:model.workspace.programFolders,current:model.workspace.programFolderAssignments[program.id]) { target in
                guard model.moveProgram(program.id,toFolder:target) else { return false }
                if let target=target { expandedFolders.insert(target) };return true
            } onNew:{
                // Let the first sheet finish before presenting the name form.
                moveRequest=nil
                DispatchQueue.main.async { folderEdit=FolderEdit(movingProgram:program.id) }
            }
        }
        .alert(pendingDeletion?.title ?? "确认删除",isPresented:Binding(get:{ pendingDeletion != nil },set:{ if !$0 { pendingDeletion=nil } }),presenting:pendingDeletion) { request in
            Button("取消",role:.cancel) {}
            Button(request.action,role:.destructive) {
                switch request {
                case .programs(let programs): model.deletePrograms(Set(programs.map(\.id)),archive:false)
                case .folder(let folder):
                    model.removeProgramFolder(folder.id);expandedFolders.remove(folder.id)
                }
            }
        } message:{ request in Text(request.message) }
    }
    private func selectedFolder(_ selection:ProgramLibraryTable.Selection)->ProgramFolder? {
        model.workspace.programFolders.first { $0.id==selection.folderID }
    }
    private func selectedPrograms(_ selection:ProgramLibraryTable.Selection)->[Program] {
        model.workspace.programs.filter { selection.programIDs.contains($0.id) }
    }
    private func exportedProgramIDs(_ selection:ProgramLibraryTable.Selection)->Set<String> {
        if let folder=selectedFolder(selection) {
            return Set(model.workspace.programs.filter { model.workspace.programFolderAssignments[$0.id]==folder.id }.map(\.id))
        }
        return Set(selectedPrograms(selection).map(\.id))
    }
    private func exportTitle(_ selection:ProgramLibraryTable.Selection)->String {
        let count=exportedProgramIDs(selection).count
        if selectedFolder(selection) != nil { return "导出文件夹中的程序（\(count) 个）…" }
        return count>1 ? "导出所选 \(count) 个程序…" : "导出所选程序…"
    }
    private func export(_ selection:ProgramLibraryTable.Selection) {
        let programs=exportedProgramIDs(selection)
        let name=selectedFolder(selection)?.name ?? (programs.count==1 ? selectedPrograms(selection).first?.name : nil)
        model.exportPrograms(programs,name:name)
    }
    private func copyTitle(_ count:Int)->String { count==1 ? "复制程序" : "复制所选 \(count) 个程序" }
    private func deleteTitle(_ count:Int)->String { count==1 ? "删除程序…" : "删除所选 \(count) 个程序…" }
    private func rowActions(_ selection:ProgramLibraryTable.Selection)->[ProgramLibraryTable.Action] {
        if let folder=selectedFolder(selection) {
            var actions:[ProgramLibraryTable.Action]=[.init(title:"重命名…",run:{ folderEdit=FolderEdit(folder:folder) }),
                    .init(title:"移除文件夹…",run:{ pendingDeletion = .folder(folder) })]
            if !exportedProgramIDs(selection).isEmpty { actions.append(.init(title:exportTitle(selection),run:{ export(selection) })) }
            return actions
        }
        let programs=selectedPrograms(selection)
        guard let first=programs.first else { return [] }
        var actions:[ProgramLibraryTable.Action]=[
            .init(title:copyTitle(programs.count),run:{ model.duplicatePrograms(Set(programs.map(\.id))) }),
            .init(title:exportTitle(selection),run:{ export(selection) })
        ]
        if programs.count==1 {
            actions.append(.init(title:"移动到文件夹…",run:{ moveRequest=first }))
            actions.append(.init(title:"新建文件夹并移入…",run:{ folderEdit=FolderEdit(movingProgram:first.id) }))
        }
        actions.append(.init(title:deleteTitle(programs.count),run:{ pendingDeletion = .programs(programs) }))
        return actions
    }
}

private struct ProgramMoveSheet:View {
    @Environment(\.dismiss) private var dismiss
    @State private var destination:String?
    let program:Program,folders:[ProgramFolder],current:String?
    let submit:(String?)->Bool
    let onNew:()->Void
    init(program:Program,folders:[ProgramFolder],current:String?,submit:@escaping(String?)->Bool,onNew:@escaping()->Void) {
        self.program=program;self.folders=folders;self.current=current;self.submit=submit;self.onNew=onNew
        _destination=State(initialValue:current)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            Text("移动程序").font(StudioTypography.paneTitle)
            Text(program.name).lineLimit(2)
            Picker("移至",selection:$destination) {
                Text("根目录").tag(nil as String?)
                ForEach(folders) { folder in Text(folder.name).tag(Optional(folder.id)) }
            }
            HStack {
                Button("新建文件夹…",action:onNew)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("移动") { if submit(destination) { dismiss() } }.keyboardShortcut(.defaultAction).disabled(destination==current)
            }
        }.padding(22).frame(width:370)
    }
}

private struct FolderNameSheet:View {
    @Environment(\.dismiss) private var dismiss
    @State private var editor=FolderNameEditor()
    @State private var validationMessage:String?
    let original:String,title:String
    let submit:(String)->Bool

    private func save() {
        let name=ProgramFolder.cleanName(editor.draft)
        guard !name.isEmpty,name.count<=80 else {
            validationMessage="请输入 1–80 个字符的文件夹名称"
            return
        }
        if submit(name) { dismiss() }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            Text(title).font(StudioTypography.paneTitle)
            FolderNameInput(original:original,editor:editor,onSubmit:save).frame(height:26)
            if let validationMessage=validationMessage {
                Text(validationMessage).font(StudioTypography.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存",action:save).buttonStyle(.borderedProminent)
            }
        }.padding(22).frame(width:340)
    }
}

/// Keep the composing text in the native field editor. A button click must read
/// the actual visible draft, even if an input method has not sent a change yet.
@MainActor private final class FolderNameEditor {
    weak var field:NSTextField?
    var draft:String {
        guard let field=field else { return "" }
        return field.currentEditor()?.string ?? field.stringValue
    }
}

private struct FolderNameInput:NSViewRepresentable {
    let original:String
    let editor:FolderNameEditor
    let onSubmit:()->Void

    func makeCoordinator()->Coordinator { Coordinator(onSubmit:onSubmit) }
    func makeNSView(context:Context)->NSTextField {
        let field=InitialFocusFolderField(string:original)
        field.placeholderString="文件夹名称"
        field.setAccessibilityLabel("文件夹名称")
        field.font = .systemFont(ofSize:13)
        field.isBezeled=true;field.bezelStyle = .roundedBezel
        field.cell?.usesSingleLineMode=true
        field.target=context.coordinator;field.action=#selector(Coordinator.submit)
        editor.field=field
        return field
    }
    func updateNSView(_ field:NSTextField,context:Context) {
        // Never set stringValue in a view refresh; doing so would reset composition and selection.
        context.coordinator.onSubmit=onSubmit
    }
    @MainActor final class Coordinator:NSObject {
        var onSubmit:()->Void
        init(onSubmit:@escaping()->Void) { self.onSubmit=onSubmit }
        @objc func submit() { onSubmit() }
    }
}

@MainActor private final class InitialFocusFolderField:NSTextField {
    private var requestedFocus=false
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil,!requestedFocus else { return }
        requestedFocus=true
        DispatchQueue.main.async { [weak self] in
            guard let self=self,self.window != nil,self.currentEditor()==nil else { return }
            self.selectText(nil)
        }
    }
}
