import Foundation

// No AppModel, UI or device transport is instantiated. Exercised against both
// the bundled tables and a private workspace fixture via test-quick-recipes.sh.
@main struct QuickRecipeChecks {
    static func main() throws {
        let args=CommandLine.arguments
        guard args.count==3,URL(fileURLWithPath:args[2]).lastPathComponent.hasPrefix("9210-quick-recipes.") else {
            throw ControlError.invalid("Use test-quick-recipes.sh with an isolated directory")
        }
        let resources=URL(fileURLWithPath:args[1]),root=URL(fileURLWithPath:args[2])
        let source=root.appendingPathComponent("workspace.json")
        let file=root.appendingPathComponent("templates/quick.json")
        let schema=try CommandSchema(url:resources.appendingPathComponent("command_schema.json"))
        let fixture=FileManager.default.fileExists(atPath:source.path)
        if !fixture {
            let seeds=try Workspace.load(directory:resources.appendingPathComponent("dataJson"))
            try jsonData(seeds.saved).write(to:source)
        }
        let original=try Data(contentsOf:source)
        guard let raw=try jsonObject(original) as? JSONObject else { throw ControlError.invalid("Invalid workspace fixture") }
        let w=try Workspace.restore(raw),baseline=try fingerprint(w.saved)
        let compiler=Compiler(workspace:w,schema:schema)
        var checks=0
        func check(_ ok:@autoclosure () throws -> Bool,_ label:String) throws {
            guard try ok() else { throw ControlError.invalid("FAILED: "+label) };checks+=1
        }
        func reject(_ label:String,_ call:() throws -> Void)throws {
            do { try call() } catch ControlError.invalid { checks+=1;return }
            throw ControlError.invalid("FAILED (accepted): "+label)
        }
        let tables=QuickRecipe.tables(in:w)
        try check(try tables.allSatisfy { try w.resolvedTableHeadRange($0.integer("id"))==20 },"20 µL combinations only")
        var catalog=try QuickCatalog.load(file,workspace:w)
        try check(catalog.templates.count==2 && !FileManager.default.fileExists(atPath:file.path),"lazy template defaults")
        var strip=QuickRecipe.seed(.strip,in:w)
        let mix=QuickRecipe.seed(.mix,in:w)
        try check(strip.tableID==8 && [strip.tips,strip.source,strip.target,strip.unload]==[1,3,6,5],"default split deck")
        try check(mix.sourceSlot==nil && mix.defaults.volume=="6","in-place template has no source")
        if strip.deckStamp.isEmpty {
            try reject("unconfirmed strip location"){_=try strip.plan(in:w,input:strip.defaults)}
            strip.deckStamp=try strip.stamp(in:w)
        }
        var missing=w
        missing.updatePlate(tableID:8,number:3){ $0["Material"]=[:] as JSONObject }
        let unmapped=QuickRecipe.seed(.strip,in:missing)
        try check(unmapped.source==0 && unmapped.deckStamp.isEmpty,"do not substitute a different source")
        try reject("no fallback deck"){_=try unmapped.plan(in:missing,input:unmapped.defaults)}
        for table in tables {
            for kind in QuickKind.allCases {
                var test=QuickRecipe.seed(kind,in:w)
                test.selectTable(table.integer("id"),in:w)
                test.deckStamp=try test.stamp(in:w)
                let plan=try test.plan(in:w,input:test.defaults)
                try plan.check(compiler)
                try check(plan.program.worktableID==table.integer("id"),"use selected combination")
            }
        }

        // Check the full route, every column's starting address and every compiled
        // XYZ against the saved combination (not the template's display name).
        func verifyStrip(_ recipe:QuickRecipe,_ draft:QuickInput,_ slots:[Int],sourceColumn:Int)throws->[CompiledStep] {
            let plan=try recipe.plan(in:w,input:draft)
            try plan.check(compiler)
            let p=plan.program,commands=try compiler.compile(p)
            let events=draft.mixing ? [1,3,4,5,2]:[1,3,4,2]
            try check(p.worktableID==recipe.tableID && p.range==20,"bound deck")
            try check(commands.count==12*events.count && p.steps.count==commands.count,"one pass per column")
            try check(!w.programs.contains{$0.id==p.id} && Set(p.steps.map(\.id)).count==p.steps.count,"independent identities")
            try check(plan.metadata.integer("columnsPerPass")==1 && plan.metadata.object("template").integer("column")==sourceColumn,"strip metadata")
            let deck=w.worktable(p.worktableID).array("WorkTablets")
            for (i,c) in commands.enumerated() {
                let col=i/events.count,event=events[i%events.count]
                let slot=slots[i%slots.count],plate=deck[slot-1]
                let start=event==1 ? 11-col : (event==3 ? sourceColumn-1 : col)
                let step=c.step,raw=step.raw
                let expectedX=plate.number("XPos")+Double(start)*plate.object("Material").number("XSpacing")
                let expected=[expectedX,plate.number("YPos"),plate.number("ZPos")]
                try check(step.event==event && step.plate==slot && step.sourceIndex==i && raw.text("solution_id")==p.id,"identity/order \(i)")
                try check(raw.integer("x_axis")==0 && raw.integer("y_axis")==start && raw.integer("holeId")==start &&
                          step.holes==WellAddress.selectedIDs(row:0,column:start,rows:8,columns:12),"well address \(i)")
                try check(c.positionMM.count==3 && zip(expected,c.positionMM).allSatisfy{abs($0-$1)<0.001},"T\(slot) coordinates \(i)")
                guard let bytes=c.bytes else { throw ControlError.invalid("Missing compiled action") }
                try check(try Wire.decode(bytes).code==UInt16(event),"compiled event \(i)")
                if event==3 || event==4 {
                    try check(step.dose==draft.dose && raw.integer("speed")==((event==3) ? recipe.aspirate:recipe.dispense),"transfer dose/gear \(i)")
                    try check(raw.array("auxiliary_functions").isEmpty,"no mixing blowout added to transfer \(i)")
                } else if event==5 {
                    let gears=recipe[draft.speed]
                    try check(step.dose==Double(recipe.mixVolume) && step.mixTimes==Int(draft.cycles),"mix dose and count \(i)")
                    try check(raw.integer("mix_imb_speed")==gears.aspirate && raw.integer("mix_trap_speed")==gears.dispense,"split mix gears \(i)")
                    let aux=raw.array("auxiliary_functions")
                    if draft.blow {
                        try check(aux.count==1 && aux[0].integer("id")==4 && aux[0].number("mDose")==1,"one mix blowout \(i)")
                    } else {
                        try check(aux.isEmpty && c.deferredBlowout==nil && (c.fields["blowSampleDosage"] ?? 0)==0,"blowout disabled \(i)")
                    }
                }
            }
            return commands
        }
        let standard=try verifyStrip(strip,strip.defaults,[1,3,6,6,5],sourceColumn:1)
        try check(standard[3].deferredBlowout==nil && (standard[3].fields["blowSampleDosage"] ?? 0)>0,"default immediate blowout")
        var draft=QuickInput(volume:"4.5",cycles:"5",speed:.fast,blow:true,lift:"1.5",wait:"0.125")
        strip.column=12;strip.fast.dispense=7;strip.mixVolume="8"
        let deferred=try verifyStrip(strip,draft,[1,3,6,6,5],sourceColumn:12)
        for command in deferred where command.step.event==5 {
            guard let detail=command.deferredBlowout else { throw ControlError.invalid("Expected a deferred blowout") }
            let lift=try compiler.axis(1.5,"z",javaFloatProduct:false)
            try check(detail.waitMS==125 && detail.blow != nil && detail.blowSteps>0 && command.fields["blowSampleDosage"]==0,"deferred timing")
            try check(detail.holdXYZ[2]+lift==command.fields["zBottleBottomPos"],"deferred lift")
        }
        draft.blow=false;draft.lift="-1";draft.wait="bad"
        _=try verifyStrip(strip,draft,[1,3,6,6,5],sourceColumn:12)
        draft.cycles="0";draft.blow=true
        _=try verifyStrip(strip,draft,[1,3,6,5],sourceColumn:12)
        let normalized=try strip.plan(in:w,input:draft).metadata.object("parameters")
        try check(normalized["blow"] as? Bool==false && normalized.text("lift")=="0" && normalized.text("wait")=="0","inactive fields cleared")
        let inPlace=try mix.plan(in:w,input:QuickInput(volume:"8.5",cycles:"2",speed:.slow))
        try inPlace.check(compiler)
        let steps=inPlace.program.steps
        try check(steps.map(\.event)==[1,5,2] && steps.map(\.plate)==[1,6,5],"whole-plate mixing")
        try check(steps.allSatisfy{$0.holes.count==96} && steps[1].mixTimes==2 && steps[1].dose==8.5 && steps[1].raw.integer("mix_imb_speed")==2,"mix input")
        try check(inPlace.metadata.integer("columnsPerPass")==12,"whole plate metadata")
        var locked=strip
        locked.allowVolume=false;locked.allowCycles=false
        let fixed=try locked.plan(in:w,input:QuickInput(volume:"12",cycles:"0"))
        try check(fixed.program.steps[1].dose==3 && fixed.program.steps[3].mixTimes==3,"locked defaults")

        var other=strip
        other.selectTable(9,in:w)
        try reject("deck selection requires confirmation"){ _=try other.plan(in:w,input:other.defaults) }
        other.tips=5;other.unload=1;other.target=2;other.column=7
        other.deckStamp=try other.stamp(in:w)
        _=try verifyStrip(other,other.defaults,[5,3,2,2,1],sourceColumn:7)
        var changed=w
        changed.updatePlate(tableID:9,number:2){ $0["ZPos"]="120.89" }
        try reject("stale calibration"){ _=try other.plan(in:changed,input:other.defaults) }
        var relinked=other
        relinked.deckStamp=try relinked.stamp(in:changed)
        let next=try relinked.plan(in:changed,input:other.defaults)
        let updated=try Compiler(workspace:changed,schema:schema).compile(next.program)
        try check(abs(updated[2].positionMM[2]-120.89)<0.001,"new calibration after rebind")
        changed.updatePlate(tableID:9,number:2){ plate in
            var material=plate.object("Material");material["Name"]="Replacement";plate["Material"]=material
        }
        try reject("stale consumable"){ _=try relinked.plan(in:changed,input:other.defaults) }
        try strip.validate(in:changed,input:strip.defaults)
        for column in [0,13] {
            var bad=strip;bad.column=column
            try reject("source column"){ _=try bad.plan(in:w,input:strip.defaults) }
        }
        for target in [0,1,3,8,99] {
            var bad=strip;bad.target=target
            try reject("missing, duplicate or incompatible target"){ try bad.validate(in:w,input:bad.defaults,checkStamp:false) }
        }
        for bad in [QuickInput(volume:"0"),QuickInput(volume:"16.667"),QuickInput(volume:"1.0001"),QuickInput(volume:"nan"),
                    QuickInput(cycles:"1.5"),QuickInput(cycles:"256"),QuickInput(lift:"-0.1"),QuickInput(wait:"65.536")] {
            try reject("input bounds"){ _=try strip.plan(in:w,input:bad) }
        }
        try reject("mix needs repetitions"){ _=try mix.plan(in:w,input:QuickInput(cycles:"0")) }
        try reject("lift beyond Z"){ try strip.plan(in:w,input:QuickInput(lift:"900")).check(compiler) }
        try reject("missing deck"){ var bad=strip;bad.tableID = -1;_=try bad.plan(in:w,input:bad.defaults) }
        try reject("unsupported head"){ var bad=strip;bad.tableID=12;_=try bad.plan(in:w,input:bad.defaults) }

        other.name="Temporary fixture";other.note="Independent settings";other.id=UUID()
        try catalog.save(other,to:file)
        var loaded=try QuickCatalog.load(file,workspace:w)
        try check(loaded.templates.count==3 && loaded.current==other,"save as and read back")
        other.column=10;try loaded.save(other,to:file)
        let saved=try Data(contentsOf:file)
        try check(try QuickCatalog.load(file,workspace:w).current==other && loaded.templates.count==3,"in-place template update")
        var duplicate=other;duplicate.id=UUID()
        try reject("duplicate name"){ try loaded.save(duplicate,to:file) }
        try check(try Data(contentsOf:file)==saved && loaded.current==other,"failed edit does not change catalog")
        try check(try fingerprint(w.saved)==baseline,"library and settings untouched in memory")
        try check(try Data(contentsOf:source)==original,"workspace untouched on disk")
        print("PASS \(checks) quick recipe checks · \(fixture ? "fixture":"bundled") · \(w.programs.count) library programs")
    }
}
