import Foundation

enum StationTiming {
    struct Pauses {
        private var began:ContinuousClock.Instant?
        private var total=Duration.zero
        var active:Bool { began != nil }

        mutating func setPaused(_ paused:Bool) {
            if paused, began==nil { began = .now }
            if !paused,let began {
                total += began.duration(to:.now)
                self.began=nil
            }
        }

        func duration(at instant:ContinuousClock.Instant) -> Duration {
            total + (began?.duration(to:instant) ?? .zero)
        }
    }

    static func milliseconds(_ seconds:Double,label:String,maximum:Double=65.535) throws -> Int {
        guard seconds.isFinite,seconds>=0,seconds<=maximum else {
            throw ControlError.invalid("\(label)应为 0–\(formatNumber(maximum)) 秒")
        }
        let value=Int((seconds*1000).rounded())
        guard Double(value)/1000==seconds else {
            throw ControlError.invalid("\(label)请按秒填写，最多保留三位小数")
        }
        return value
    }

    @MainActor static func wait(milliseconds:Int,pauses:(() -> Pauses)?=nil) async throws -> Double {
        try Task.checkCancellation()
        guard milliseconds>0 else { return 0 }
        let activity=ProcessInfo.processInfo.beginActivity(options:.userInitiated,reason:"9210 Pro 正在计时")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        let clock=ContinuousClock()
        let start=clock.now
        let previouslyPaused=pauses?().duration(at:start) ?? .zero
        let target=Duration.milliseconds(milliseconds)
        while true {
            try Task.checkCancellation()
            let now=clock.now
            let state=pauses?()
            let excluded=(state?.duration(at:now) ?? .zero)-previouslyPaused
            let deadline=start+target+excluded
            if now>=deadline {
                let parts=(start.duration(to:now)-excluded).components
                return Double(parts.seconds)*1000+Double(parts.attoseconds)/1e15
            }
            let wake=state?.active==true ? now + .milliseconds(25) : deadline
            try await clock.sleep(until:wake,tolerance:.zero)
        }
    }
}

extension CompiledStep {
    var timeoutSeconds:Double {
        switch step.event {
        case 5: return 90+Double(step.mixTimes)*12
        case 6: return 90+(fields["oscillationSwitch"]==1 ? Double(fields["time"] ?? 0) : 0)
        default: return 90
        }
    }
}
