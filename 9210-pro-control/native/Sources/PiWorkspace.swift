import Foundation

/// A fresh, restricted tool capability for one user turn. All drafts remain
/// private to this turn until Pi finishes and the workspace still matches.
@MainActor final class PiWorkspace {
    let scope:AIContext
    let model:AppModel
    let query:String
    private(set) var library:AILibraryAgent?
    private(set) var draft:AIProgramDraft?
    private(set) var proposal:AIConversation.Proposal?
    private(set) var question:String?
    private(set) var choices=[String]()
    private(set) var changed=false
    private var inspected=Set<String>()
    private var readLocal=false
    var log:((String)->Void)?

    init(_ model:AppModel,scope:AIContext,query:String,library:AILibraryAgent?,draft:AIProgramDraft?) throws {
        self.scope=scope
        self.model=model
        self.query=query
        self.draft=draft
        if scope == .library {
            self.library=try library ?? AILibraryAgent(model)
        }
        try verify()
    }
    func verify() throws {
        if scope == .chat { return }
        guard !model.manualControlsLocked,!model.isResetting,model.workspaceLoadedSafely else {
            throw ControlError.invalid("工作区不可用或工作站正在操作。")
        }
        try library?.verify(model)
        try draft?.verify(model)
    }
    func call(_ name:String,_ params:JSONObject) throws -> JSONObject {
        try verify()
        let denied=ControlError.invalid("当前范围不支持这项操作，或工具参数不正确。")
        guard scope != .chat,question==nil else { throw denied }
        switch name {
        case "studio_catalog":
            guard scope == .library,let library,params.isEmpty else { throw denied }
            log?("Pi 已查阅目录 · \(library.library.programs.count) 个程序")
            return library.catalog(model)
        case "studio_read":
            guard scope == .library,let library,params.count==1,let refs=params["refs"] as? [String],
                  (1...4).contains(refs.count),Set(refs).count==refs.count,inspected.union(refs).count<=8 else { throw denied }
            let records=try refs.map { try library.inspect($0) }
            guard try JSONSerialization.data(withJSONObject:records).count<=250*1024 else {
                throw ControlError.invalid("程序内容过多，请减少一次查阅的数量。")
            }
            inspected.formUnion(refs)
            for item in records { log?("Pi 已查阅「\(item.text("name"))」 · \(item.integer("count")) 步") }
            return ["programs":records]
        case "studio_preview":
            guard scope == .library,let library,params.count==1,let plans=params["plans"] as? [JSONObject] else { throw denied }
            for plan in plans where plan.text("op") != "create" {
                let ref=plan.text("source")
                guard inspected.contains(ref) else { throw ControlError.invalid("请先用 studio_read 核对本轮来源，再提交修改。") }
                if plan.text("op")=="update",ref.hasPrefix("P"),AIConversation.protectOriginal(query) {
                    throw ControlError.invalid("用户要求保留原件，请新建或复制程序。")
                }
            }
            let next=try library.planning(plans,schema:model.schema)
            self.library=next
            changed=true
            inspected=inspected.filter { !$0.hasPrefix("D") }
            log?("本机校验通过 · \(next.items.count) 份待确认草稿")
            return ["saved":false,"drafts":next.catalog(model).array("drafts"),"status":"等待用户在窗口核对并确认，不要重复提交。"]
        case "studio_steps":
            guard scope == .selection || scope == .program,let draft,params.isEmpty else { throw denied }
            readLocal=true
            log?("Pi 已查阅「\(draft.program.name)」的\(scope.rawValue)")
            return draft.context(in:model.workspace)
        case "studio_preview_steps":
            guard scope == .selection || scope == .program,let draft,params.count==1,
                  let edits=params["edits"] as? [JSONObject],!edits.isEmpty else { throw denied }
            guard readLocal else { throw ControlError.invalid("请先用 studio_steps 查看当前范围。") }
            let next=try draft.applying(edits,workspace:model.workspace)
            let count=try next.preview(model),diff=next.changes
            self.draft=next
            proposal=diff.isEmpty ? nil : AIConversation.Proposal(draft:next,changes:diff,actions:count)
            changed=true
            readLocal=false
            log?("本机校验通过 · \(diff.count) 处改动")
            return ["saved":false,"changes":diff.count,"status":"待用户核对"]
        case "studio_question":
            guard params.count==2,let text=params["question"] as? String,!text.isEmpty,text.count<=1000,
                  let options=params["choices"] as? [String],(2...4).contains(options.count),
                  options.allSatisfy({ !$0.isEmpty && $0.count<=200 }) else { throw denied }
            question=text
            choices=options
            return ["status":"问题已展示，请结束本轮。"]
        default:throw denied
        }
    }
}
