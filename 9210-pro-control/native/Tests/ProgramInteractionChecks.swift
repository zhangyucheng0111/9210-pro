import Foundation

@main struct ProgramInteractionChecks {
    @MainActor static func main() async throws {
        var checks=0
        func check(_ condition:@autoclosure () throws -> Bool,_ label:String) throws {
            guard try condition() else { throw ControlError.invalid("FAILED: "+label) };checks+=1
        }
        guard CommandLine.arguments.contains("--workspace") else { throw ControlError.invalid("An isolated workspace is required") }
        let model=AppModel()
        model.startBluetoothOnLaunch()
        try check(model.mode=="simulation" && !model.bluetooth.hasStartedBluetooth,"isolated interaction harness never starts Bluetooth")
        var tables=model.workspace.tables["WorkTable"] as! [JSONObject]
        let tableA=(tables.map { $0.integer("id") }.max() ?? 0)+1,tableB=tableA+1
        for id in [tableA,tableB] {
            var table=model.workspace.worktable(8);table["id"]=id;table["_macHeadRange"]=20;table["NickName"]="Interaction QA \(id)"
            if id==tableB { var plates=table.array("WorkTablets");plates[1]["XPos"]="180";table["WorkTablets"]=plates }
            tables.append(table)
        }
        model.workspace.tables["WorkTable"]=tables
        func action(_ event:Int,_ dose:String)->Step {
            var s=Step.blank(event,plate:2);s.raw["dose"]=dose;s.raw["compensate"]="0";s.raw["speed"]=2
            s.raw["x_axis"]=0;s.raw["y_axis"]=0;s.raw["auxiliary_functions"]=[] as [JSONObject]
            return s
        }
        func program(_ name:String,_ steps:[Step])->Program {
            var p=Program.blank(name:name,range:20,table:tableA);p.steps=steps;p.motionSpeeds=model.workspace.defaultMotionSpeeds;return p
        }
        let a1=action(3,"5"),a2=action(4,"2"),b1=action(3,"7")
        let pA=program("A",[a1,a2]),pB=program("B",[b1])
        var segmented=action(9,"1.25")
        segmented.raw["start_z"]="50";segmented.raw["end_z"]="51";segmented.raw["segments"]=10
        segmented.raw["z_speed"]=2;segmented.raw["z_acc"]=2;segmented.raw["p_speed"]=2;segmented.raw["p_acc"]=2;segmented.raw["pause_ms"]=40
        let pSegment=program("Segment",[segmented,action(3,"2")])
        let loop=Step(id:UUID().uuidString,raw:["event_type":8,"loop_count":2,"loop_steps":[action(3,"1").raw,action(4,"1").raw]],sourceIndex:0)
        let pLoop=program("Loop",[loop,action(3,"3")])
        model.workspace.programs=[pA,pB,pSegment,pLoop];model.workspace.deletedPrograms=[]
        // The editor's exact combination matters even when both heads have the same range.
        let plateA=PositionSettingsSelection(tableID:tableA,plateNumber:3)
        let plateB=PositionSettingsSelection(tableID:tableB,plateNumber:5)
        model.workspace.rememberPositionSettingsSelection(plateA)
        model.workspace.rememberPositionSettingsSelection(plateB)
        let beforeVisits=try fingerprint(model.workspace.tables)
        model.selection=nil
        try check(model.positionSelectionOnEntry==plateB,"no program falls back to the last position selection")
        let missing=Program.blank(name:"Missing combination",range:20,table:tableB+1)
        let other=Program.blank(name:"Another 20 µL combination",range:20,table:tableB)
        model.workspace.programs.append(contentsOf:[missing,other]);model.select(missing.id)
        try check(model.positionSelectionOnEntry==plateB,"missing program combination falls back to the last valid choice")
        model.select(pA.id)
        try check(model.positionSelectionOnEntry==plateA,"position page follows program A and restores A's own plate")
        model.select(other.id)
        try check(model.positionSelectionOnEntry==plateB,"position page follows another combination even with the same range")
        model.workspace.programs.removeLast(2)
        try check(try fingerprint(model.workspace.tables)==beforeVisits,"visiting positions never writes table settings")
        model.select(pA.id)
        let configuration=try fingerprint(model.workspace.tables)
        let runsDirectory=model.dataDirectory.appendingPathComponent("runs",isDirectory:true)
        let actionsDirectory=model.dataDirectory.appendingPathComponent("manual-actions",isDirectory:true)
        func names(_ directory:URL) throws -> Set<String> {
            guard FileManager.default.fileExists(atPath:directory.path) else { return [] }
            return Set(try FileManager.default.contentsOfDirectory(atPath:directory.path).filter { $0.hasSuffix(".json") })
        }
        func added(_ directory:URL,_ previous:Set<String>) throws -> [JSONObject] {
            try names(directory).subtracting(previous).sorted().map { try jsonObject(Data(contentsOf:directory.appendingPathComponent($0))) as! JSONObject }
        }
        func packets(_ since:Int)->[ConsoleEntry] { Array(model.console.dropFirst(since).filter { $0.kind=="模拟 TX" }) }
        func wait(_ condition:()->Bool,_ label:String) async throws {
            for _ in 0..<1000 { if condition() { return };try await Task.sleep(nanoseconds:5_000_000) }
            throw ControlError.invalid("FAILED: timeout waiting for "+label)
        }
        func idle() async throws { try await wait({ !model.isRunning && !model.manualBusy && !model.isStopping },"idle") }
        func snapshotIs(_ expected:CompiledStep,_ count:Int=1,_ index:Int=0) throws {
            try check(model.isRunning && model.isRunningSingleStep && model.runningStepCount==count && model.currentIndex==index,"single-step runtime state remains attached to its execution snapshot")
            try check(model.activeCompiled?.id==expected.id && model.activeCompiled?.bytes==expected.bytes && (try fingerprint(model.activeCompiled!.step.raw))==fingerprint(expected.step.raw),"active command remains the immutable running action")
        }
        func oneRun(_ before:Set<String>) throws -> JSONObject {
            let records=try added(runsDirectory,before);try check(records.count==1,"exactly one run record is created");return records[0]
        }
        func checkCompiledRecord(_ record:JSONObject,_ expected:[CompiledStep]) throws {
            try check(record.array("compiled").count==expected.count,"run record contains the compiled execution snapshot count")
            for (actual,command) in zip(record.array("compiled"),expected) {
                try check(try fingerprint(actual)==fingerprint(command.saved),"persisted compiled command equals the captured raw/fields/bytes")
            }
        }
        // An explicit row ID runs that row, irrespective of the selected inspector row.
        model.selectSteps([a1.id])
        let originalProgram=model.program!,expected=try model.compiler.compile(a2,program:originalProgram)
        var beforeRuns=try names(runsDirectory),beforeLog=model.console.count
        model.runStep(a2.id)
        try snapshotIs(expected)
        try check(model.manualControlsLocked && model.programEditingLocked && model.progress==0,"single-step execution protects its source program")
        model.selectSteps([a2.id]);model.setField("dose","8.75");model.setField("speed",3)
        model.setProgramSpeedValue("XSpeed",value:87,acceleration:false)
        model.setProgramTable(tableB)
        model.mutate { $0.name="A edited during execution" }
        try check(try fingerprint(model.program!.saved)==fingerprint(originalProgram.saved),"single-step execution blocks edits to the program and its settings")
        model.compileSelected();try snapshotIs(expected)
        model.select(pB.id);model.selectSteps([b1.id]);model.setField("dose","6.5")
        try check(model.selection==pB.id && model.step?.dose==6.5,"program switching, row selection and editing remain available during a single step")
        try snapshotIs(expected)
        try check(model.progress==0,"editor changes never clear or advance running progress")
        model.runStep(b1.id);model.start();model.resetDevice()
        try check(!model.manualBusy && !model.isResetting,"busy single-step execution rejects reset and additional action starts")
        try await idle()
        let first=try oneRun(beforeRuns)
        try check(first.text("scope")=="step" && first.text("state")=="complete" && first.integer("completed")==1,"explicit row completes as a one-action run")
        try check(packets(beforeLog).map(\.message)==[expected.bytes!.hex],"only the explicit unselected row's original bytes execute")
        try checkCompiledRecord(first,[expected])
        try check(first.object("program").text("id")==pA.id && first.object("program").integer("worktableID")==tableA && first.text("configurationSHA256")==configuration,"run metadata retains the original program/table/configuration")
        try check(model.progress==1 && !model.isRunningSingleStep,"completed run releases its execution scope and reports full progress")

        // The next run compiles from the newly edited state.
        model.select(pA.id);model.selectSteps([a2.id])
        model.setField("dose","8.75");model.setProgramTable(tableB);model.selectStep(a1.id)
        let editedCommand=try model.compiler.compile(model.program!.steps[1],program:model.program!)
        try check(editedCommand.bytes != expected.bytes,"next command differs after table, dose and speed edits")
        beforeRuns=try names(runsDirectory);beforeLog=model.console.count
        model.runStep(a2.id);model.selectSteps([a1.id]);try snapshotIs(editedCommand)
        try await idle()
        let second=try oneRun(beforeRuns)
        try checkCompiledRecord(second,[editedCommand])
        try check(packets(beforeLog).map(\.message)==[editedCommand.bytes!.hex],"next explicit-row run uses the edited parameters")

        // Invalid or empty IDs never fall back to whichever row is currently selected.
        beforeRuns=try names(runsDirectory);beforeLog=model.console.count
        model.selectSteps([a1.id]);model.runStep("");model.runStep("missing-row");model.runStep(b1.id)
        try await Task.sleep(nanoseconds:30_000_000)
        try check(!model.isRunning && packets(beforeLog).isEmpty && (try names(runsDirectory))==beforeRuns,"invalid, empty and foreign row IDs create no run or packet")

        // Reset allows editing but holds the same exclusive execution slot.
        model.error=nil;model.select(pA.id);model.selectSteps([a1.id])
        beforeRuns=try names(runsDirectory);beforeLog=model.console.count
        model.resetDevice()
        try check(model.isResetting && model.manualBusy && model.manualControlsLocked && !model.programEditingLocked,"reset distinguishes editable program state from the execution lock")
        try check(model.resetCompletionID==nil,"reset never reports completion while still running")
        model.selectSteps([a2.id]);model.setField("dose","4.75");model.setProgramSpeedValue("ZSpeed",value:66,acceleration:false)
        model.setProgramTable(tableA);model.mutate { $0.name="A edited during reset" }
        try check(model.selectedStep==a2.id && model.step?.dose==4.75 && model.program!.motionSpeeds["ZSpeed"]?.speed==66 && model.program!.worktableID==tableA && model.program!.name=="A edited during reset","reset permits selection, dose, program speed, table and mutation")
        model.select(pB.id);model.selectSteps([b1.id]);model.setField("dose","9.25")
        try check(model.selection==pB.id && model.step?.dose==9.25,"reset permits switching programs and editing their rows")
        model.runStep(b1.id);model.start();model.resetDevice()
        try await idle()
        try check(packets(beforeLog).count==1 && (try Wire.decode(Data(hex:packets(beforeLog)[0].message))).code==0x0101 && (try names(runsDirectory))==beforeRuns,"reset rejects duplicate reset/single-step/full-run requests and emits only reset")
        try check(!model.isResetting && !model.manualControlsLocked && model.simulatedPositions==[0,0,0,0],"reset releases locks after simulated zeroing")
        let firstCompletion=model.resetCompletionID
        try check(firstCompletion != nil,"successful reset reports completion after releasing the execution lock")
        try await Task.sleep(nanoseconds:2_400_000_000)
        model.resetDevice()
        try check(model.resetCompletionID==nil,"a new reset clears the previous completion immediately")
        try await idle()
        let secondCompletion=model.resetCompletionID
        try check(secondCompletion != nil && secondCompletion != firstCompletion,"repeated successful reset creates a fresh completion")
        try await Task.sleep(nanoseconds:800_000_000)
        try check(model.resetCompletionID==secondCompletion,"the old dismissal timer cannot hide the new completion")
        try await Task.sleep(nanoseconds:2_400_000_000)
        try check(model.resetCompletionID==nil,"completion automatically disappears after three seconds")
        model.resetDevice();model.stop();try await idle()
        try check(model.resetCompletionID==nil && model.manualStatus=="模拟复位已停止","reset cancelled before dispatch does not report success")
        beforeLog=model.console.count;model.resetDevice()
        try await wait({ !packets(beforeLog).isEmpty },"reset packet before stop")
        model.stop();try await idle()
        try check(model.resetCompletionID==nil && model.manualStatus=="模拟复位已停止","reset cancelled after dispatch does not report success")
        model.resetDevice();try await idle()
        try check(model.resetCompletionID != nil,"successful reset still reports completion after cancelled resets")

        // Whole-program execution retains its editing lock and frozen progress counts.
        model.select(pA.id);model.selectSteps([a1.id])
        let fullProgram=model.program!,fullCommands=try model.compiler.compile(fullProgram),fullHash=try fingerprint(fullProgram.saved)
        beforeRuns=try names(runsDirectory);beforeLog=model.console.count
        model.start()
        try check(model.resetCompletionID==nil,"starting another action removes the previous completion")
        try check(model.isRunning && !model.isRunningSingleStep && model.programEditingLocked && model.runningStepCount==2,"whole-program execution retains the editing lock and snapshot size")
        model.selectSteps([a2.id]);model.setField("dose","12");model.setProgramTable(tableB);model.setProgramSpeedValue("XSpeed",value:99,acceleration:false)
        model.mutate { $0.name="forbidden" };model.deleteStep();model.duplicateStep();model.addStep(3)
        model.reorderSteps(ids:[a2.id],to:0);model.undoEdit();model.pasteSteps([b1])
        try check(model.selectedSteps==[a2.id] && (try fingerprint(model.program!.saved))==fullHash,"inspect another step without modifying the executing program")
        model.togglePause();model.select(pB.id);model.runStep(b1.id);model.start();model.resetDevice()
        try check(model.paused && !model.programEditingLocked && model.manualControlsLocked && !model.manualBusy && model.runningProgramID==pA.id,"switching preserves execution identity and pause state")
        model.deletePrograms([pA.id,pB.id]);model.setField("dose","8");model.duplicateStep()
        try check(model.program!.steps.count==2 && model.step?.dose==8,"can edit and duplicate steps in another program")
        model.deleteStep();model.undoEdit()
        try check(model.program!.steps.count==2,"can undo deletion in the other program")
        model.redoEdit()
        try check(model.program!.steps.count==1 && model.step?.dose==8,"can redo deletion in the other program")
        model.revealRunningStep()
        try check(model.selection==pA.id && model.selectedStep==a1.id && model.programEditingLocked && !model.canUndo && (try fingerprint(model.program!.saved))==fullHash,"return to running step with program intact and locked")
        model.togglePause()
        model.select(pB.id)
        try await wait({ model.currentIndex==1 },"second full-program action")
        try check(model.selection==pB.id && model.selectedStep==b1.id && model.step?.dose==8,"progress leaves the other editor in place")
        try check(model.runningStepCount==2 && model.activeCompiled?.id==fullCommands[1].id && abs(model.progress-0.5)<0.000001,"full run current index, active action, count and progress follow the runtime snapshot")
        try await idle()
        let fullRecord=try oneRun(beforeRuns);try checkCompiledRecord(fullRecord,fullCommands)
        try check(packets(beforeLog).map(\.message)==fullCommands.map { $0.bytes!.hex } && fullRecord.text("scope")=="program" && fullRecord.integer("completed")==2,"whole program executes only its frozen command sequence")

        // A loop row is one explicit selection but expands to its own execution count.
        model.select(pLoop.id);model.selectSteps([pLoop.steps[1].id])
        var loopProgram=model.program!;loopProgram.steps=[loop]
        let loopCommands=try model.compiler.compile(loopProgram)
        beforeRuns=try names(runsDirectory);beforeLog=model.console.count
        model.runStep(loop.id)
        try snapshotIs(loopCommands[0],4)
        model.mutate { $0.steps[0].raw["loop_count"]=3 }
        model.selectSteps([pLoop.steps[1].id]);model.compileSelected()
        try snapshotIs(loopCommands[0],4)
        try await wait({ model.currentIndex==1 },"second loop action")
        try check(model.runningStepCount==4 && model.activeCompiled?.id==loopCommands[1].id && abs(model.progress-0.25)<0.000001,"loop progress uses the captured four-action expansion")
        try await idle()
        let loopRecord=try oneRun(beforeRuns);try checkCompiledRecord(loopRecord,loopCommands)
        try check(packets(beforeLog).map(\.message)==loopCommands.map { $0.bytes!.hex } && loopRecord.integer("completed")==4,"editing loop count does not change the in-flight expansion")

        // Stopping a single step does not start another row or mark it complete.
        model.select(pA.id);beforeRuns=try names(runsDirectory);beforeLog=model.console.count
        model.runStep(a1.id)
        try await wait({ !packets(beforeLog).isEmpty },"single-step packet before stop")
        model.stop();model.runStep(a2.id);model.start();model.resetDevice()
        try await idle()
        let stopped=try oneRun(beforeRuns)
        try check(stopped.text("state")=="stopped" && stopped.integer("completed")==0 && packets(beforeLog).count==1,"single-step stop prevents retries, reentry and false completion")
        try check(!model.isRunningSingleStep && !model.isResetting && !model.manualControlsLocked,"single-step stop releases every execution flag")

        // Segmented single-step execution and child records use the captured compiler/configuration.
        model.select(pSegment.id)
        let segmentProgram=model.program!,segmentCommand=try model.compiler.compile(segmented,program:segmentProgram)
        let previousActions=try names(actionsDirectory)
        beforeRuns=try names(runsDirectory);beforeLog=model.console.count
        model.runStep(segmented.id)
        try snapshotIs(segmentCommand)
        model.selectSteps([segmented.id]);model.setField("dose","3.75");model.setField("segments",4);model.setField("p_speed",5)
        model.setProgramTable(tableB);model.setProgramSpeedValue("XSpeed",value:79,acceleration:false)
        model.select(pB.id);model.selectSteps([b1.id]);model.setField("dose","8.5")
        model.updateSettings { $0.tables["Curve"]=[] as [JSONObject] }
        try check(try fingerprint(model.workspace.tables)==configuration,"global parameter tables remain execution-locked during editable single-step execution")
        try snapshotIs(segmentCommand)
        try await idle()
        let parent=try oneRun(beforeRuns),children=try added(actionsDirectory,previousActions)
        try check(children.count==1 && children[0].text("kind")=="segmented-aspiration" && children[0].text("state")=="complete","segmented row creates one completed child action")
        let child=children[0],plan=child.object("plan")
        try check(plan.number("volumeUL")==1.25 && plan.integer("segmentCount")==10 && plan.integer("pSpeed")==2 && plan.integer("range")==20,"segmented plan retains original dose, segment count, speed and range")
        try check(plan.integer("pDelta")==segmentCommand.fields["imbibingDosage"] && child.text("configurationSHA256")==configuration && (try fingerprint(child.object("tables")))==configuration,"segmented child retains the captured calibration and configuration")
        try check(parent.array("responses").first?.text("segmentedActionID")==child.text("id") && parent.text("configurationSHA256")==configuration,"parent run references the snapshot-consistent child record")
        try checkCompiledRecord(parent,[segmentCommand])
        try check(packets(beforeLog).map(\.message)==child.array("writes").map { $0.text("hex") },"segmented simulation packets exactly match recorded planned writes")
        try check(model.workspace.programs.first { $0.id==pSegment.id }!.steps[0].dose==1.25 && model.workspace.programs.first { $0.id==pSegment.id }!.steps[0].raw.integer("segments")==10,"segmented single step stays read-only")
        try check(!model.bluetooth.hasStartedBluetooth && !model.console.contains { ["TX","BLE TX"].contains($0.kind) },"all interaction regressions remain offline without hardware transmission")
        let originalPrograms=try fingerprint(model.workspace.programs.map(\.saved))
        let folder=model.createProgramFolder("  20 µL  ")!
        try check(model.workspace.programFolders.first?.name=="20 µL" && model.createProgramFolder("20 µl")==nil,"folder names normalize and duplicates are rejected")
        model.error=nil
        model.select(pB.id);let selectedStep=model.selectedStep
        try check(model.moveProgram(pB.id,toFolder:folder) && !model.moveProgram(pA.id,toFolder:"unknown") && model.selection==pB.id && model.selectedStep==selectedStep,"moving changes only valid organization and preserves selection")
        try check(try fingerprint(model.workspace.programs.map(\.saved))==originalPrograms,"folder organization is separate from program data")
        try check(model.renameProgramFolder(folder,to:"Group 20"),"rename keeps stable folder ID")
        var exported=try Workspace.restore(model.workspace.saved)
        try check(exported.programFolderAssignments[pB.id]==folder && exported.programFolders.first?.name=="Group 20","export/import round trips assignment and folder name")
        var broken=model.workspace.saved;broken["programFolderAssignments"]=[pB.id:"missing", "missing":folder, pA.id:folder]
        let sanitized=try Workspace.restore(broken)
        try check(sanitized.programFolderAssignments==[pA.id:folder] && sanitized.programs.count==model.workspace.programs.count,"invalid folder links leave their programs visible at root")
        exported.removeProgramFolder(folder)
        try check(exported.programFolderAssignments.isEmpty && (try fingerprint(exported.programs.map(\.saved)))==originalPrograms,"removing a folder returns its intact programs to root")
        model.duplicatePrograms([pB.id]);let duplicate=model.selection!
        try check(model.workspace.programFolderAssignments[duplicate]==folder,"copy stays in source folder")
        let archivedCount=model.workspace.deletedPrograms.count
        model.select(pB.id);model.deletePrograms([duplicate],archive:false)
        try check(model.selection==pB.id && !model.workspace.programs.contains { $0.id==duplicate } && model.workspace.programFolderAssignments[duplicate]==nil && model.workspace.deletedPrograms.count==archivedCount,"deleting an explicit row leaves other selection unchanged and creates no archive")
        // Sidebar drop commands operate on explicit IDs and preserve both content and per-folder order.
        func order(in folder:String?,workspace:Workspace)->[String] {
            workspace.programs.filter { workspace.programFolderAssignments[$0.id]==folder }.map(\.id)
        }
        let bodies=try fingerprint(model.workspace.programs.sorted { $0.id<$1.id }.map(\.saved))
        let dragFolder=model.createProgramFolder("Drag QA")!
        try check(model.arrangePrograms([pLoop.id,pA.id],at:.before(pSegment.id)) && order(in:nil,workspace:model.workspace)==[pLoop.id,pA.id,pSegment.id],"root drop inserts the dragged rows in display order")
        try check(model.arrangePrograms([pLoop.id,pA.id],at:.end(folder)) && order(in:folder,workspace:model.workspace)==[pB.id,pLoop.id,pA.id],"dropping on a folder appends the entire batch")
        try check(model.arrangePrograms([pA.id],at:.before(pB.id)) && order(in:folder,workspace:model.workspace)==[pA.id,pB.id,pLoop.id],"reorder within a folder")
        try check(model.arrangePrograms([pA.id,pSegment.id],at:.end(dragFolder)) && order(in:dragFolder,workspace:model.workspace)==[pA.id,pSegment.id] && order(in:folder,workspace:model.workspace)==[pB.id,pLoop.id],"moving a selection spanning root and a folder is atomic and stable")
        try check(model.arrangePrograms([pLoop.id],at:.after(pA.id)) && order(in:dragFolder,workspace:model.workspace)==[pA.id,pLoop.id,pSegment.id],"insertion after another folder's program adopts its folder")
        try check(model.arrangePrograms([pLoop.id,pSegment.id],at:.end(nil)) && order(in:nil,workspace:model.workspace)==[pLoop.id,pSegment.id],"dropping below the rows moves the batch to root")
        try check(!model.arrangePrograms([pLoop.id,pSegment.id],at:.end(nil)) && !model.arrangePrograms([pLoop.id,pSegment.id],at:.before(pLoop.id)),"drops onto the moving block and unchanged order are no-ops")
        try check(!model.arrangePrograms([pA.id,"missing"],at:.end(nil)) && !model.arrangePrograms([pB.id],at:.end("missing")) && !model.arrangePrograms([pA.id,pA.id],at:.end(nil)) && order(in:dragFolder,workspace:model.workspace)==[pA.id],"stale, missing and duplicate IDs cannot partially move a batch")
        try check(model.selection==pB.id && model.selectedStep==selectedStep && (try fingerprint(model.workspace.programs.sorted { $0.id<$1.id }.map(\.saved)))==bodies,"sidebar drops preserve the editor selection and every program body")
        let emptyFolder=model.createProgramFolder("Empty QA")!
        let assignments=model.workspace.programFolderAssignments
        let programOrder=model.workspace.programs.map(\.id)
        try check(model.reorderProgramFolder(emptyFolder,relativeTo:folder,after:false) && model.workspace.programFolders.map(\.id)==[emptyFolder,folder,dragFolder],"drag an empty folder before an earlier folder")
        try check(model.reorderProgramFolder(folder,relativeTo:dragFolder,after:true) && model.workspace.programFolders.map(\.id)==[emptyFolder,dragFolder,folder],"drag an occupied folder after another group")
        try check(model.reorderProgramFolder(emptyFolder,relativeTo:folder,after:true),"move a folder to the end of the folder section")
        let folderOrder=[dragFolder,folder,emptyFolder]
        try check(!model.reorderProgramFolder(folder,relativeTo:dragFolder,after:true) && !model.reorderProgramFolder(folder,relativeTo:folder,after:true) && !model.reorderProgramFolder(folder,relativeTo:"missing",after:false) && model.workspace.programFolders.map(\.id)==folderOrder,"no-op and invalid folder drops keep the order")
        try check(model.workspace.programFolderAssignments==assignments && model.workspace.programs.map(\.id)==programOrder && model.selection==pB.id,"folder reorder preserves membership, program order and selection")
        model.start()
        try check(!model.arrangePrograms([pA.id],at:.end(nil)) && !model.reorderProgramFolder(folder,relativeTo:dragFolder,after:false),"whole-program execution locks program and folder drag edits")
        try check(!model.moveProgramFolder(folder,toParent:dragFolder) && model.createProgramFolder("Locked",including:[folder])==nil,"execution locks parent and child edits")
        model.stop();try await idle()
        try model.flush()
        let reopened=AppModel()
        try check(order(in:nil,workspace:reopened.workspace)==[pLoop.id,pSegment.id] && order(in:dragFolder,workspace:reopened.workspace)==[pA.id],"root order, folder order and moved membership survive reopening")
        try check(reopened.workspace.programFolders.map(\.id)==folderOrder && reopened.workspace.programFolderAssignments[pB.id]==folder && reopened.workspace.programFolders.first(where:{ $0.id==folder })?.name=="Group 20","folder order, names and memberships survive workspace reload")
        let projects=model.createProgramFolder("Projects",including:[dragFolder,folder])!
        try check(model.workspace.programFolderAssignments==assignments && model.workspace.programIDs(inFolder:projects)==[pA.id,pB.id],"batch grouping keeps assignments and collects all programs")
        try model.flush()
        let grouped=AppModel()
        try check(grouped.workspace.programFolders==model.workspace.programFolders && grouped.selection==pB.id,"group and selection survive reopening")
        model.removeProgramFolder(projects)
        try check(model.workspace.programFolders==reopened.workspace.programFolders && model.workspace.programFolderAssignments==assignments,"ungrouping retains both programs and their original folders")
        // Local requests validate against a copy, serialize through the same
        // autosave writer and never dispatch to the instrument.
        var source=program("CLI fixture",[action(3,"5")])
        source.steps[0].raw["remark"]="original"
        reopened.workspace.programs.append(source)
        try check(reopened.workspace.moveProgram(source.id,toFolder:folder),"CLI fixture assigned to a folder")
        reopened.select(source.id)
        try reopened.flush()
        let url=reopened.dataDirectory.appendingPathComponent("workspace.json")
        let baseline=try Data(contentsOf:url)
        let initial=try reopened.workspace.exportPrograms([source.id])
        var revised=reopened.workspace
        revised.programs[revised.programs.count-1].steps[0].raw["remark"]="revised"
        let changed=try revised.exportPrograms([source.id])
        func reject(_ request:ProgramRequest,_ label:String) throws {
            let before=try Data(contentsOf:url),modelBefore=try fingerprint(reopened.workspace.saved)
            var failed=false
            do { _=try reopened.receivePrograms(request) } catch { failed=true }
            try check(failed && (try Data(contentsOf:url))==before && (try fingerprint(reopened.workspace.saved))==modelBefore,label)
        }
        let preview=try reopened.receivePrograms(ProgramRequest(operation:.check,archive:changed))
        try check(preview.array("programs").first?.integer("actions")==1 && (try Data(contentsOf:url))==baseline,"CLI preview never writes")
        try reject(ProgramRequest(operation:.import,archive:Data("{}".utf8)),"malformed import is atomic")
        try reject(ProgramRequest(operation:.import,archive:initial,deadline:.distantPast),"expired request never applies")
        reopened.isRunning=true
        reopened.paused=true
        try reject(ProgramRequest(operation:.import,archive:initial),"paused run blocks import")
        reopened.paused=false
        reopened.isRunning=false
        var invalid=revised
        invalid.programs[invalid.programs.count-1].steps[0].raw["plate_number"]=99
        try reject(ProgramRequest(operation:.import,archive:invalid.exportPrograms([source.id,pB.id])),"invalid step blocks entire batch")
        let update=ProgramRequest(operation:.updateSteps,archive:changed,original:initial)
        let updated=try reopened.receivePrograms(update)
        let backupURL=reopened.dataDirectory.appendingPathComponent(updated.text("backup"))
        try check(try fingerprint(jsonObject(Data(contentsOf:backupURL)))==fingerprint(jsonObject(baseline)),"backup precedes step update")
        try check(reopened.program?.id==source.id && reopened.step?.id==source.steps[0].id && reopened.step?.raw.text("remark")=="revised","updates preserve program and row IDs")
        try reject(update,"stale base cannot overwrite newer work")
        let appended=try reopened.receivePrograms(ProgramRequest(operation:.import,archive:initial))
        let addedID=appended.array("programs").first?.text("id")
        try check(addedID != source.id && addedID==reopened.selection && reopened.workspace.programFolderAssignments[addedID ?? ""]==folder,"import appends and keeps folder")
        let persisted=AppModel()
        try check(persisted.program?.id==addedID && persisted.workspace.programs.count==revised.programs.count+1 && !persisted.bluetooth.hasStartedBluetooth,"success is durable without Bluetooth")
        print("PASS \(checks) program interaction checks, frozen execution snapshots, program locks and isolated editing")
    }
}
