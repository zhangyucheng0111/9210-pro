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
    @State private var movingFolder:ProgramFolder?
    @State private var pendingDeletion:Deletion?

    private struct FolderEdit:Identifiable {
        var folder:ProgramFolder?=nil
        var movingProgram:String?=nil
        var parentID:String?=nil
        var grouping:String?=nil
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
            case .folder(let folder):return folder.parentID==nil
                ? "子文件夹和直属程序会移回根目录，子文件夹里的程序保持原位。"
                : "里面的程序会移到上一级文件夹。"
            }
        }
        var action:String { if case .folder=self { return "移除文件夹" };return "删除程序" }
    }
    private var query:String { search.trimmingCharacters(in:.whitespacesAndNewlines) }
    private var activeProgramFolder:String? { model.selection.flatMap { model.workspace.programFolderAssignments[$0] } }
    private var roots:[ProgramFolder] { model.workspace.programFolders.filter { $0.parentID==nil } }
    private func expand(_ id:String) {
        expandedFolders.insert(id)
        if let parent=model.workspace.programFolders.first(where:{ $0.id==id })?.parentID { expandedFolders.insert(parent) }
    }
    private var rows:[ProgramLibraryTable.Row] {
        let workspace=model.workspace,q=query
        let validFolders=Set(workspace.programFolders.map(\.id))
        let groups=Dictionary(grouping:workspace.programs) { program in
            workspace.programFolderAssignments[program.id].flatMap { validFolders.contains($0) ? $0 : nil }
        }
        func matches(_ p:Program)->Bool { q.isEmpty || p.name.localizedCaseInsensitiveContains(q) }
        var result:[ProgramLibraryTable.Row]=[]
        let folders=Dictionary(grouping:workspace.programFolders,by:\.parentID)
        func appendFolder(_ folder:ProgramFolder,depth:Int,showAll:Bool) {
            let showContents=showAll || folder.name.localizedCaseInsensitiveContains(q)
            let expanded = !q.isEmpty || expandedFolders.contains(folder.id)
            let start=result.count
            result.append(.init(id:folder.id,name:folder.name,kind:.folder(expanded:expanded),depth:depth))
            guard expanded else { return }
            if depth==0 {
                for child in folders[folder.id] ?? [] { appendFolder(child,depth:1,showAll:showContents) }
            }
            for program in groups[folder.id] ?? [] where showContents || matches(program) {
                result.append(.init(id:program.id,name:program.name,kind:.program(range:program.range,indented:true),depth:depth+1))
            }
            if !showContents && result.count==start+1 { result.removeLast() }
        }
        for folder in folders[nil] ?? [] { appendFolder(folder,depth:0,showAll:q.isEmpty) }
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
                TextField("查找程序或文件夹",text:$search).textFieldStyle(.plain).focused($searchFocused)
                if !search.isEmpty {
                    Button { search="";searchFocused=true } label:{ Image(systemName:"xmark.circle.fill").frame(width:22,height:24).contentShape(Rectangle()) }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("清空搜索")
                }
            }.font(StudioTypography.metadata).padding(.leading,10).padding(.trailing,6).frame(height:34)
                .background(accent.surface,in:RoundedRectangle(cornerRadius:10))
                .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(searchFocused ? accent.fill : Style.line).allowsHitTesting(false))
                .padding(.horizontal,12).padding(.bottom,9)
            ProgramLibraryTable(model:model,rows:visible,searching:!query.isEmpty,sidebarSelection:$sidebarSelection,toggleFolder:{ id in
                if expandedFolders.contains(id) { expandedFolders.remove(id) } else { expandedFolders.insert(id) }
            },actions:rowActions,expandFolder:expand)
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
                        ForEach(folderActions(folder),id:\.title) { action in
                            Button(action.title,action:action.run)
                        }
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
        .background(accent.rail).disabled(model.programNavigationLocked)
        .onChange(of:activeProgramFolder) { _, id in if let id { expand(id) } }
        .onChange(of:model.workspaceIdentity) { _,_ in expandedFolders=[];search="";folderEdit=nil;moveRequest=nil;movingFolder=nil;pendingDeletion=nil }
        .sheet(item:$folderEdit) { edit in
            FolderNameSheet(original:edit.folder?.name ?? "",parents:roots,available:model.workspace.groupableFolders,
                            parent:edit.parentID,grouping:edit.grouping) { name,parent,children in
                if let folder=edit.folder { return model.renameProgramFolder(folder.id,to:name) }
                guard let id=model.createProgramFolder(name,parentID:parent,including:children) else { return false }
                if let program=edit.movingProgram { model.moveProgram(program,toFolder:id) }
                search="";expand(id);return true
            }
        }
        .sheet(item:$movingFolder) { folder in
            LibraryMoveSheet(title:"移动文件夹",name:folder.name,
                             folders:roots.filter { $0.id != folder.id }.map { .init(id:$0.id,title:$0.name) },
                             current:folder.parentID) { target in
                guard model.moveProgramFolder(folder.id,toParent:target) else { return false }
                search=""
                if let target { expand(target) }
                return true
            }
        }
        .sheet(item:$moveRequest) { program in
            LibraryMoveSheet(title:"移动程序",name:program.name,folders:model.workspace.programFolderChoices,current:model.workspace.programFolderAssignments[program.id]) { target in
                guard model.moveProgram(program.id,toFolder:target) else { return false }
                if let target { expand(target) };return true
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
            return model.workspace.programIDs(inFolder:folder.id)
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
    private func folderActions(_ folder:ProgramFolder)->[ProgramLibraryTable.Action] {
        var actions=[ProgramLibraryTable.Action]()
        if folder.parentID==nil {
            actions.append(.init(title:"新建子文件夹…",run:{ folderEdit=FolderEdit(parentID:folder.id) }))
        }
        if !model.workspace.programFolders.contains(where:{ $0.parentID==folder.id }) {
            if roots.contains(where:{ $0.id != folder.id && $0.id != folder.parentID }) {
                actions.append(.init(title:"移至母文件夹…",run:{ movingFolder=folder }))
            }
            if folder.parentID != nil {
                actions.append(.init(title:"移回根目录",run:{ model.moveProgramFolder(folder.id,toParent:nil) }))
            } else {
                actions.append(.init(title:"新建母文件夹并移入…",run:{ folderEdit=FolderEdit(grouping:folder.id) }))
            }
        }
        actions.append(.init(title:"重命名文件夹…",run:{ folderEdit=FolderEdit(folder:folder) }))
        return actions
    }
    private func rowActions(_ selection:ProgramLibraryTable.Selection)->[ProgramLibraryTable.Action] {
        if let folder=selectedFolder(selection) {
            var actions=folderActions(folder)
            if !exportedProgramIDs(selection).isEmpty { actions.append(.init(title:exportTitle(selection),run:{ export(selection) })) }
            actions.append(.init(title:"移除文件夹…",run:{ pendingDeletion = .folder(folder) }))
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

private struct LibraryMoveSheet:View {
    @Environment(\.dismiss) private var dismiss
    @State private var destination:String?
    let title:String,name:String,folders:[Workspace.FolderChoice],current:String?
    let submit:(String?)->Bool
    let onNew:(()->Void)?
    init(title:String,name:String,folders:[Workspace.FolderChoice],current:String?,submit:@escaping(String?)->Bool,onNew:(()->Void)?=nil) {
        self.title=title;self.name=name;self.folders=folders;self.current=current;self.submit=submit;self.onNew=onNew
        _destination=State(initialValue:current)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            Text(title).font(StudioTypography.paneTitle)
            Text(name).lineLimit(2)
            Picker("移至",selection:$destination) {
                Text("根目录").tag(nil as String?)
                ForEach(folders) { folder in Text(folder.title).tag(Optional(folder.id)) }
            }
            HStack {
                if let onNew { Button("新建文件夹…",action:onNew) }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("移动") { if submit(destination) { dismiss() } }.keyboardShortcut(.defaultAction).disabled(destination==current)
            }
        }.padding(22).frame(width:370)
    }
}

private struct FolderNameSheet:View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.studioAccent) private var accent
    @State private var editor=FolderNameEditor()
    @State private var validationMessage:String?
    @State private var parent:String?
    @State private var children:Set<String>
    let original:String
    let parents:[ProgramFolder],available:[ProgramFolder]
    let submit:(String,String?,Set<String>)->Bool

    init(original:String,parents:[ProgramFolder],available:[ProgramFolder],parent:String?,grouping:String?,
         submit:@escaping(String,String?,Set<String>)->Bool) {
        self.original=original;self.parents=parents;self.available=available;self.submit=submit
        _parent=State(initialValue:parent)
        _children=State(initialValue:grouping.map { [$0] } ?? [])
    }
    private var title:String {
        if !original.isEmpty { return "重命名文件夹" }
        if parent != nil { return "新建子文件夹" }
        return children.isEmpty ? "新建文件夹":"新建母文件夹"
    }
    private var groupingList:some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Text("移入已有文件夹").font(StudioTypography.section)
                Spacer()
                Text(children.isEmpty ? "可多选":"已选 \(children.count) 个").font(StudioTypography.metadata).foregroundStyle(accent.secondary)
            }
            ScrollView {
                LazyVStack(spacing:0) {
                    ForEach(available) { folder in
                        Toggle(isOn:Binding(get:{ children.contains(folder.id) },set:{ checked in
                            if checked { children.insert(folder.id) } else { children.remove(folder.id) }
                        })) {
                            Label(folder.name,systemImage:"folder.fill").lineLimit(1)
                                .frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                        }.toggleStyle(.checkbox).frame(height:31).help(folder.name)
                    }
                }.padding(.horizontal,12).padding(.vertical,5)
            }
            .frame(height:CGFloat(min(available.count,6)*31+10))
            .background(accent.canvas,in:RoundedRectangle(cornerRadius:9))
            .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(Style.line).allowsHitTesting(false))
        }
    }

    private func save() {
        let name=ProgramFolder.cleanName(editor.draft)
        guard !name.isEmpty,name.count<=80 else {
            validationMessage="请输入 1–80 个字符的文件夹名称"
            return
        }
        if submit(name,parent,parent==nil ? children:[]) { dismiss() }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            Text(title).font(StudioTypography.paneTitle)
            FolderNameInput(original:original,editor:editor,onSubmit:save).frame(height:26)
            if original.isEmpty && !parents.isEmpty {
                Picker("位置",selection:$parent) {
                    Text("根目录").tag(nil as String?)
                    ForEach(parents) { folder in Text(folder.name).tag(Optional(folder.id)) }
                }.disabled(!children.isEmpty)
                if parent==nil && !available.isEmpty { groupingList }
            }
            if let validationMessage=validationMessage {
                Text(validationMessage).font(StudioTypography.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.buttonStyle(StudioButtonStyle()).keyboardShortcut(.cancelAction)
                Button("保存",action:save).buttonStyle(StudioButtonStyle(primary:true)).keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width:390).background(accent.surface)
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
        // Leaving the field to tick a folder is not a submission.
        field.delegate=context.coordinator
        editor.field=field
        return field
    }
    func updateNSView(_ field:NSTextField,context:Context) {
        // Never set stringValue in a view refresh; doing so would reset composition and selection.
        context.coordinator.onSubmit=onSubmit
    }
    @MainActor final class Coordinator:NSObject,NSTextFieldDelegate {
        var onSubmit:()->Void
        init(onSubmit:@escaping()->Void) { self.onSubmit=onSubmit }
        func control(_ control:NSControl,textView:NSTextView,doCommandBy command:Selector)->Bool {
            guard command == #selector(NSResponder.insertNewline(_:)),!textView.hasMarkedText() else { return false }
            onSubmit()
            return true
        }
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
