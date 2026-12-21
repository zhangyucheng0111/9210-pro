import Foundation

struct DeferredBlowout {
    static let liftKey="pre_blow_lift_mm"
    static let waitKey="pre_blow_wait_s"
    static let maximumWait=65.535

    let primaryXYZ:[Int]
    let mixHoverMS:Int
    let holdXYZ:[Int]
    let finalZ:Int
    let waitMS:Int
    let blowSteps:Int
    let prepare:Data
    let blow:Data?

    var saved:JSONObject {
        ["primaryXYZ":primaryXYZ,"mixHoverMS":mixHoverMS,"holdXYZ":holdXYZ,"finalZ":finalZ,
         "waitMS":waitMS,"blowSteps":blowSteps,"prepareHex":prepare.hex,"blowHex":blow?.hex ?? ""]
    }

    @MainActor func execute(
        primary:Data, timeout:Double, readPositions:(() async throws -> [Int32])?,
        send:(String,Data,Double) async throws -> JSONObject,
        wait:(String,Int) async throws -> Double
    ) async throws -> JSONObject {
        try Task.checkCancellation()
        let firstStage=mixHoverMS>0 ? "混匀并到达悬停位置" : "排液或混匀并到达吹样高度"
        var responses:[JSONObject]=[try await send(firstStage,primary,timeout)]
        var record:JSONObject=["waitMS":waitMS,"mixHoverMS":mixHoverMS]
        try Task.checkCancellation()
        let held=try await readPositions?()
        if let held {
            try checkPosition(held,xyz:primaryXYZ)
            guard Int(held[3])>=blowSteps else { throw ControlError.invalid("当前位置的柱塞行程不足，无法完成设定的吹样量") }
        }
        try Task.checkCancellation()
        if mixHoverMS>0 { record["actualMixHoverMS"]=try await wait("混匀悬停",mixHoverMS) }
        try Task.checkCancellation()
        var latest=held
        if blow != nil || primaryXYZ != holdXYZ {
            responses.append(try await send(blow == nil ? "混匀悬停后收尾" : "确认吹样起点",prepare,90))
            try Task.checkCancellation()
            latest=try await readPositions?()
            if let ready=latest,let held {
                try checkPosition(ready,xyz:holdXYZ)
                guard abs(Int(ready[3])-Int(held[3]))<=2,Int(ready[3])>=blowSteps else {
                    throw ControlError.invalid("定位后柱塞位置与预期不符")
                }
            }
        }
        try Task.checkCancellation()
        if let blow {
            if waitMS>0 { record["actualWaitMS"]=try await wait("吹样前等待",waitMS) }
            try Task.checkCancellation()
            responses.append(try await send("吹样并收尾",blow,90))
            try Task.checkCancellation()
            latest=try await readPositions?()
        }
        record["phases"]=responses
        if let final=latest {
            try checkPosition(final,xyz:[holdXYZ[0],holdXYZ[1],finalZ])
            record["positions"]=final.map(Int.init)
        }
        return record
    }

    private func checkPosition(_ actual:[Int32],xyz:[Int]) throws {
        guard actual.count==4,actual.allSatisfy({ $0>=0 }),
              zip(actual.prefix(3),xyz).allSatisfy({ abs(Int($0.0)-$0.1)<=2 }) else {
            throw ControlError.invalid("悬停或吹样位置回读不符，目标 \(xyz)，回读 \(actual)")
        }
    }
}

extension Compiler {
    func prepareBlowout(event:Int,assists:[JSONObject],workingZ:Double,mixHoverMS:Int,fields:inout [String:Int]) throws -> DeferredBlowout? {
        guard event==4 || event==5 else { return nil }
        let blowSteps=fields["blowSampleDosage"] ?? 0
        let blowout:JSONObject=blowSteps>0 ? (assists.first(where:{ $0.integer("id")==4 }) ?? [:]) : [:]
        let lift=try finite(blowout.text(DeferredBlowout.liftKey,"0"),label:"吹样前上抬",allowEmpty:true)
        let wait=try finite(blowout.text(DeferredBlowout.waitKey,"0"),label:"吹样前等待",allowEmpty:true)
        guard lift>=0,lift<=workingZ else { throw ControlError.invalid("吹样前上抬距离应在 0 与动作 Z 之间") }
        let waitMS=try StationTiming.milliseconds(wait,label:"吹样前等待")
        guard lift>0 || waitMS>0 || mixHoverMS>0 else { return nil }
        guard (fields["afterMixImbibingDosage"] ?? 0)==0 else {
            throw ControlError.invalid("混匀后吸液不能和混匀悬停、吹样前上抬或等待同时执行")
        }
        guard (fields["trappingType"] ?? 0)==0,
              (fields["rearSuctionDosage"] ?? 0)==0,(fields["rearAirSuctionDosage"] ?? 0)==0 else {
            throw ControlError.invalid("靠壁、贴壁或后吸空气无法与混匀悬停或分段吹样同时执行")
        }
        let liftSteps=try axis(lift,"z",javaFloatProduct:false)
        guard lift==0 || liftSteps>0 else {
            throw ControlError.invalid("吹样前上抬距离小于一个 Z 轴步数")
        }
        let workingSteps=fields["zBottleBottomPos"]!
        let holdZ=workingSteps-liftSteps
        let finishingZKey=event==4 ? "zTrappingPos" : "mixWellCompletedImbibingZPos"
        let finalZ=fields[finishingZKey] ?? 0
        guard finalZ<=holdZ else { throw ControlError.invalid("吹样后的结束位置应等于或高于吹样位置，请调整完成后抬升 Z") }
        let primaryZ=mixHoverMS>0 ? workingSteps : holdZ
        let primaryXYZ=[fields["xPos"]!,fields["yPos"]!,primaryZ]
        let holdXYZ=[primaryXYZ[0],primaryXYZ[1],blowSteps>0 ? holdZ : finalZ]
        let commands=ManualCommands(compiler:self)
        let finishingSpeedKey=event==4 ? "zTrappingUp" : "mixWellCompletedImbibingZ"
        let zMotion=primaryZ==holdXYZ[2] ? nil : (fields[finishingSpeedKey+"AccSpeed"]!,fields[finishingSpeedKey+"Speed"]!)
        let prepare=try commands.segmentedPositioning(holdXYZ,positions:[0,0,0,0],zMotion:zMotion).bytes
        fields[finishingZKey]=primaryZ
        if blowSteps==0 {
            return DeferredBlowout(primaryXYZ:primaryXYZ,mixHoverMS:mixHoverMS,holdXYZ:holdXYZ,
                                   finalZ:finalZ,waitMS:0,blowSteps:0,prepare:prepare,blow:nil)
        }

        var tail=fields.filter { ["xPos","yPos","axisType","xAccSpeed","xSpeed","yAccSpeed","ySpeed",
                                 "zDownAccSpeed","zDownSpeed","trappingAccSpeed","trappingSpeed",
                                 "blowSampleDosage","blowSampleAccSpeed","blowSampleSpeed"].contains($0.key) }
        tail["trappingHoverTime"]=0
        tail["zBottleBottomPos"]=holdZ
        tail["trappingDosage"]=0
        tail["zTrappingPos"]=finalZ
        tail["zTrappingUpAccSpeed"]=fields[finishingSpeedKey+"AccSpeed"]
        tail["zTrappingUpSpeed"]=fields[finishingSpeedKey+"Speed"]
        let blow=try schema.encode("TrappingBean",tail)
        fields["blowSampleDosage"]=0
        return DeferredBlowout(primaryXYZ:primaryXYZ,mixHoverMS:mixHoverMS,holdXYZ:holdXYZ,
                               finalZ:finalZ,waitMS:waitMS,blowSteps:blowSteps,prepare:prepare,blow:blow)
    }
}
