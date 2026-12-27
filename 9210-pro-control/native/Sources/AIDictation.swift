import AppKit
import AVFoundation
import Speech

enum DictationEvent {
    case listening, phrase(String,range:Range<Double>,isFinal:Bool), finished, interrupted, failed(String)
}

/// An update replaces the hypothesis for the same span of audio, never the
/// entire dictation. Identical words spoken at different times are distinct.
struct DictationTranscript {
    private struct Phrase {
        let range:Range<Double>
        let text:String
        let final:Bool
    }
    private var phrases=[Phrase]()
    var text:String { phrases.map(\.text).joined(separator:" ") }

    mutating func update(_ value:String,range:Range<Double>,isFinal:Bool) {
        let words=value.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !words.isEmpty,!range.isEmpty,range.lowerBound.isFinite,range.upperBound.isFinite else { return }
        // A late partial must not replace a result already finalized by Speech.
        if phrases.contains(where:{ $0.final && $0.range.contains(range.lowerBound) }) { return }
        phrases.removeAll { !$0.final && $0.range.overlaps(range) }
        let index=phrases.firstIndex { $0.range.lowerBound > range.lowerBound } ?? phrases.count
        phrases.insert(Phrase(range:range,text:words,final:isFinal),at:index)
    }
}

@MainActor protocol DictationSource:AnyObject {
    func start(_ report:@escaping @MainActor (DictationEvent)->Void) async throws
    func finish()
    func cancel()
}

/// The editor owns its original text until a single completion. Segment
/// boundaries never stop capture, write to history, or trigger Send.
@MainActor final class AIDictation:ObservableObject {
    enum Phase { case idle,preparing,listening,finishing }
    @Published private(set) var phase=Phase.idle
    @Published private(set) var transcript=""
    @Published private(set) var started=Date()
    @Published var issue:String?
    var active:Bool { phase != .idle }
    private var source:DictationSource?
    private var session:UUID?
    private var setup:Task<Void,Never>?
    private var deadline:Task<Void,Never>?
    private var commit:((String)->Void)?
    private var words=DictationTranscript()

    static func appending(_ speech:String,to draft:String)->String {
        guard !speech.isEmpty else { return draft }
        let space=draft.last.map { $0.isWhitespace ? "" : " " } ?? ""
        return draft+space+speech
    }

    func start(using source:DictationSource,commit:@escaping (String)->Void) {
        guard !active else { return }
        let id=UUID()
        session=id
        self.source=source
        self.commit=commit
        issue=nil
        phase = .preparing
        setup=Task { [weak self] in
            do {
                try Task.checkCancellation()
                try await source.start { [weak self] event in
                    guard let self,self.session==id else { return }
                    self.receive(event)
                }
            } catch {
                guard let self,self.session==id else { return }
                self.end(keep:true,issue:error.localizedDescription)
            }
        }
    }
    private func receive(_ event:DictationEvent) {
        switch event {
        case .listening:
            guard phase == .preparing else { return }
            started=Date()
            phase = .listening
        case .phrase(let text,let range,let isFinal):
            words.update(text,range:range,isFinal:isFinal)
            transcript=words.text
        case .finished:
            end(keep:true)
        case .interrupted:
            if phase == .preparing { cancel() }
            else { finish() }
        case .failed(let reason):
            end(keep:true,issue:transcript.isEmpty ? reason : "听写中断，已保留识别到的文字，请核对。")
        }
    }
    func finish() {
        guard phase == .listening else { return }
        phase = .finishing
        let id=session
        deadline=Task { [weak self] in
            do { try await Task.sleep(for:.seconds(6)) } catch { return }
            guard let self,self.session==id,!Task.isCancelled else { return }
            self.end(keep:true,issue:self.transcript.isEmpty ? nil : "已保留当前听写结果，请核对。")
        }
        source?.finish()
    }
    func cancel() { end(keep:false) }
    private func end(keep:Bool,issue:String?=nil) {
        session=nil
        deadline?.cancel()
        deadline=nil
        setup?.cancel()
        setup=nil
        source?.cancel()
        source=nil
        self.issue=issue ?? (keep && transcript.isEmpty ? "没有听清，请靠近麦克风重试。" : nil)
        if keep,!transcript.isEmpty { commit?(transcript) }
        commit=nil
        words=DictationTranscript()
        transcript=""
        phase = .idle
    }
}

/// The microphone stays open across sentence boundaries. The audio sink is
/// swapped on the same queue as sample delivery for older recognition tasks.
private final class DictationMicrophone:NSObject,AVCaptureAudioDataOutputSampleBufferDelegate {
    private let queue=DispatchQueue(label:"9210.dictation.audio",qos:.userInitiated)
    private let session=AVCaptureSession()
    private let output=AVCaptureAudioDataOutput()
    private var append:((CMSampleBuffer)->Void)?
    private var endAudio:(()->Void)?
    private var observers=[NSObjectProtocol]()
    private var closed=false

    func route(append:@escaping (CMSampleBuffer)->Void,end:@escaping ()->Void) {
        queue.async { [self] in
            guard !closed else { end();return }
            endAudio?()
            self.append=append
            endAudio=end
        }
    }
    func start(_ report:@escaping @MainActor (DictationEvent)->Void) {
        queue.async { [self] in
            guard !closed else { return }
            guard let device=AVCaptureDevice.default(for:.audio),
                  let input=try? AVCaptureDeviceInput(device:device),session.canAddInput(input) else {
                DispatchQueue.main.async { report(.failed("找不到可用的麦克风，请检查系统声音输入设置。")) }
                return
            }
            session.addInput(input)
            guard session.canAddOutput(output) else {
                DispatchQueue.main.async { report(.failed("无法读取麦克风音频，请检查输入设备。")) }
                return
            }
            output.setSampleBufferDelegate(self,queue:queue)
            session.addOutput(output)
            for name in [AVCaptureSession.runtimeErrorNotification,AVCaptureSession.wasInterruptedNotification] {
                observers.append(NotificationCenter.default.addObserver(forName:name,object:session,queue:.main) { _ in
                    DispatchQueue.main.async { report(.failed("麦克风连接中断，请检查输入设备后重试。")) }
                })
            }
            session.startRunning()
            let running=session.isRunning
            DispatchQueue.main.async {
                report(running ? .listening : .failed("麦克风启动失败，请检查系统声音输入设置。"))
            }
        }
    }
    func captureOutput(_ output:AVCaptureOutput,didOutput sampleBuffer:CMSampleBuffer,from connection:AVCaptureConnection) {
        if !closed { append?(sampleBuffer) }
    }
    func stop() {
        queue.async { [self] in
            guard !closed else { return }
            closed=true
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            observers.removeAll()
            output.setSampleBufferDelegate(nil,queue:nil)
            append=nil
            endAudio?()
            endAudio=nil
            if session.isRunning { session.stopRunning() }
        }
    }
}

/// Capture devices may deliver 44.1/48 kHz or stereo even when the installed
/// speech model accepts only 16 kHz mono. Keep the resampler across samples.
final class DictationAudioConverter {
    private let target:AVAudioFormat
    private var converter:AVAudioConverter?
    init(target:AVAudioFormat) { self.target=target }

    func copy(_ sample:CMSampleBuffer)->AVAudioPCMBuffer? {
        let count=sample.numSamples
        guard count>0,count<=Int(Int32.max),let description=sample.formatDescription,
              CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee.mFormatID==kAudioFormatLinearPCM
        else { return nil }
        let source=AVAudioFormat(cmAudioFormatDescription:description)
        guard let buffer=AVAudioPCMBuffer(pcmFormat:source,frameCapacity:AVAudioFrameCount(count)) else { return nil }
        buffer.frameLength=AVAudioFrameCount(count)
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample,at:0,frameCount:Int32(count),into:buffer.mutableAudioBufferList)==noErr
        else { return nil }
        return convert(buffer)
    }

    func convert(_ buffer:AVAudioPCMBuffer)->AVAudioPCMBuffer? {
        let source=buffer.format
        if source==target { return buffer }
        guard source.sampleRate>0 else { return nil }
        if converter?.inputFormat != source {
            converter=AVAudioConverter(from:source,to:target)
            converter?.primeMethod = .none
        }
        let capacity=ceil(Double(buffer.frameLength)*target.sampleRate/source.sampleRate)+32
        guard let converter,capacity<=Double(UInt32.max),
              let result=AVAudioPCMBuffer(pcmFormat:target,frameCapacity:AVAudioFrameCount(capacity)) else { return nil }
        var supplied=false
        let state=converter.convert(to:result,error:nil) { _,status in
            if supplied { status.pointee = .noDataNow;return nil }
            supplied=true
            status.pointee = .haveData
            return buffer
        }
        return state == .error ? nil : result
    }
}

@MainActor final class MandarinDictation:DictationSource {
    private let microphone=DictationMicrophone()
    private var windowObserver:NSObjectProtocol?
    private var cancelRecognition:(()->Void)?
    private var legacy:LegacyDictation?

    func start(_ report:@escaping @MainActor (DictationEvent)->Void) async throws {
        let window=NSApp.keyWindow
        let locale=Locale(identifier:"zh-CN")
        let status=AVCaptureDevice.authorizationStatus(for:.audio)
        let allowed=status == .notDetermined ? await AVCaptureDevice.requestAccess(for:.audio) : status == .authorized
        try Task.checkCancellation()
        guard allowed else {
            throw ControlError.invalid("请在「系统设置 → 隐私与安全性 → 麦克风」允许 9210 Pro Control。")
        }
        if #available(macOS 26.0,*),SpeechTranscriber.isAvailable,
           let language=await SpeechTranscriber.supportedLocale(equivalentTo:locale),
           await SpeechTranscriber.installedLocales.contains(language) {
            let module=SpeechTranscriber(locale:language,preset:.progressiveTranscription)
            try await prepare(module,text:{ $0.text },report:report)
        } else if #available(macOS 26.0,*),
                  let language=await DictationTranscriber.supportedLocale(equivalentTo:locale),
                  await DictationTranscriber.installedLocales.contains(language) {
            let module=DictationTranscriber(locale:language,preset:.progressiveLongDictation)
            try await prepare(module,text:{ $0.text },report:report)
        } else {
            let fallback=LegacyDictation(microphone:microphone,report:report)
            legacy=fallback
            try await fallback.prepare(locale)
        }
        try Task.checkCancellation()
        if window?.isKeyWindow != true { try await Task.sleep(for:.milliseconds(350)) }
        try Task.checkCancellation()
        guard let window,window.isKeyWindow,NSApp.isActive else {
            throw ControlError.invalid("请回到助手窗口，再点麦克风开始听写。")
        }
        windowObserver=NotificationCenter.default.addObserver(forName:NSWindow.didResignKeyNotification,
            object:window,queue:.main) { _ in
                DispatchQueue.main.async { report(.interrupted) }
            }
        legacy?.begin()
        microphone.start(report)
    }

    @available(macOS 26.0,*)
    private func prepare<M:SpeechModule>(_ module:M,text:@escaping (M.Result)->AttributedString,
                                         report:@escaping @MainActor (DictationEvent)->Void) async throws {
        guard let format=await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith:[module]) else {
            throw ControlError.invalid("无法加载本机普通话听写格式，请检查听写语言设置。")
        }
        try Task.checkCancellation()
        let analyzer=SpeechAnalyzer(modules:[module])
        let (stream,input)=AsyncStream.makeStream(of:AnalyzerInput.self,bufferingPolicy:.bufferingOldest(512))
        do {
            try await analyzer.prepareToAnalyze(in:format)
            try Task.checkCancellation()
            try await analyzer.start(inputSequence:stream)
            try Task.checkCancellation()
        } catch {
            input.finish()
            await analyzer.cancelAndFinishNow()
            throw error
        }
        // Consume results to exhaustion even after the user presses Done.
        // Each result's isFinal applies to that audio range, not the session.
        let reader=Task {
            do {
                for try await result in module.results {
                    guard !Task.isCancelled else { return }
                    let start=result.range.start.seconds,end=result.range.end.seconds
                    guard start.isFinite,end.isFinite,end>start else { continue }
                    report(.phrase(String(text(result).characters),range:start..<end,isFinal:result.isFinal))
                }
                if !Task.isCancelled { report(.finished) }
            } catch {
                if !Task.isCancelled { report(.failed("本机听写中断，请重试。")) }
            }
        }
        let drain=Task {
            do { try await analyzer.finalizeAndFinishThroughEndOfInput() }
            catch { if !Task.isCancelled { report(.failed("无法完成本机听写，请重试。")) } }
        }
        cancelRecognition={
            reader.cancel()
            drain.cancel()
            input.finish()
            Task { await analyzer.cancelAndFinishNow() }
        }
        let converter=DictationAudioConverter(target:format)
        microphone.route(append:{ sample in
            guard let buffer=converter.copy(sample) else {
                DispatchQueue.main.async { report(.failed("无法读取麦克风格式，请检查输入设备。")) }
                return
            }
            guard buffer.frameLength>0 else { return }
            if case .dropped=input.yield(AnalyzerInput(buffer:buffer)) {
                DispatchQueue.main.async { report(.failed("听写处理速度不足，已停止收音。")) }
            }
        },end:{ input.finish() })
    }
    func finish() {
        legacy?.finishing=true
        microphone.stop()
    }
    func cancel() {
        if let windowObserver { NotificationCenter.default.removeObserver(windowObserver) }
        windowObserver=nil
        microphone.stop()
        cancelRecognition?()
        cancelRecognition=nil
        legacy?.cancel()
        legacy=nil
    }
}

/// Older macOS versions limit individual recognition requests. Rotate the
/// request, not the recorder, keeping its results on a continuous timeline.
@MainActor private final class LegacyDictation {
    let microphone:DictationMicrophone
    let report:@MainActor (DictationEvent)->Void
    private var recognizer:SFSpeechRecognizer?
    private var task:SFSpeechRecognitionTask?
    private var rotation:Task<Void,Never>?
    private var generation=0
    private var origin=0.0
    private var lastEnd=0.0
    private var pending:SFSpeechAudioBufferRecognitionRequest?
    var finishing=false

    init(microphone:DictationMicrophone,report:@escaping @MainActor (DictationEvent)->Void) {
        self.microphone=microphone
        self.report=report
    }
    func prepare(_ locale:Locale) async throws {
        guard let recognizer=SFSpeechRecognizer(locale:locale),recognizer.supportsOnDeviceRecognition else {
            throw ControlError.invalid("本机普通话识别暂不可用。请在「系统设置 → 键盘 → 听写」中添加普通话，下载完成后重试。")
        }
        var access=SFSpeechRecognizer.authorizationStatus()
        if access == .notDetermined {
            access=await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning:$0) }
            }
        }
        try Task.checkCancellation()
        guard access == .authorized else {
            throw ControlError.invalid("请在「系统设置 → 隐私与安全性 → 语音识别」允许 9210 Pro Control。")
        }
        recognizer.queue = .main
        self.recognizer=recognizer
    }
    private func nextRequest()->SFSpeechAudioBufferRecognitionRequest {
        let request=SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition=true
        request.taskHint = .dictation
        request.shouldReportPartialResults=true
        request.addsPunctuation=true
        microphone.route(append:{ request.appendAudioSampleBuffer($0) },end:{ request.endAudio() })
        return request
    }
    func begin() {
        guard let recognizer,recognizer.isAvailable,recognizer.supportsOnDeviceRecognition else {
            report(.failed("本机普通话识别暂不可用，请稍后重试。"))
            return
        }
        generation+=1
        let id=generation
        let request=pending ?? nextRequest()
        pending=nil
        origin=lastEnd
        task=recognizer.recognitionTask(with:request) { [weak self] result,error in
            let transcription=result?.bestTranscription
            let text=transcription?.formattedString
            let start=transcription?.segments.first?.timestamp ?? 0
            let last=transcription?.segments.last
            let end=(last?.timestamp ?? 0)+(last?.duration ?? 0)
            let final=result?.isFinal ?? false
            let failed=error != nil
            DispatchQueue.main.async {
                guard let self,self.generation==id else { return }
                if let text {
                    let from=self.origin+start,to=max(from+0.001,self.origin+end)
                    self.lastEnd=max(self.lastEnd,to)
                    self.report(.phrase(text,range:from..<to,isFinal:final))
                }
                if final || failed {
                    self.rotation?.cancel()
                    if self.pending != nil || (final && !self.finishing) { self.begin() }
                    else if self.finishing { self.report(.finished) }
                    else { self.report(.failed("没有识别到语音，请检查输入设备或本机听写设置。")) }
                }
            }
        }
        rotation=Task { [weak self] in
            do { try await Task.sleep(for:.seconds(50)) } catch { return }
            guard let self,self.generation==id,!self.finishing else { return }
            self.pending=self.nextRequest()
        }
    }
    func cancel() {
        generation+=1
        rotation?.cancel()
        task?.cancel()
        task=nil
        pending=nil
    }
}
