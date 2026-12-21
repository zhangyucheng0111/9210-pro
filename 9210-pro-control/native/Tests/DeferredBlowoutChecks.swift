import Foundation

@main struct DeferredBlowoutChecks {
    @MainActor static func main() async throws {
        precondition(CommandLine.arguments.contains("--workspace"))
        let model=AppModel()
        precondition(!model.bluetooth.hasStartedBluetooth && model.mode=="simulation")
        var program=Program.blank(name:"吹样试用",table:8)
        let compiler=model.compiler
        try checkSpeedEncoding(compiler)
        try checkLiftContinuity(compiler)
        let regular=try compiler.compile(step(4),program:program)
        let zeros=try compiler.compile(step(4,lift:"0",wait:"0"),program:program)
        precondition(regular.bytes==zeros.bytes && zeros.deferredBlowout==nil)

        let waitOnly=try compiler.compile(step(4,wait:"0.7"),program:program)
        precondition(waitOnly.deferredBlowout?.waitMS==700)
        precondition(waitOnly.fields["zTrappingPos"]==waitOnly.fields["zBottleBottomPos"])
        let waitMix=try compiler.compile(step(5,wait:"0.7"),program:program)
        let waitPlan=try require(waitMix.deferredBlowout)
        precondition(waitPlan.waitMS==700 && waitPlan.holdXYZ==waitPlan.primaryXYZ)
        precondition(waitMix.fields["blowSampleDosage"]==0 && waitPlan.blowSteps>0)
        try await checkExecution(waitPlan,primary:require(waitMix.bytes))
        try await checkTiming(compiler,program:program)

        for event in [4,5] {
            let compiled=try compiler.compile(step(event,lift:"3",wait:"0.7"),program:program)
            let plan=try require(compiled.deferredBlowout)
            let primary=try require(compiled.bytes)
            let frame=try Wire.decode(require(plan.blow))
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
                          "prepare":plan.prepare.hex,"blow":try require(plan.blow).hex,"blowSteps":plan.blowSteps]).write(to:output)
        }
        let liftOnly=try compiler.compile(step(5,lift:"3"),program:program)
        precondition(liftOnly.deferredBlowout?.waitMS==0)
        for invalid in [step(4,lift:"900"),step(4,wait:"70"),step(5,lift:"0.000001"),step(5,wait:"0.0001"),step(4,wait:"1.0005")] {
            do {
                _=try compiler.compile(invalid,program:program)
                preconditionFailure("Compiled invalid blowout timing")
            } catch ControlError.invalid(_) {}
        }

        var pause=Step.blank(7)
        pause.raw["wait_time"]="1.125"
        program.steps=[step(4,lift:"3",wait:"0.05"),step(5,wait:"1"),step(5,lift:"3",wait:"0.05"),pause]
        model.workspace.programs.append(program)
        model.selection=program.id
        model.selectStep(program.steps[0].id)
        model.start()
        while model.isRunning { try await Task.sleep(nanoseconds:30_000_000) }
        precondition(model.phase=="已完成" && model.progress==1)
        let run=try record(in:model.dataDirectory.appendingPathComponent("runs"))
        let responses=run.array("responses")
        precondition(responses.count==4 && responses.prefix(3).allSatisfy { $0.array("phases").count==3 })
        precondition(responses[1].integer("waitMS")==1000 && responses[1].number("actualWaitMS")>=1000)
        let entries=model.console.filter { $0.kind=="计时" }
        precondition(entries.count==8)
        let wallMS=entries[3].time.timeIntervalSince(entries[2].time)*1000
        precondition(wallMS>=999 && wallMS<1200 && abs(wallMS-responses[1].number("actualWaitMS"))<50)
        print("Zero-lift 1 s wall-clock check: \(wallMS) ms")
        let standalone=responses[3].object("timing")
        precondition(standalone.integer("waitMS")==1125 && standalone.number("actualWaitMS")>=1125)
        precondition(standalone.number("actualWaitMS")<1300)

        model.setManualTable(8)
        model.setManualLiquidRaw(5,raw:step(5,wait:"0.05").raw)
        model.executeManualLiquid(5)
        while model.manualBusy { try await Task.sleep(nanoseconds:30_000_000) }
        let manual=try record(in:model.dataDirectory.appendingPathComponent("manual-actions"))
        precondition(manual.text("state")=="complete" && manual.object("response").array("phases").count==3)
        precondition(manual.object("response").number("actualWaitMS")>=50)
        try await checkPauseAndStop(model)
        precondition(!model.bluetooth.hasStartedBluetooth)
        print("Compiler, sequencer, whole-program simulation and manual simulation passed")
        try checkEditorDefaults(model)
        try checkWorkspaceEditing(model)
        try await checkManualLift(model)
    }

    static func checkLiftContinuity(_ compiler:Compiler) throws {
        var workspace=compiler.workspace
        workspace.updatePlate(tableID:8,number:1) { $0["ZGradientPos"]="50" }
        workspace.updatePlate(tableID:8,number:2) { $0["ZGradientPos"]="80" }
        workspace.updatePlate(tableID:8,number:3) { $0["ZGradientPos"]="60" }
        let test=Compiler(workspace:workspace,schema:compiler.schema)
        let loadedZ=try test.axis(50,"z"),mixedZ=try test.axis(80,"z"),otherZ=try test.axis(60,"z")
        let lift:JSONObject=["id":5,"mDose":"1"],front:JSONObject=["id":2,"mDose":"1"]
        var load=Step.blank(1),aspirate=Step.blank(3),mix=Step.blank(5)
        load.raw["auxiliary_functions"]=[lift]
        aspirate.raw["auxiliary_functions"]=[front]
        mix.raw["auxiliary_functions"]=[front,lift]
        var program=Program.blank(table:8)
        program.steps=[load,mix,Step.blank(7),aspirate,aspirate.copied()]
        let commands=try test.compile(program)
        let loadFrame=try Wire.decode(require(commands[0].bytes))
        precondition(StepAuxiliary.ids(for:1)==[5] && loadFrame.code==1)
        precondition(Wire.u32(loadFrame.payload,25)==loadedZ && commands[0].completionLiftZ==loadedZ)
        let plainLoad=try test.compile(Step.blank(1),program:program)
        precondition(plainLoad.completionLiftZ==nil && plainLoad.positionMM==commands[0].positionMM)
        precondition(plainLoad.fields["z1Pos"]==commands[0].fields["z1Pos"] && plainLoad.fields["z2Pos"]==commands[0].fields["z2Pos"])
        var unload=Step.blank(2)
        let plainUnload=try test.compile(unload,program:program)
        unload.raw["auxiliary_functions"]=[lift]
        let liftedUnload=try test.compile(unload,program:program)
        let unloadedZ=try require(liftedUnload.completionLiftZ)
        let unloadFrame=try Wire.decode(require(liftedUnload.bytes))
        precondition(StepAuxiliary.ids(for:2)==[5] && unloadFrame.code==2 && Wire.u32(unloadFrame.payload,19)==unloadedZ)
        precondition(plainUnload.completionLiftZ==nil && plainUnload.fields["z1Pos"]==liftedUnload.fields["z1Pos"])
        for action in [load,unload] {
            precondition(StepSupplement.text(event:action.event,raw:action.raw)=="完成后抬升")
            var duplicate=action
            duplicate.raw["auxiliary_functions"]=[lift,lift]
            do {
                _=try test.compile(duplicate,program:program)
                preconditionFailure("Accepted duplicate tip lift")
            } catch ControlError.invalid(_) {}
        }
        let readback=try commands[0].checkedLiftZ(positions:[0,0,loadedZ+2,0])
        precondition(readback==loadedZ)
        for bad in [[],[0,0,loadedZ+3,0],[0,0,0,0]] {
            do {
                _=try commands[0].checkedLiftZ(positions:bad)
                preconditionFailure("Accepted unconfirmed lift")
            } catch ControlError.invalid(_) {}
        }
        for (index,expected) in [(1,loadedZ),(3,mixedZ),(4,0)] {
            let frame=try Wire.decode(require(commands[index].bytes))
            let single=try test.compile(commands[index].step,program:program)
            let original=try Wire.decode(require(single.bytes))
            precondition(Wire.u32(frame.payload,27)==expected && Wire.u32(original.payload,27)==0)
            precondition(frame.payload.prefix(27)==original.payload.prefix(27) && frame.payload.dropFirst(31)==original.payload.dropFirst(31))
        }
        for event in [4,5] {
            let staged=step(event,lift:"2",wait:"1")
            program.steps=[staged,aspirate]
            _=try program.group(from:1,to:2,count:6)
            let repeated=try test.compile(program)
            precondition(repeated.count==12)
            for index in stride(from:0,to:12,by:2) {
                let plan=try require(repeated[index].deferredBlowout)
                precondition(plan.holdXYZ[2] != mixedZ && plan.finalZ==mixedZ && plan.waitMS==1000)
                precondition(repeated[index+1].fields["frontAirPos"]==mixedZ)
            }
        }
        var other=aspirate
        other.raw["plate_number"]=3
        let capped=try test.compile(other,program:program,previousLiftZ:mixedZ)
        precondition(capped.fields["frontAirPos"]==otherZ)
        other.raw["z_customized_pos"]="60"
        let shallow=try test.compile(other,program:program,previousLiftZ:mixedZ)
        precondition(shallow.fields["frontAirPos"]==nil)
        other.raw["auxiliary_functions"]=[["id":2,"mDose":"0"]]
        let disabled=try test.compile(other,program:program,previousLiftZ:loadedZ)
        precondition(disabled.fields["frontAirPos"]==nil && disabled.fields["frontAirDosage"]==nil)
        workspace.updatePlate(tableID:8,number:1) { $0["ZGradientPos"]="112" }
        do {
            _=try Compiler(workspace:workspace,schema:compiler.schema).compile(load,program:program)
            preconditionFailure("Accepted a pickup without clearance")
        } catch ControlError.invalid(_) {}
        print("Tip lift, readback, air height, deferred final Z, six repeats and fallback checks passed")
    }

    @MainActor static func checkManualLift(_ model:AppModel) async throws {
        model.setManualTable(8)
        model.setManualPlate(event:1,number:1)
        precondition(!model.manualControls.liftAfterLoad && !model.manualControls.liftAfterUnload)
        model.setManualTipLift(event:1,enabled:true)
        let settings=ManualControlSettings.restore(model.manualControls.saved)
        let load=try model.compiler.compileManualTip(event:1,settings:settings)
        let unload=try model.compiler.compileManualTip(event:2,settings:settings)
        let expected=try require(load.completionLiftZ)
        precondition(settings.liftAfterLoad && unload.fields["zUpPos"]==nil)
        var aspirate=Step.blank(3)
        aspirate.raw["auxiliary_functions"]=[["id":2,"mDose":"1"]]
        model.setManualLiquidRaw(3,raw:aspirate.raw)
        model.executeManualTip(1)
        while model.manualBusy { try await Task.sleep(for:.milliseconds(10)) }
        let afterLoad=try model.manualLiquidPreview(3).get()
        precondition(model.simulatedPositions[2]==expected && afterLoad.fields["frontAirPos"]==expected)
        model.executeManualLiquid(3)
        while model.manualBusy { try await Task.sleep(for:.milliseconds(10)) }
        let next=try model.manualLiquidPreview(3).get()
        precondition(model.simulatedPositions[2]==0 && next.fields["frontAirPos"]==nil)
        model.setManualTipLift(event:2,enabled:true)
        let lifted=ManualControlSettings.restore(model.manualControls.saved)
        let liftedUnload=try model.compiler.compileManualTip(event:2,settings:lifted)
        precondition(lifted.liftAfterLoad && lifted.liftAfterUnload && liftedUnload.completionLiftZ != nil)
        model.executeManualTip(2)
        while model.manualBusy { try await Task.sleep(for:.milliseconds(10)) }
        precondition(Int(model.simulatedPositions[2])==liftedUnload.completionLiftZ)
        model.setManualTipLift(event:2,enabled:false)
        precondition(model.manualControls.liftAfterLoad && !model.manualControls.liftAfterUnload)
        model.setManualPlate(event:1,number:2)
        precondition(!model.manualControls.liftAfterLoad && !model.bluetooth.hasStartedBluetooth)
        print("Manual tip lift and air continuity simulation passed")
    }

    @MainActor static func checkTiming(_ compiler:Compiler,program:Program) async throws {
        let clocks=ContinuousClock()
        for requested in [0,1,125,500,1000,1250,2000] {
            let start=clocks.now
            let measured=try await StationTiming.wait(milliseconds:requested)
            let elapsed=start.duration(to:clocks.now)
            precondition(elapsed >= .milliseconds(requested) && measured>=Double(requested))
            precondition(elapsed < .milliseconds(requested+250))
            print("Mac timer \(requested) ms, measured \(measured) ms")
        }
        let manual=ManualControlSettings.defaults(workspace:compiler.workspace,tableID:8)
        for milliseconds in 0...65535 {
            let actual=try StationTiming.milliseconds(Double(milliseconds)/1000,label:"计时")
            precondition(actual==milliseconds)
        }
        var standalone=Step.blank(7)
        standalone.raw["wait_time"]="86400"
        let maximum=try compiler.compile(standalone,program:program)
        precondition(maximum.hostWaitMS==86_400_000 && maximum.bytes==nil)
        for invalid in ["86400.001","-1","nan","0.0006","1.0001"] {
            standalone.raw["wait_time"]=invalid
            do {
                _=try compiler.compile(standalone,program:program)
                preconditionFailure("Accepted invalid wait")
            } catch ControlError.invalid(_) {}
        }
        for conflict in ["after","air"] {
            var mixed=Step.blank(5,plate:2)
            mixed.raw["dose_after_mix"]=conflict=="after" ? "1" : "0"
            var assists:[JSONObject]=[["id":1,"mDose":"1"]]
            if conflict=="air" { assists.append(["id":3,"mDose":"1"]) }
            mixed.raw["auxiliary_functions"]=assists
            do {
                _=try compiler.compile(mixed,program:program)
                preconditionFailure("Changed the order of an incompatible mixing phase")
            } catch ControlError.invalid(_) {}
        }
        for event in [3,4,5] {
            for seconds in ["0","0.001","0.5","1","1.25","65.535"] {
                let expected=Int((Double(seconds)!*1000).rounded())
                var action=Step.blank(event,plate:2)
                action.raw["auxiliary_functions"]=[["id":1,"mDose":seconds]]
                let single=try compiler.compileManualLiquid(event:event,raw:action.raw,settings:manual)
                for compiled in [try compiler.compile(action,program:program),single] {
                    let bytes=try require(compiled.bytes)
                    precondition(Wire.u16(Array(bytes),event==5 ? 83 : 59)==0)
                    precondition((compiled.deferredBlowout?.mixHoverMS ?? compiled.hostWaitMS)==expected)
                    if event==5 && expected>0 {
                        let plan=try require(compiled.deferredBlowout)
                        precondition(plan.blow==nil && plan.blowSteps==0 && plan.waitMS==0)
                        precondition(plan.primaryXYZ[2]==compiled.fields["zBottleBottomPos"])
                        precondition(plan.holdXYZ[2]==plan.finalZ)
                        var sent:[Data]=[],waits:[Int]=[]
                        _=try await plan.execute(primary:bytes,timeout:90,readPositions:nil,
                            send:{ _,frame,_ in sent.append(frame);return [:] },
                            wait:{ _,delay in waits.append(delay);return Double(delay) })
                        precondition(waits==[expected] && sent==[bytes,plan.prepare])
                    }
                }
            }
        }
        for event in [4,5] {
            var action=step(event,lift:"2",wait:"1")
            action.raw["auxiliary_functions"]=action.raw.array("auxiliary_functions")+[["id":1,"mDose":"0.25"]]
            let compiled=try compiler.compile(action,program:program)
            let plan=try require(compiled.deferredBlowout)
            let payload=try require(compiled.bytes)
            let tail=try require(plan.blow)
            precondition(Wire.u16(Array(payload),event==5 ? 83 : 59)==0 && Wire.u16(Array(tail),59)==0)
            precondition(compiled.hostWaitMS==(event==4 ? 250 : 0))
            var order:[String]=[]
            var reports=[plan.primaryXYZ,plan.holdXYZ,[plan.holdXYZ[0],plan.holdXYZ[1],plan.finalZ]]
            _=try await plan.execute(primary:payload,timeout:90,readPositions:{
                reports.removeFirst().map(Int32.init)+[278784]
            },send:{ _,frame,_ in order.append(frame==payload ? "primary" : frame==plan.prepare ? "prepare" : "blow");return [:] },
            wait:{ _,delay in order.append(String(delay));return Double(delay) })
            precondition(order==(event==5 ? ["primary","250","prepare","1000","blow"] : ["primary","prepare","1000","blow"]))
        }
        let cancel=Task { try await StationTiming.wait(milliseconds:60000) }
        try await Task.sleep(for:.milliseconds(10))
        cancel.cancel()
        do { _=try await cancel.value;preconditionFailure("Cancelled wait succeeded") } catch is CancellationError {}
        print("Manual and program timing fields, ordering and cancellation passed")
    }

    @MainActor static func checkPauseAndStop(_ model:AppModel) async throws {
        var program=Program.blank(name:"等待暂停测试",table:8)
        var pause=Step.blank(7)
        pause.raw["wait_time"]="1"
        program.steps=[pause]
        model.workspace.programs.append(program)
        model.select(program.id)
        let clock=ContinuousClock()
        model.start()
        while model.isRunning && model.phase != "等待 1 秒" { try await Task.sleep(for:.milliseconds(2)) }
        precondition(model.isRunning)
        let start=clock.now
        try await Task.sleep(for:.milliseconds(80))
        model.togglePause()
        try await Task.sleep(for:.milliseconds(250))
        model.togglePause()
        while model.isRunning { try await Task.sleep(for:.milliseconds(5)) }
        let elapsed=start.duration(to:clock.now)
        precondition(model.phase=="已完成" && elapsed >= .milliseconds(1230) && elapsed < .milliseconds(1600))
        print("One second with a 250 ms pause took \(elapsed)")

        var interrupted=Program.blank(name:"停止测试",table:8)
        interrupted.steps=[step(5,wait:"65.535"),step(4)]
        model.workspace.programs.append(interrupted)
        model.select(interrupted.id)
        let startIndex=model.console.count
        model.start()
        while model.isRunning && !model.phase.hasPrefix("吹样前等待") { try await Task.sleep(for:.milliseconds(5)) }
        precondition(model.isRunning)
        model.stop()
        while model.isRunning { try await Task.sleep(for:.milliseconds(5)) }
        precondition(model.phase=="已停止" && model.progress==0)
        precondition(model.console.dropFirst(startIndex).filter { $0.kind=="模拟 TX" }.count==2)
        print("Cancellation during the timed phase suppressed all remaining commands")
    }

    @MainActor static func checkWorkspaceEditing(_ model:AppModel) throws {
        var copy=model.workspace
        precondition(copy.plungerZeroReference=="10.89" && copy.config.text("imbibingFixedStep")=="1")
        var config=copy.config
        config.removeValue(forKey:"imbZero")
        copy.tables["ZWorkConfig"]=config
        precondition(copy.plungerZeroReference=="10.89" && copy.config["imbZero"]==nil)
        config["imbZero"]="11.03"
        copy.tables["ZWorkConfig"]=config
        precondition(copy.plungerZeroReference=="11.03")
        var program=Program.blank(table:8)
        program.steps=[Step.blank(7),Step.blank(7),Step.blank(7)]
        model.workspace.programs.append(program)
        model.select(program.id)
        let ids=program.steps.map(\.id)
        model.selectSteps([ids[0],ids[2],"missing"])
        precondition(model.chosenStepIDs==[ids[0],ids[2]] && model.selectedStep==ids[2])
        model.selectSteps([ids[0]])
        precondition(model.selectedStep==ids[0])
        model.setField("wait_time","9")
        precondition(model.step?.displayRevision != program.steps[0].displayRevision)
        precondition(model.program?.steps[1].displayRevision==program.steps[1].displayRevision)
        let editedRevision=model.step?.displayRevision,unchanged=model.selectedRaw
        model.selectedRaw=unchanged
        precondition(model.step?.displayRevision==editedRevision)
        model.undoEdit()
        precondition(!model.canUndo && model.step?.displayRevision==program.steps[0].displayRevision)
        model.redoEdit()
        model.rememberPositionSelection(.init(tableID:8,plateNumber:2))
        model.updateSettings { $0.updatePlate(tableID:8,number:2) { $0["Name"]="测试" } }
        precondition(model.canUndo && model.workspace.positionSettingsSelection().plateNumber==2)
        model.reorderSteps(ids:[ids[0]],to:3)
        precondition(model.stepIndices[ids[0]]==2 && model.step?.raw.text("wait_time")=="9")
        model.undoEdit()
        precondition(model.stepIndices[ids[0]]==0 && model.canRedo)
        model.redoEdit()
        precondition(model.stepIndices[ids[0]]==2)
        model.updateSettings { $0.programs[0].range=1000 }
        precondition(!model.canUndo && !model.canRedo)
        model.save()
        model.setField("wait_time","10")
        try model.flush()
        let saved=try require(jsonObject(Data(contentsOf:model.dataDirectory.appendingPathComponent("workspace.json"))) as? JSONObject)
        let restored=try Workspace.restore(saved)
        precondition(saved.text("selection")==program.id && restored.programs.last?.steps.last?.raw.text("wait_time")=="10")
        precondition(saved["programsRevision"]==nil && saved.array("programs").last?.array("steps").last?["displayRevision"]==nil)
        print("Plunger reference, multi-selection, editing, history and workspace persistence passed")
    }

    static func checkSpeedEncoding(_ compiler:Compiler) throws {
        var manual=ManualControlSettings.defaults(workspace:compiler.workspace,tableID:8)
        var program=Program.blank(table:8)
        let unload=Step.blank(2,plate:manual.unloadPlate)
        for (acceleration,speed) in [(0,255),(255,0),(20,10)] {
            let row:JSONObject=["gear":1,"accSpeed":String(acceleration),"speed":String(speed)]
            let tables:JSONObject=["SpeedConfig":[["SpeedType":"UnLoadSpeed","SpeedList":[row]]]]
            let setting=try SpeedTable.setting(tables,type:"UnLoadSpeed",gear:1)
            program.motionSpeeds["UnLoadSpeed"]=setting
            manual.motionSpeeds["UnLoadSpeed"]=setting
            let automatic=try compiler.compile(unload,program:program)
            let standalone=try compiler.compileManualTip(event:2,settings:manual)
            for action in [automatic,standalone] {
                let frame=try Wire.decode(require(action.bytes))
                precondition(frame.code==2 && frame.payload.suffix(2).elementsEqual([UInt8(acceleration),UInt8(speed)]))
            }
        }
        for invalid in ["-1","256","1.5",""] {
            precondition(!SpeedTable.valueRule.isValid(invalid))
            for key in ["speed","accSpeed"] {
                var row:JSONObject=["gear":1,"accSpeed":20,"speed":10]
                row[key]=invalid
                let tables:JSONObject=["SpeedConfig":[["SpeedType":"UnLoadSpeed","SpeedList":[row]]]]
                do {
                    _=try SpeedTable.setting(tables,type:"UnLoadSpeed",gear:1)
                    preconditionFailure("Accepted an invalid speed table value")
                } catch ControlError.invalid(_) {}
            }
        }
        print("Speed table bounds and manual/program unload encoding passed")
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
        },wait:{ _,milliseconds in
            precondition(milliseconds==700)
            order.append("wait")
            return Double(milliseconds)
        })
        precondition(order==["primary","read","prepare","read","wait","blow","read"])

        var sent:[Data]=[]
        do {
            _=try await plan.execute(primary:primary,timeout:90,readPositions:nil,send:{ _,bytes,_ in
                sent.append(bytes)
                return [:]
            },wait:{ _,_ in throw CancellationError() })
            preconditionFailure("Sent blowout after cancellation")
        } catch is CancellationError {
            precondition(sent==[primary,plan.prepare])
        }
        sent=[]
        do {
            _=try await plan.execute(primary:primary,timeout:90,readPositions:{ [held[0],held[1],held[2]+300,held[3]] },send:{ _,bytes,_ in
                sent.append(bytes)
                return [:]
            },wait:{ _,_ in preconditionFailure("Waited before reaching target") })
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
