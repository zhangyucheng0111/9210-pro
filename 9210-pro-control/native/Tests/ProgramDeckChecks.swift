import Foundation

/// Standalone offline checks. Compile alongside Sources/*.swift except App.swift.
@main struct ProgramDeckChecks {
    static func main() throws {
        var checks=0
        func check(_ value:Bool,_ label:String) {
            precondition(value,label)
            checks+=1
        }
        let slots:[JSONObject]=(1...10).map { n in
            ["Number":n,"Material":["Name":"P\(n)","HoleRow":"8","HoleColum":12] as JSONObject]
        }
        let table:JSONObject=["id":4,"NickName":"Plate test","Model":1,"WorkTablets":slots]
        var workspace=Workspace(tables:["WorkTable":[table],"ZWorkConfig":["shockPlate":10]],programs:[],source:"fixture")
        var program=Program.blank(name:"Read only",table:4)
        func deck()->ProgramDeck { ProgramDeck(program:program,workspace:workspace) }
        let blank=deck()
        check(blank.slots.count==10 && !blank.slots.contains(where:\.used),"all configured slots are visible without any steps")
        check(blank.tableName=="Plate test" && blank.programName==program.name,"correct program and table")
        var aspiration=Step.blank(3,plate:2)
        aspiration.raw=WellAddress.set(aspiration.raw,row:1,column:3,rows:8,columns:12)
        program.steps=[.blank(1),aspiration,.blank(4,plate:6),.blank(5,plate:6),.blank(2),.blank(7,plate:5),.blank(6,plate:9),.blank(9,plate:7)]
        _=try program.group(from:1,to:4,count:3)
        let saved=try fingerprint(program.saved),settings=try fingerprint(workspace.tables)
        let preview=deck()
        check(preview.warning==nil,"valid program")
        check(preview.slots.filter(\.used).map(\.id)==[1,2,6,7,8,10],"wait ignored and shock plate from global configuration")
        check(preview.slots[1].starts==[15] && preview.slots[1].detail.contains("B4"),"only the configured start is marked, not the full rectangle")
        check(preview.slots[5].actions==["排液","混匀"],"loop actions retained once and in order")
        check(preview.slots[6].usage=="分段下降吸液","segmented aspiration")
        check(preview.slots[9].usage=="震荡" && preview.slots[9].starts.isEmpty,"oscillation has no well start")
        check(try fingerprint(program.saved)==saved,"original program unchanged")
        check(try fingerprint(workspace.tables)==settings,"original deck unchanged")
        workspace.tables["ZWorkConfig"]=["shockPlate":0]
        check(deck().slots[0].actions.contains("震荡"),"default shock plate matches compiler")
        program.steps=[.blank(3,plate:42)]
        check(deck().warning?.contains("T42")==true,"missing plate")
        program.steps=[aspiration]
        program.steps[0].raw["x_axis"]=8
        check(deck().slots[1].issue != nil && deck().slots[1].starts.isEmpty,"invalid starting row")
        program.steps=[.blank(8)]
        check(deck().warning != nil,"invalid loop")
        program.worktableID=99
        check(deck().warning != nil && deck().slots.isEmpty,"unavailable table")
        print("Program deck checks passed: \(checks)")
    }
}
