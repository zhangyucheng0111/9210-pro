import Foundation

@main struct DeferredBlowoutChecks {
    @MainActor static func main() async throws {
        let model=AppModel()
        var program=Program.blank(name:"吹样试用",table:8)
        let compiler=model.compiler
        let regular=try compiler.compile(step(4),program:program)
        let zeros=try compiler.compile(step(4,lift:"0",wait:"0"),program:program)
        precondition(regular.bytes==zeros.bytes && zeros.deferredBlowout==nil)

        let waitOnly=try compiler.compile(step(4,wait:"0.7"),program:program)
        precondition(waitOnly.deferredBlowout?.waitMS==700)
        precondition(waitOnly.fields["zTrappingPos"]==waitOnly.fields["zBottleBottomPos"])
        let nativeMix=try compiler.compile(step(5,wait:"0.7"),program:program)
        precondition(nativeMix.deferredBlowout==nil && nativeMix.fields["mixWellEmptyTime"]==700)
        precondition((nativeMix.fields["blowSampleDosage"] ?? 0)>0)

        for event in [4,5] {
            let compiled=try compiler.compile(step(event,lift:"3",wait:"0.7"),program:program)
            let plan=try require(compiled.deferredBlowout)
            let primary=try require(compiled.bytes)
            let frame=try Wire.decode(plan.blow)
            let finalKey=event==4 ? "zTrappingPos" : "mixWellCompletedImbibingZPos"
            let holdZ=try compiler.axis(compiled.positionMM[2]-3,"z",javaFloatProduct:false)
            precondition(compiled.fields["blowSampleDosage"]==0)
            precondition(compiled.fields[finalKey]==holdZ && plan.holdXYZ[2]==holdZ && plan.finalZ<holdZ)
            precondition(frame.code==4 && Wire.u32(frame.payload,0x3e-0x1a)==0)
            precondition(Wire.u32(frame.payload,0x46-0x1a)==UInt32(plan.blowSteps))
            precondition(Wire.u32(frame.payload,0x2b-0x1a)==UInt32(holdZ))
            let regular=try compiler.compile(step(event),program:program)
            let blowSpeed=try require(regular.fields["blowSampleSpeed"])
            precondition(frame.payload[0x4b-0x1a]==UInt8(blowSpeed))
            try await checkExecution(plan,primary:primary)
            let output=model.dataDirectory.appendingPathComponent("firmware-fixture-\(event).json")
            try jsonData(["primary":primary.hex,"hold":plan.holdXYZ,"finalZ":plan.finalZ,
                          "prepare":plan.prepare.hex,"blow":plan.blow.hex,"blowSteps":plan.blowSteps]).write(to:output)
        }
        let liftOnly=try compiler.compile(step(5,lift:"3"),program:program)
        precondition(liftOnly.deferredBlowout?.waitMS==0)
        for invalid in [step(4,lift:"900"),step(4,wait:"70"),step(5,lift:"0.000001")] {
            do {
                _=try compiler.compile(invalid,program:program)
                preconditionFailure("Compiled invalid blowout timing")
            } catch ControlError.invalid(_) {}
        }

        program.steps=[step(4,lift:"3",wait:"0.05"),step(5,wait:"0.05"),step(5,lift:"3",wait:"0.05")]
        model.workspace.programs.append(program)
        model.selection=program.id
        model.selectStep(program.steps[0].id)
        model.start()
        while model.isRunning { try await Task.sleep(nanoseconds:30_000_000) }
        precondition(model.phase=="已完成" && model.progress==1)
        let run=try record(in:model.dataDirectory.appendingPathComponent("runs"))
        let responses=run.array("responses")
        precondition(responses.count==2 && responses.allSatisfy { $0.array("phases").count==3 })

        model.setManualTable(8)
        model.setManualLiquidRaw(4,raw:step(4,lift:"3",wait:"0.05").raw)
        model.executeManualLiquid(4)
        while model.manualBusy { try await Task.sleep(nanoseconds:30_000_000) }
        let manual=try record(in:model.dataDirectory.appendingPathComponent("manual-actions"))
        precondition(manual.text("state")=="complete" && manual.object("response").array("phases").count==3)
        print("Compiler, sequencer, whole-program simulation and manual simulation passed")
        try checkEditorDefaults(model)
    }

    @MainActor static func checkEditorDefaults(_ model:AppModel) throws {
        precondition(Step.defaultAuxiliaryDose(4,range:20)=="1")
        precondition(Step.defaultAuxiliaryDose(4,range:1000)=="50")
        precondition(Step.defaultAuxiliaryDose(1,range:1000)=="1")
        var aspirate=Step.blank(3,plate:3)
        aspirate.raw["dose"]="12.50"
        aspirate.raw["auxiliary_functions"]=[["id":1,"mDose":"2"]]
        var program=Program.blank(table:8)
        program.steps=[aspirate,Step.blank(7)]
        model.workspace.programs.append(program)
        model.select(program.id)
        model.addStep(4)
        let inserted=try require(model.step)
        precondition(model.program?.steps[1].id==inserted.id && inserted.raw.text("dose")=="12.50")
        precondition(inserted.raw.array("auxiliary_functions").isEmpty && inserted.plate==3)
        model.undoEdit()
        precondition(model.program?.steps.count==2)
        model.redoEdit()
        precondition(model.program?.steps[1].raw.text("dose")=="12.50")
        model.selectStep(nil)
        model.addStep(4)
        precondition(model.step?.dose==1)
        for invalid in ["","-","0","21","nan"] {
            aspirate.raw["dose"]=invalid
            precondition(Step.newAction(4,after:aspirate,range:20).dose==1)
        }
        var segmented=Step.blank(9)
        segmented.raw["dose"]=375.25
        precondition(Step.newAction(4,after:segmented,range:1000).dose==375.25)
        precondition(Step.newAction(5,after:segmented,range:1000).dose==1)

        let other=try require(model.manualControlTables.first { $0.integer("id") != 8 }?.integer("id"))
        try model.workspace.setTableHeadRange(other,range:1000)
        let original=ManualLiquidDraft(raw:model.manualLiquidRaw(4))
        let speeds=model.manualMotionSpeeds
        model.setProgramTable(other)
        model.matchManualTableToProgram()
        precondition(model.programHeadRange==1000 && model.manualControls.tableID==other)
        model.setManualTable(8)
        precondition(model.program?.worktableID==other && ManualLiquidDraft(raw:model.manualLiquidRaw(4))==original)
        model.matchManualTableToProgram()
        precondition(model.manualControls.tableID==other && model.manualMotionSpeeds==speeds)
        model.selection=nil
        model.matchManualTableToProgram()
        precondition(model.manualControls.tableID==other)
        print("Editor defaults, insertion, undo/redo and manual table switching passed")
    }

    static func step(_ event:Int,lift:String?=nil,wait:String?=nil)->Step {
        var step=Step.blank(event,plate:2)
        step.raw["dose"]="5"
        var blowout:JSONObject=["id":4,"mDose":"1"]
        blowout[DeferredBlowout.liftKey]=lift
        blowout[DeferredBlowout.waitKey]=wait
        step.raw["auxiliary_functions"]=[blowout,["id":5,"mDose":"1"]]
        return step
    }

    @MainActor static func checkExecution(_ plan:DeferredBlowout,primary:Data) async throws {
        let held=plan.holdXYZ.map(Int32.init)+[278784]
        let final=[held[0],held[1],Int32(plan.finalZ),held[3]]
        var positions=[held,held,final],order:[String]=[]
        _=try await plan.execute(primary:primary,timeout:90,readPositions:{
            order.append("read")
            return positions.removeFirst()
        },send:{ _,bytes,_ in
            order.append(bytes==primary ? "primary" : bytes==plan.prepare ? "prepare" : "blow")
            return [:]
        },wait:{ milliseconds in
            precondition(milliseconds==700)
            order.append("wait")
        })
        precondition(order==["primary","read","prepare","read","wait","blow","read"])

        var sent:[Data]=[]
        do {
            _=try await plan.execute(primary:primary,timeout:90,readPositions:nil,send:{ _,bytes,_ in
                sent.append(bytes)
                return [:]
            },wait:{ _ in throw CancellationError() })
            preconditionFailure("Sent blowout after cancellation")
        } catch is CancellationError {
            precondition(sent==[primary,plan.prepare])
        }
        sent=[]
        do {
            _=try await plan.execute(primary:primary,timeout:90,readPositions:{ [held[0],held[1],held[2]+300,held[3]] },send:{ _,bytes,_ in
                sent.append(bytes)
                return [:]
            },wait:{ _ in preconditionFailure("Waited before reaching target") })
            preconditionFailure("Accepted a mismatched Z position")
        } catch ControlError.invalid(_) {
            precondition(sent==[primary])
        }
    }

    static func require<Value>(_ value:Value?) throws -> Value {
        guard let value else { throw ControlError.invalid("Missing test value") }
        return value
    }

    static func record(in directory:URL) throws -> JSONObject {
        let files=try FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil)
        let file=try require(files.first)
        return try require(jsonObject(Data(contentsOf:file)) as? JSONObject)
    }
}
