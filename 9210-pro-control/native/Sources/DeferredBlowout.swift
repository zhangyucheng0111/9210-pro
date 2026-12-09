import Foundation

struct DeferredBlowout {
    static let liftKey="pre_blow_lift_mm"
    static let waitKey="pre_blow_wait_s"
    static let maximumWait=65.535

    let holdXYZ:[Int]
    let finalZ:Int
    let waitMS:Int
    let blowSteps:Int
    let prepare:Data
    let blow:Data
    let blowTimeout:Double

    var saved:JSONObject {
        ["holdXYZ":holdXYZ,"finalZ":finalZ,"waitMS":waitMS,"blowSteps":blowSteps,
         "prepareHex":prepare.hex,"blowHex":blow.hex,"blowTimeout":blowTimeout]
    }

    @MainActor func execute(
        primary:Data, timeout:Double, readPositions:(() async throws -> [Int32])?,
        send:(String,Data,Double) async throws -> JSONObject,
        wait:(Int) async throws -> Void
    ) async throws -> JSONObject {
        try Task.checkCancellation()
        var responses:[JSONObject]=[try await send("排液或混匀并到达吹样高度",primary,timeout)]
        let held=try await readPositions?()
        if let held {
            try checkPosition(held,xyz:holdXYZ)
            guard Int(held[3])>=blowSteps else { throw ControlError.invalid("当前位置的柱塞行程不足，无法完成设定的吹样量") }
        }
        try Task.checkCancellation()
        responses.append(try await send("确认吹样起点",prepare,90))
        if let ready=try await readPositions?(),let held {
            try checkPosition(ready,xyz:holdXYZ)
            guard abs(Int(ready[3])-Int(held[3]))<=2,Int(ready[3])>=blowSteps else {
                throw ControlError.invalid("吹样前柱塞位置与预期不符")
            }
        }
        if waitMS>0 { try await wait(waitMS) }
        try Task.checkCancellation()
        responses.append(try await send("吹样并收尾",blow,blowTimeout))
        var record:JSONObject=["phases":responses,"waitMS":waitMS]
        if let final=try await readPositions?() {
            try checkPosition(final,xyz:[holdXYZ[0],holdXYZ[1],finalZ])
            record["positions"]=final.map(Int.init)
        }
        return record
    }

    private func checkPosition(_ actual:[Int32],xyz:[Int]) throws {
        guard actual.count==4,actual.allSatisfy({ $0>=0 }),
              zip(actual.prefix(3),xyz).allSatisfy({ abs(Int($0.0)-$0.1)<=2 }) else {
            throw ControlError.invalid("吹样流程位置回读不符，目标 \(xyz)，回读 \(actual)")
        }
    }
}

extension Compiler {
    func prepareBlowout(event:Int,assists:[JSONObject],workingZ:Double,fields:inout [String:Int]) throws -> DeferredBlowout? {
        guard (event==4 || event==5),let blowout=assists.first(where:{ $0.integer("id")==4 }),
              let blowSteps=fields["blowSampleDosage"],blowSteps>0 else { return nil }
        let lift=try finite(blowout.text(DeferredBlowout.liftKey,"0"),label:"吹样前上抬",allowEmpty:true)
        let wait=try finite(blowout.text(DeferredBlowout.waitKey,"0"),label:"吹样前等待",allowEmpty:true)
        guard lift>=0,lift<=workingZ else { throw ControlError.invalid("吹样前上抬距离应在 0 与动作 Z 之间") }
        guard (0...DeferredBlowout.maximumWait).contains(wait) else { throw ControlError.invalid("吹样前等待应为 0–65.535 秒") }
        guard wait==0 || wait>=0.001 else { throw ControlError.invalid("吹样前等待至少为 1 毫秒") }
        let waitMS=Int((wait*1000).rounded())
        guard lift>0 || waitMS>0 else { return nil }
        guard (fields["afterMixImbibingDosage"] ?? 0)==0 else {
            throw ControlError.invalid("请关闭混匀后吸液，再设置吹样前上抬或等待")
        }
        if event==5,lift==0 {
            let total=(fields["mixWellEmptyTime"] ?? 0)+waitMS
            guard total<=65535 else { throw ControlError.invalid("混匀悬停与吹样前等待合计不能超过 65.535 秒") }
            fields["mixWellEmptyTime"]=total
            return nil
        }
        guard (fields["trappingType"] ?? 0)==0,
              (fields["rearSuctionDosage"] ?? 0)==0,(fields["rearAirSuctionDosage"] ?? 0)==0 else {
            throw ControlError.invalid("请关闭靠壁、贴壁或后吸空气，再使用分段吹样")
        }
        let liftSteps=try axis(lift,"z",javaFloatProduct:false)
        guard lift==0 || liftSteps>0 else {
            throw ControlError.invalid("吹样前上抬距离小于一个 Z 轴步数")
        }
        let holdZ=fields["zBottleBottomPos"]!-liftSteps
        let finishingZKey=event==4 ? "zTrappingPos" : "mixWellCompletedImbibingZPos"
        let finalZ=fields[finishingZKey] ?? 0
        guard finalZ<=holdZ else { throw ControlError.invalid("吹样后的结束位置应等于或高于吹样位置，请调整完成后抬升 Z") }
        let holdXYZ=[fields["xPos"]!,fields["yPos"]!,holdZ]
        let commands=ManualCommands(compiler:self)
        let prepare=try commands.segmentedPositioning(holdXYZ,positions:[0,0,0,0]).bytes

        var tail=fields.filter { ["xPos","yPos","axisType","xAccSpeed","xSpeed","yAccSpeed","ySpeed",
                                 "zDownAccSpeed","zDownSpeed","trappingAccSpeed","trappingSpeed",
                                 "blowSampleDosage","blowSampleAccSpeed","blowSampleSpeed"].contains($0.key) }
        let finishingSpeedKey=event==4 ? "zTrappingUp" : "mixWellCompletedImbibingZ"
        let endHover=fields["trappingHoverTime"] ?? 0
        tail["trappingHoverTime"]=endHover
        tail["zBottleBottomPos"]=holdZ
        tail["trappingDosage"]=0
        tail["zTrappingPos"]=finalZ
        tail["zTrappingUpAccSpeed"]=fields[finishingSpeedKey+"AccSpeed"]
        tail["zTrappingUpSpeed"]=fields[finishingSpeedKey+"Speed"]
        let blow=try schema.encode("TrappingBean",tail)
        fields[finishingZKey]=holdZ
        fields["blowSampleDosage"]=0
        if event==4 { fields["trappingHoverTime"]=0 }
        return DeferredBlowout(holdXYZ:holdXYZ,finalZ:finalZ,waitMS:waitMS,blowSteps:blowSteps,
                               prepare:prepare,blow:blow,blowTimeout:90+Double(endHover)/1000)
    }
}
