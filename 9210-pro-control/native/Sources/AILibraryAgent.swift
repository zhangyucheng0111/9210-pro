import Foundation

/// A session-local catalog. P references address saved programs. D references
/// address isolated drafts. A model can never supply an internal program ID.
struct AILibraryAgent {
    struct Item: Identifiable {
        let id:String
        let existing:Bool
        let sourceName:String?
        var folder:String
        var draft:AIProgramDraft
        var actions=0
        var program:Program { draft.program }
        var title:String { (existing ? "更新" : "新建")+" · "+program.name }
    }
    let identity:UUID
    let library:Workspace
    private let baseline:String
    private(set) var items=[Item]()
    private var counter=0

    @MainActor init(_ app:AppModel) throws {
        guard app.workspaceLoadedSafely else { throw ControlError.invalid("工作区不可用。") }
        identity=app.workspaceIdentity
        library=app.workspace
        baseline=try fingerprint(app.workspace.saved)
    }

    @MainActor func verify(_ app:AppModel) throws {
        guard app.workspaceLoadedSafely,app.workspaceIdentity==identity,
              try fingerprint(app.workspace.saved)==baseline else {
            throw ControlError.invalid("程序库或参数在对话期间发生变化，未写入。请新建对话后重试。")
        }
    }

    func folder(of p:Program)->String {
        library.programFolders.first { $0.id==library.programFolderAssignments[p.id] }?.name ?? ""
    }
    func tableName(_ id:Int)->String {
        let table=library.worktable(id)
        return table.text("NickName",table.text("MatrixName","台面 \(id)"))
    }
    private func saved(_ ref:String) throws -> Program {
        guard ref.first=="P",let i=Int(ref.dropFirst()),i>0,i<=library.programs.count,ref=="P\(i)" else {
            throw ControlError.invalid("程序编号无效，请从目录选择。")
        }
        return library.programs[i-1]
    }
    private func resolveFolder(_ value:String,new:Bool) throws -> String {
        let wanted=ProgramFolder.cleanName(value)
        if wanted.isEmpty { return "" }
        let names=library.programFolders.map(\.name)+items.map(\.folder)
        if let name=names.first(where:{ $0.caseInsensitiveCompare(wanted) == .orderedSame }) { return name }
        if new && wanted.count<=80 { return wanted }
        let matches=Set(names.filter { $0.localizedCaseInsensitiveContains(wanted) })
        if matches.count==1,let match=matches.first { return match }
        throw ControlError.invalid("文件夹「\(wanted)」不存在或有多个匹配，请核对目录或向用户确认。")
    }

    @MainActor func catalog(_ app:AppModel)->JSONObject {
        func row(_ ref:String,_ p:Program,_ folder:String)->JSONObject {
            ["ref":ref,"name":p.name,"folder":folder,"table":p.worktableID,"steps":p.steps.count]
        }
        let entries=library.programs.enumerated().map { row("P\($0.offset+1)",$0.element,folder(of:$0.element)) }
        let tables=AIProgramDraft.tableOptions(library)
        var result:JSONObject=["folders":library.programFolders.map(\.name),"programs":entries,"tables":tables,"liquids":AIProgramDraft.liquidOptions(library),
                               "drafts":items.map { row($0.id,$0.program,$0.folder) }]
        if let i=library.programs.firstIndex(where:{ $0.id==app.selection }) {
            result["current"]="P\(i+1)"
            let selected=app.chosenStepIDs,p=library.programs[i]
            result["selected"]=p.steps.indices.filter { selected.contains(p.steps[$0].id) }.map { $0+1 }
        }
        return result
    }

    func inspect(_ ref:String) throws -> JSONObject {
        let p:Program
        if let item=items.first(where:{ $0.id==ref }) { p=item.program }
        else { p=try saved(ref) }
        let draft=try AIProgramDraft(libraryProgram:p,identity:identity)
        var data=draft.context(in:library)
        data["name"]=p.name
        data["ref"]=ref
        data["table"]=p.worktableID
        return data
    }

    // Resolve an explicit template name locally. Only a single exact match
    // or a small, unambiguous family in one folder can be prefetched.
    func references(for request:String)->[String] {
        let cues=["参考","类似","参照","仿照","照着"]
        guard let cue=cues.compactMap({ request.range(of:$0) }).min(by:{ $0.lowerBound<$1.lowerBound }),
              !["不要","不需要","无需","别","不用","不许","禁止","不要读取","仅列出"].contains(where:request.contains)
        else { return [] }
        let rest=request[cue.upperBound...].drop(while:{ $0.isWhitespace || "「《“‘\"'".contains($0) })
        let token=String(rest.prefix { !$0.isWhitespace && !"，。！？、：；,;:!?）》」”’\"'".contains($0) })
        guard (3...80).contains(token.count) else { return [] }
        let entries=library.programs.enumerated()
        let exact=entries.filter { $0.element.name.caseInsensitiveCompare(token) == .orderedSame }
        if !exact.isEmpty { return exact.count==1 ? ["P\(exact[0].offset+1)"] : [] }
        guard token.count>=4,token.last?.isNumber==true else { return [] }
        let matches=entries.filter { _,p in
            let name=p.name
            guard name.lowercased().hasPrefix(token.lowercased()),let next=name.dropFirst(token.count).first else { return false }
            return "-_ (（.xX×".contains(next)
        }
        guard (1...4).contains(matches.count),Set(matches.map { folder(of:$0.element) }).count==1 else { return [] }
        return matches.map { "P\($0.offset+1)" }
    }

    private func name(_ raw:Any?) throws -> String {
        guard let text=raw as? String else { throw ControlError.invalid("程序需要名称。") }
        let result=text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !result.isEmpty,result.count<=100,result.rangeOfCharacter(from:.controlCharacters)==nil else {
            throw ControlError.invalid("程序名应为 1–100 个字符。")
        }
        return result
    }

    private mutating func stage(_ plan:JSONObject) throws {
        let op=plan.text("op")
        let source=plan.text("source")
        let allowed:Set<String>=["op","name","folder","newFolder","edits"]
        guard ["create","copy","update"].contains(op),
              Set(plan.keys).isSubset(of:allowed.union([op=="create" ? "table":"source"])),
              plan["folder"]==nil || plan["folder"] is String,
              plan["newFolder"]==nil || plan["newFolder"] is Bool,
              let edits=(plan["edits"] ?? [JSONObject]()) as? [JSONObject],edits.count<=200 else {
            throw ControlError.invalid("程序操作格式不正确，只能新建、复制或更新程序。")
        }
        var item:Item
        if op=="update",let pending=items.first(where:{ $0.id==source }) {
            item=pending
        } else {
            var p:Program
            var originalName:String?
            var destination=""
            if op=="create" {
                let table=try AIProgramDraft.number(plan["table"])
                let range=try library.resolvedTableHeadRange(table)
                p=Program.blank(name:try name(plan["name"]),range:range,table:table)
                p.motionSpeeds=try library.checkedDefaultMotionSpeeds()
            } else {
                p=try saved(source)
                destination=folder(of:p)
                if op=="copy" {
                    originalName=p.name
                    p.id=UUID().uuidString
                    p.raw["solutionId"]=p.id
                    p.name=try name(plan["name"])
                    p.raw["name"]=p.name
                    p.origin="Mac AI 副本"
                    p.orderConfirmed=false
                    p.steps=p.steps.map { $0.copied() }
                } else if items.contains(where:{ $0.program.id==p.id }) {
                    throw ControlError.invalid("该程序已有草稿，继续编辑请使用 D 编号。")
                }
            }
            counter+=1
            var initial=p
            if op=="copy" { initial.steps=[] }
            var draft=try AIProgramDraft(libraryProgram:initial,identity:identity)
            draft.program=p
            draft.visible=Set(p.steps.map(\.id))
            if op=="copy" { draft.copied=draft.visible }
            item=Item(id:"D\(counter)",existing:op=="update",sourceName:originalName,folder:destination,draft:draft)
        }
        if let raw=plan["name"] {
            let target=try name(raw)
            if target != item.program.name {
                item.draft.program.name=target
                item.draft.program.raw["name"]=target
            }
        }
        if let folder=plan["folder"] as? String {
            item.folder=try resolveFolder(folder,new:plan["newFolder"] as? Bool == true)
        }
        if !edits.isEmpty {
            item.draft=try item.draft.applying(edits,workspace:library)
        }
        if let index=items.firstIndex(where:{ $0.id==item.id }) { items[index]=item }
        else { items.append(item) }
    }

    // Build all programs locally and compile before publishing a single change.
    private func materialized(schema:CommandSchema) throws -> (Workspace,[Int]) {
        var next=library,counts=[Int]()
        var total=0
        for item in items {
            let p=item.program
            let changedName = !item.existing || item.draft.original.name != p.name
            if changedName,next.programs.contains(where:{ $0.id != p.id && $0.name.localizedCaseInsensitiveCompare(p.name) == .orderedSame }) {
                throw ControlError.invalid("已有「\(p.name)」，请给新程序起一个不重复的名称。")
            }
            guard !p.steps.isEmpty else { throw ControlError.invalid("「\(p.name)」为空，请补充具体步骤或向用户确认。") }
            total+=p.steps.count
            guard total<=10000 else { throw ControlError.invalid("一次最多处理 10,000 步。") }
            if item.existing {
                guard let index=next.programs.firstIndex(where:{ $0.id==p.id }) else { throw ControlError.invalid("找不到待更新程序。") }
                next.programs[index]=p
            } else { next.programs.append(p) }
            if item.folder.isEmpty { next.programFolderAssignments[p.id]=nil }
            else {
                let folderID=try next.programFolders.first(where:{ $0.name==item.folder })?.id ?? next.createProgramFolder(item.folder)
                next.programFolderAssignments[p.id]=folderID
            }
            let compiled=try Compiler(workspace:next,schema:schema).compile(p)
            guard !compiled.isEmpty else { throw ControlError.invalid("没有可执行的步骤。") }
            counts.append(compiled.count)
        }
        return (next,counts)
    }

    func planning(_ plans:[JSONObject],schema:CommandSchema) throws -> Self {
        guard (1...12).contains(plans.count) else { throw ControlError.invalid("每次请处理 1–12 个程序。") }
        var target=self
        for plan in plans { try target.stage(plan) }
        guard target.items.count<=12 else { throw ControlError.invalid("一次最多保留 12 份草稿。") }
        let (_,counts)=try target.materialized(schema:schema)
        for index in counts.indices { target.items[index].actions=counts[index] }
        return target
    }

    @MainActor func commit(_ app:AppModel) throws {
        guard !items.isEmpty,!app.manualControlsLocked,!app.programLibraryLocked,!app.isResetting else {
            throw ControlError.invalid("没有可保存的草稿，或当前工作站忙碌。")
        }
        try verify(app)
        let (next,_)=try materialized(schema:app.schema)
        let focus=app.selection ?? items[0].program.id
        let affectsFocus=items.contains(where:{ $0.program.id==focus })
        _=try app.commitProgramImport(next,selecting:focus,backup:true,undoable:affectsFocus,
                                      preserveEditor:!affectsFocus && app.selection != nil)
        app.notice="已保存 \(items.count) 个程序 · 已备份工作区"
    }
}
