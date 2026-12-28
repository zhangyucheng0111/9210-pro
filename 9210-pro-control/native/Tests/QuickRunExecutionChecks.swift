import Foundation

@main struct QuickRunExecutionChecks {
    @MainActor static func main() async throws {
        var checks=0
        func check(_ ok:@autoclosure () throws -> Bool,_ message:String) throws {
            guard try ok() else { throw ControlError.invalid("FAILED: "+message) }
            checks+=1
        }
        let args=CommandLine.arguments
        guard let i=args.firstIndex(of:"--workspace"),args.indices.contains(i+1),args.contains("--no-auto-connect"),
              URL(fileURLWithPath:args[i+1]).deletingLastPathComponent().lastPathComponent.hasPrefix("9210-quick-execution."),
              try FileManager.default.contentsOfDirectory(atPath:args[i+1]).isEmpty else {
            throw ControlError.invalid("Requires the empty isolated workspace from test-quick-execution.sh")
        }
        let model=AppModel()
        try check(model.mode=="simulation" && !model.bluetooth.hasStartedBluetooth,"offline simulator")
        let runs=model.dataDirectory.appendingPathComponent("runs")
        let workspaceFile=model.dataDirectory.appendingPathComponent("workspace.json")
        func records() throws -> [JSONObject] {
            guard FileManager.default.fileExists(atPath:runs.path) else { return [] }
            return try FileManager.default.contentsOfDirectory(at:runs,includingPropertiesForKeys:nil)
                .filter { $0.pathExtension=="json" }.map { try jsonObject(Data(contentsOf:$0)) as! JSONObject }
        }
        func idle() async throws {
            for _ in 0..<1000 {
                if !model.manualControlsLocked { return }
                try await Task.sleep(nanoseconds:5_000_000)
            }
            throw ControlError.invalid("Run did not finish")
        }
        func delay(_ seconds:String)->Step {
            var step=Step.blank(7);step.raw["wait_time"]=seconds;return step
        }
        var editor=Program.blank(name:"Editor")
        editor.motionSpeeds=model.workspace.defaultMotionSpeeds
        editor.steps=[delay("0.01"),delay("0.02")]
        model.workspace.programs.append(editor)
        model.select(editor.id);model.selectSteps(Set(editor.steps.map(\.id)))
        model.mutate { $0.name="First edit" }
        model.mutate { $0.name="Second edit" }
        model.undoEdit()
        model.compileSelected()
        try check(model.canUndo && model.canRedo && model.compiled.count==2,"editor baseline")
        let selected=model.selectedSteps,lead=model.selectedStep,compiled=model.compiled.map(\.id)
        let original=try fingerprint(model.workspace.saved(selecting:model.selection))
        try model.flush()
        let bytes=try Data(contentsOf:workspaceFile)
        func checkEditor() throws {
            try check(try fingerprint(model.workspace.saved(selecting:model.selection))==original,"workspace snapshot")
            try check(try Data(contentsOf:workspaceFile)==bytes,"workspace file unchanged")
            try check(model.selection==editor.id && model.selectedStep==lead && model.selectedSteps==selected,"selection")
            try check(model.compiled.map(\.id)==compiled && model.compileError=="editor diagnostic","editor compilation")
            try check(model.canUndo && model.canRedo,"undo/redo history")
        }
        model.compileError="editor diagnostic"
        var quick=Program.blank(name:"Quick")
        quick.motionSpeeds=model.workspace.defaultMotionSpeeds
        quick.steps=[delay("0.05"),Step.blank(5,plate:2)]
        let metadata:JSONObject=["template":"fixture","deck":["target":2],"values":["cycles":3]]
        for invalid in [editor,Program.blank(table:999999),Program.blank()] {
            model.error=nil;model.startQuickRun(invalid,metadata:metadata)
            try check(!model.isRunning && model.error != nil,"reject invalid temporary id, preflight or compile")
        }
        model.error=nil;model.startQuickRun(quick,metadata:["bad":Double.nan])
        try check(!model.isRunning && model.error != nil,"unrecordable metadata")
        try check(try records().isEmpty,"no failed launch record")
        try checkEditor()
        model.error=nil
        let expected=try model.compiler.compile(quick)
        model.startQuickRun(quick,metadata:metadata)
        try check(model.isRunningQuick && !model.isRunningSingleStep && model.runningProgramName==quick.name,"quick scope")
        try check(model.runningProgramID==quick.id && model.runningQuickMetadata?.text("template")=="fixture","running snapshot")
        try check(model.manualControlsLocked && model.programLibraryLocked && !model.viewingRunningProgram,"mutual exclusion")
        model.togglePause()
        model.revealRunningStep();model.runStep(editor.steps[0].id);model.start();model.startQuickRun(quick,metadata:[:]);model.resetDevice()
        try await Task.sleep(nanoseconds:100_000_000)
        try check(model.paused && model.isRunningQuick && model.progress==0 && model.activeCompiled?.id==expected[0].id,"no concurrent run")
        try checkEditor()
        model.togglePause();try await idle()
        try check(model.progress==1 && !model.isRunningQuick && model.runningQuickMetadata==nil && model.activeCompiled==nil,"finished")
        try check(model.quickRunResult?.complete==true,"completed result")
        let saved=try records()
        try check(saved.count==1 && saved[0].text("scope")=="quick" && saved[0].text("state")=="complete","one quick record")
        try check(try fingerprint(saved[0].object("quickRun"))==fingerprint(metadata),"metadata persisted")
        try check(try fingerprint(saved[0].array("compiled"))==fingerprint(expected.map(\.saved)),"execution snapshot persisted")
        try checkEditor()
        model.startQuickRun(quick,metadata:metadata);model.stop();try await idle()
        try check(model.quickRunResult?.complete==false && model.quickRunResult?.message.contains("请核对第") == true,"interrupted result shows a step, not a well count")
        try check(try records().filter { $0.text("state")=="stopped" }.count==1,"stop")
        try checkEditor()
        model.start();model.startQuickRun(quick,metadata:metadata)
        try check(!model.isRunningQuick && model.viewingRunningProgram && model.runningProgramID==editor.id,"ordinary run wins")
        try await idle()
        try check(try records().count==3,"no delayed execution")
        try check(model.error==nil && !model.bluetooth.hasStartedBluetooth,"no errors or device startup")
        print("Quick execution checks passed: \(checks)")
    }
}
