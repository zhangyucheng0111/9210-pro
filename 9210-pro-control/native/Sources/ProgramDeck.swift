import Foundation

/// A read-only snapshot of the selected program. Hole markers are the configured
/// origins of moves, not a prediction of which channels actually carry tips.
struct ProgramDeck:Identifiable {
    struct Slot:Identifiable {
        let id:Int
        let material:String
        let rows:Int
        let columns:Int
        var actions:[String]=[]
        var starts:Set<Int>=[]
        var issue:String?
        var used:Bool { !actions.isEmpty }
        var title:String { material.isEmpty ? "未设耗材" : material }
        var usage:String { used ? actions.joined(separator:"、") : "未使用" }
        var detail:String {
            var parts=["T\(id)",title,usage]
            if !starts.isEmpty {
                let positions=starts.sorted().map { WellAddress.label(row:$0/columns,column:$0%columns) }
                parts.append("起点 "+positions.joined(separator:"、"))
            }
            return parts.joined(separator:" · ")
        }

        mutating func record(_ step:Step) {
            if !actions.contains(step.name) { actions.append(step.name) }
            guard step.event != 6 else { return }
            let row=step.raw.integer("x_axis",-1),column=step.raw.integer("y_axis",-1)
            if !(1...48).contains(rows) || !(1...48).contains(columns) {
                issue="耗材孔位未设置"
            } else if !(0..<rows).contains(row) || !(0..<columns).contains(column) {
                issue="起点超出耗材范围"
            } else {
                starts.insert(row*columns+column)
            }
        }
    }

    let id=UUID()
    let programName:String
    let tableName:String
    private(set) var slots:[Slot]=[]
    private(set) var warning:String?

    init(program:Program,workspace:Workspace) {
        programName=program.name
        let tableID=program.worktableID
        let tables=(workspace.tables["WorkTable"] as? [JSONObject] ?? []).filter { $0.integer("id")==tableID }
        let table=tables.first ?? [:]
        tableName=table.text("NickName",table.text("MatrixName","台面 \(tableID)"))
        guard tables.count==1,table.integer("Model")==1 else {
            warning="台面 \(tableID) 缺失、重复或不可用"
            return
        }
        let plates=table.array("WorkTablets")
        guard !plates.isEmpty else { warning="当前台面没有板位";return }
        guard plates.enumerated().allSatisfy({ $0.element.integer("Number")==$0.offset+1 }) else {
            warning="板位编号缺失、重复或错位，请检查「位置 / 底板」"
            return
        }
        let steps:[Step]
        do { steps=program.steps.isEmpty ? [] : try program.expanded() }
        catch { warning="无法展开程序，\(error.localizedDescription)";return }
        slots=plates.map { plate in
            let material=plate.object("Material")
            return Slot(id:plate.integer("Number"),material:material.text("Name"),
                        rows:material.integer("HoleRow"),columns:material.integer("HoleColum"))
        }
        // Like Compiler.compile, oscillation uses the global setting. Wait
        // steps may contain a stale plate_number and never refer to a plate.
        let config=workspace.config
        let shock=config["shockPlate"] == nil ? 0 : config.integer("shockPlate",-1)
        var missing=Set<Int>()
        for step in steps where step.event != 7 {
            let number=step.event==6 ? (shock==0 ? 1 : shock) : step.plate
            guard (1...slots.count).contains(number) else { missing.insert(number);continue }
            slots[number-1].record(step)
        }
        var problems=missing.sorted().map { $0>0 ? "缺少 T\($0)" : "板位编号无效" }
        for slot in slots {
            if let issue=slot.issue { problems.append("T\(slot.id) "+issue) }
        }
        if !problems.isEmpty { warning=problems.joined(separator:"，") }
    }
}
