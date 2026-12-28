import Foundation
import AppKit
import UniformTypeIdentifiers
import Combine
import Observation

struct ConsoleEntry: Identifiable {
    let id = UUID()
    let time = Date()
    let kind: String
    let message: String
}
@MainActor @Observable private final class StepSelection {
    var lead:String?
    var ids:Set<String>=[]
}
@MainActor final class AppModel: ObservableObject {
    @Published var workspace:Workspace {
        didSet {
            manualDisplayDrafts.removeAll(keepingCapacity:true)
            if oldValue.manualControls?.tableID != workspace.manualControls?.tableID { manualLiftZ=nil }
        }
    }
    private var manualDisplayDrafts:[Int:JSONObject]=[:]
    @Published private(set) var workspaceIdentity=UUID()
    @Published var selection: String?
    private let stepSelection=StepSelection()
    var selectedStep:String? { stepSelection.lead }
    var selectedSteps:Set<String> { stepSelection.ids }
    @Published var compiled: [CompiledStep] = []
    @Published var compileError: String?
    @Published var error: String?
    private var manualLiftZ:Int?
    @Published var mode = "simulation" { didSet { manualLiftZ=nil } }
    @Published var isRunning = false { didSet { if isRunning { manualLiftZ=nil;dismissResetCompletion() } } }
    @Published private(set) var isRunningSingleStep=false
    @Published private(set) var isResetting=false
    @Published private var runningCompiled:[CompiledStep]=[]
    @Published private(set) var manualBusy=false { didSet { if manualBusy { manualLiftZ=nil;dismissResetCompletion() } } }
    @Published private(set) var isStopping=false { didSet { if isStopping { dismissResetCompletion() } } }
    @Published private(set) var resetCompletionID:UUID?
    @Published private(set) var manualStatus=""
    @Published private(set) var manualFault:String?
    @Published private(set) var simulatedPositions:[Int32]=[0,0,0,0]
    private var waitPauses=StationTiming.Pauses()
    @Published var paused = false { didSet { waitPauses.setPaused(paused) } }
    @Published var phase = "准备就绪"
    @Published var currentIndex = -1
    @Published var progress = 0.0
    @Published var console: [ConsoleEntry] = []
    @Published var showDevice = false
    @Published var showTemplate = false
    @Published var showNewProgram = false
    @Published var showLoop = false
    @Published var showLoopEditor = false
    @Published var showRaw = false
    @Published var rawText = ""
    @Published var notice = ""
    @Published private(set) var saveStatus = "自动保存已开启"
    @Published private var undoHistory: [Program] = []
    @Published private var redoHistory: [Program] = []
    let bluetooth = BluetoothController()
    let schema: CommandSchema
    let dataDirectory: URL
    private let writer=FileWriter()
    private var saveTask:Task<Void,Never>?
    private var saveRevision=0
    private let communicationSession=UUID().uuidString
    private var logWriteErrorReported=false
    private var task: Task<Void,Never>?
    private var manualTask:Task<Void,Never>?
    private var resetCompletionTask:Task<Void,Never>?
    private var manualUsesHardware=false
    private var run: JSONObject?
    private var runFile: URL?
    private var indexedRevision:UUID?
    private var cachedIndices:[String:Int]=[:]
    var program:Program? {
        guard let selection else { return nil }
        return workspace.programs.first { $0.id==selection }
    }
    var programHeadRange:Int {
        guard let program else { return 20 }
        return (try? workspace.resolvedTableHeadRange(program.worktableID)) ?? program.range
    }
    private func stepIndices(in program:Program)->[String:Int] {
        if indexedRevision != program.stepsRevision {
            cachedIndices=Dictionary(program.steps.enumerated().map { ($0.element.id,$0.offset) },uniquingKeysWith:{ first,_ in first })
            indexedRevision=program.stepsRevision
        }
        return cachedIndices
    }
    var stepIndices:[String:Int] { program.map { stepIndices(in:$0) } ?? [:] }
    var step:Step? {
        guard let selectedStep,let program,let index=stepIndices(in:program)[selectedStep] else { return nil }
        return program.steps[index]
    }
    var chosenStepIDs:Set<String> {
        let indices=stepIndices
        if let lead=selectedStep,!selectedSteps.contains(lead),indices[lead] != nil { return [lead] }
        return selectedSteps.filter { indices[$0] != nil }
    }
    var activeCompiled: CompiledStep? {
        let steps=isRunning ? runningCompiled : compiled
        return steps.indices.contains(currentIndex) ? steps[currentIndex] : nil
    }
    var runningStepCount:Int { isRunning ? runningCompiled.count : compiled.count }
    var compiler: Compiler { Compiler(workspace:workspace,schema:schema) }
    var manualControls:ManualControlSettings { workspace.manualControls ?? ManualControlSettings.defaults(workspace:workspace) }
    var manualMotionSpeeds:[String:ProgramSpeed] {
        var settings=manualControls;settings.seedMotionSpeeds(workspace:workspace)
        return settings.motionSpeeds
    }
    var manualControlTables:[JSONObject] { (workspace.tables["WorkTable"] as? [JSONObject] ?? []).filter { $0.integer("Model")==1 } }
    var manualControlsLocked:Bool { isRunning || manualBusy || isStopping || bluetooth.busy }
    var runningProgramID:String? { isRunning ? run?.object("program").text("id") : nil }
    var runningProgramName:String? { isRunning ? run?.object("program").text("name") : nil }
    var isRunningQuick:Bool { isRunning && run?.text("scope")=="quick" }
    var runningQuickMetadata:JSONObject? { isRunningQuick ? run?.object("quickRun") : nil }
    var quickRunResult:(complete:Bool,message:String)? {
        guard !isRunning,let run,run.text("scope")=="quick" else {return nil}
        let mode=run.text("mode")=="hardware" ? "实机":"模拟"
        if run.text("state")=="complete" {return (true,mode+"已完成 · 96 孔")}
        let count=run.integer("completed")
        let steps=run.object("program").array("steps")
        let state=run.text("state")=="stopped" ? "已停止":"中断"
        var message="\(mode)\(state) · 已完成 \(count) / \(steps.count) 步"
        if steps.indices.contains(count) {
            let step=Step(id:"",raw:steps[count].object("raw"),sourceIndex:count)
            message+=" · 请核对第 \(count+1) 步 \(step.name) \(step.detail)"
        }
        return (false,message)
    }
    var viewingRunningProgram:Bool { isRunning && selection==runningProgramID }
    var programLibraryLocked:Bool { isRunning || (manualControlsLocked && !isResetting) }
    var programNavigationLocked:Bool { isStopping || (!isRunning && programLibraryLocked) }
    var programEditingLocked:Bool {
        guard isRunning else { return programNavigationLocked }
        guard let runningProgramID else { return true }
        return isStopping || selection==runningProgramID
    }
    var canReset:Bool { !manualControlsLocked && (mode=="simulation" || bluetooth.ready) }
    var plateList: [JSONObject] { program.map { workspace.worktable($0.worktableID).array("WorkTablets") } ?? [] }
    var canUndo: Bool { !programEditingLocked && !undoHistory.isEmpty }
    var canRedo: Bool { !programEditingLocked && !redoHistory.isEmpty }
    var selectedRaw: JSONObject {
        get { step?.raw ?? [:] }
        set {
            guard let id=selectedStep,let program,let index=stepIndices(in:program)[id],
                  !NSDictionary(dictionary:program.steps[index].raw).isEqual(to:newValue) else { return }
            mutate { current in
                current.steps[index].raw=newValue
                current.orderConfirmed=false
            }
        }
    }

    static var defaultDataDirectory:URL {
        FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
            .appendingPathComponent("9210 Pro Control",isDirectory:true)
    }
    private(set) var workspaceLoadedSafely=true

    init() {
        let resources = Bundle.main.resourceURL!
        schema = try! CommandSchema(url:resources.appendingPathComponent("command_schema.json"))
        let args=CommandLine.arguments
        if let i=args.firstIndex(of:"--workspace"),args.indices.contains(i+1) { dataDirectory=URL(fileURLWithPath:args[i+1],isDirectory:true) }
        else { dataDirectory=Self.defaultDataDirectory }
        let seeds = try! Workspace.load(directory:resources.appendingPathComponent("dataJson"))
        workspace=seeds
        var restoredSelection: String?
        var loaded=false
        let file=dataDirectory.appendingPathComponent("workspace.json")
        if FileManager.default.fileExists(atPath:file.path) {
            do {
                guard let d=try jsonObject(Data(contentsOf:file)) as? JSONObject else { throw ControlError.invalid("保存的工作区格式错误") }
                workspace=try Workspace.restore(d);loaded=true
                restoredSelection=d["selection"] as? String
            } catch { workspaceLoadedSafely=false;self.error="本地工作区读取失败，已展示初始方案；原保存文件保留。\n\(error.localizedDescription)" }
        }
        if let id=restoredSelection,workspace.programs.contains(where:{ $0.id == id }) { selection=id }
        else if loaded { selection=workspace.programs.first?.id }
        else if let p=workspace.programs.first(where:{ $0.origin == "Mac 自由程序" }) { selection=p.id }
        else { let p=Program.blank();workspace.programs.append(p);selection=p.id }
        workspace.seedProgramSpeeds()
        if workspace.manualControls==nil { workspace.manualControls=ManualControlSettings.defaults(workspace:workspace) }
        workspace.seedManualSpeeds()
        selectStep(program?.steps.first?.id)
        bluetooth.onLog={ [weak self] kind,message in self?.log(kind,message) }
        bluetooth.onReady={ [weak self] in guard let self=self,!self.isRunning,!self.manualBusy,!self.isStopping else { return };self.mode="hardware" }
        bluetooth.configurePreferences(at:dataDirectory.appendingPathComponent("bluetooth.json"))
    }
    func startBluetoothOnLaunch() {
        // Isolated test/UI workspaces never acquire a workstation implicitly.
        guard !CommandLine.arguments.contains("--workspace"),!CommandLine.arguments.contains("--no-auto-connect") else { return }
        bluetooth.startAutomaticConnection()
    }
    func log(_ kind:String,_ message:String) {
        console.append(ConsoleEntry(kind:kind,message:message));if console.count>500 { console.removeFirst(console.count-500) }
        writer.append(["at":ISO8601DateFormatter().string(from:Date()),"kind":kind,"message":message],to:dataDirectory.appendingPathComponent("communication/"+communicationSession+".jsonl")) { [weak self] error in
            Task { @MainActor in guard let self=self,!self.logWriteErrorReported else { return };self.logWriteErrorReported=true;self.error="通信记录保存失败："+error.localizedDescription }
        }
    }
    func compileSelected() {
        guard !manualControlsLocked,let p=program else { return }
        do { compiled=p.steps.isEmpty ? [] : try compiler.compile(p);compileError=nil }
        catch { compiled=[];compileError=error.localizedDescription }
        currentIndex = -1;progress=0
    }
    func select(_ id: String) {
        guard !programNavigationLocked,workspace.programs.contains(where:{ $0.id==id }) else { return }
        selection=id;selectStep(program?.steps.first?.id);undoHistory=[];redoHistory=[];invalidateCompilation();scheduleSave()
    }
    func revealRunningStep() {
        guard !isRunningQuick,!programNavigationLocked,let id=runningProgramID,let active=activeCompiled?.step.id else { return }
        if selection != id { select(id) }
        if let row=program?.steps.first(where:{ $0.id==active || active.hasPrefix($0.id+"-") }) { selectStep(row.id) }
    }
    func selectStep(_ id:String?) {
        guard !programNavigationLocked else { return }
        let ids:Set<String>=id.map { [$0] } ?? []
        if selectedStep != id { stepSelection.lead=id }
        if selectedSteps != ids { stepSelection.ids=ids }
    }
    func selectSteps(_ ids:Set<String>) {
        guard !programNavigationLocked else { return }
        let indices=stepIndices
        let valid=ids.filter { indices[$0] != nil }
        let added=valid.subtracting(selectedSteps)
        if selectedSteps != valid { stepSelection.ids=valid }
        if let latest=added.max(by:{ indices[$0,default:0]<indices[$1,default:0] }) {
            if latest != selectedStep { stepSelection.lead=latest }
        } else if !valid.contains(selectedStep ?? "") {
            let first=valid.min(by:{ indices[$0,default:0]<indices[$1,default:0] })
            if first != selectedStep { stepSelection.lead=first }
        }
    }
    private func invalidateCompilation() {
        if !compiled.isEmpty { compiled=[] }
        if compileError != nil { compileError=nil }
        if !isRunning {
            if currentIndex != -1 { currentIndex = -1 }
            if progress != 0 { progress=0 }
        }
    }
    func scheduleSave() {
        saveRevision += 1
        if saveStatus != "等待自动保存" { saveStatus="等待自动保存" }
        saveTask?.cancel();saveTask=Task { do { try await Task.sleep(nanoseconds:450_000_000) } catch { return };self.save() }
    }
    func save() {
        saveTask?.cancel();saveTask=nil
        saveRevision += 1;let revision=saveRevision;saveStatus="正在保存…"
        writer.writeWorkspace(workspace,selection:selection,to:dataDirectory.appendingPathComponent("workspace.json")) { [weak self] error in
            Task { @MainActor in
                guard let self=self else { return }
                if let error=error { self.error="保存失败："+error.localizedDescription }
                guard self.saveRevision==revision else { return }
                self.saveStatus=error == nil ? "已保存 · 自动保存开启" : "保存失败"
                if error == nil,self.notice != "已保存到 Mac" { self.notice="已保存到 Mac" }
            }
        }
    }
    func flush() throws { saveTask?.cancel();saveTask=nil;try writer.writeAndWait(workspace.saved(selecting:selection),to:dataDirectory.appendingPathComponent("workspace.json")) }
    // These edits only receive the tables dictionary: they cannot rewrite programs
    // and therefore need neither program fingerprints nor undo-history invalidation.
    func updateTables(_ change:(inout JSONObject)->Void) {
        guard !manualControlsLocked else { return }
        change(&workspace.tables);invalidateCompilation();scheduleSave()
    }
    func updateSettings(_ change:(inout Workspace)->Void) {
        guard !manualControlsLocked else { return }
        let before=workspace.programsRevision
        change(&workspace)
        if before != workspace.programsRevision {
            if !undoHistory.isEmpty { undoHistory=[] }
            if !redoHistory.isEmpty { redoHistory=[] }
        }
        invalidateCompilation();scheduleSave()
    }
    func rememberPositionSelection(_ selection:PositionSettingsSelection) {
        guard !manualControlsLocked else { return }
        workspace.rememberPositionSettingsSelection(selection)
        scheduleSave()
    }
    private var validProgramTableID:Int? {
        guard let id=program?.worktableID,manualControlTables.contains(where:{ $0.integer("id")==id }) else { return nil }
        return id
    }
    var positionSelectionOnEntry:PositionSettingsSelection {
        workspace.positionSettingsSelection(tableID:validProgramTableID)
    }
    func matchManualTableToProgram() {
        if let id=validProgramTableID { setManualTable(id) }
    }
    func setManualTable(_ id:Int) {
        guard !manualControlsLocked else { return }
        guard manualControlTables.contains(where:{ $0.integer("id")==id }) else { error="请选择有效的 9210 台面";return }
        guard manualControls.tableID != id else { return }
        var settings=ManualControlSettings.defaults(workspace:workspace,tableID:id)
        settings.loadGear=manualControls.loadGear;settings.unloadGear=manualControls.unloadGear
        settings.motionSpeeds=manualMotionSpeeds
        settings.liquidSteps=manualControls.liquidSteps
        workspace.manualControls=settings;scheduleSave()
    }
    func manualLiquidRaw(_ event:Int)->JSONObject {
        if let draft=manualDisplayDrafts[event] { return draft }
        let draft=manualControls.liquidRaw(event:event,workspace:workspace)
        manualDisplayDrafts[event]=draft
        return draft
    }
    func setManualLiquidRaw(_ event:Int,raw:JSONObject) {
        guard !manualControlsLocked,[3,4,5].contains(event) else { return }
        var settings=manualControls
        let key="\(settings.tableID):\(event)",draft=ManualLiquidDraft(raw:raw)
        guard settings.liquidSteps[key] != draft else { return }
        settings.liquidSteps[key]=draft;workspace.manualControls=settings;scheduleSave()
    }
    func manualLiquidPreview(_ event:Int)->Result<CompiledStep,Error> {
        Result { try compiler.compileManualLiquid(event:event,raw:manualLiquidRaw(event),settings:manualControls,previousLiftZ:manualLiftZ) }
    }
    func setManualSegmentedPosition(number:Int,row:Int=0,column:Int=0) {
        guard !manualControlsLocked else { return }
        let plates=workspace.worktable(manualControls.tableID).array("WorkTablets")
        guard let plate=plates.first(where:{ $0.integer("Number")==number }) else { error="请选择有效的分段吸液板位";return }
        let material=plate.object("Material")
        do {
            let rows=try compiler.whole(material,"HoleRow",within:1...48),columns=try compiler.whole(material,"HoleColum",within:1...48)
            guard (0..<rows).contains(row),(0..<columns).contains(column) else { throw ControlError.invalid("分段吸液起始孔位超出所选板位") }
            var settings=manualControls
            settings.segmentedPlate=number;settings.segmentedRow=row;settings.segmentedColumn=column
            guard settings != manualControls else { return }
            workspace.manualControls=settings;scheduleSave()
        } catch { self.error=error.localizedDescription }
    }
    func setProgramTable(_ id:Int) {
        guard !programEditingLocked,var next=program else { return }
        do {
            try next.selectTable(id,workspace:workspace)
            mutate { $0=next }
        } catch { self.error=error.localizedDescription }
    }
    func setManualTipLift(event:Int,enabled:Bool) {
        guard !manualControlsLocked,event==1 || event==2 else { return }
        var settings=manualControls
        if event==1 { settings.liftAfterLoad=enabled }
        else { settings.liftAfterUnload=enabled }
        guard settings != manualControls else { return }
        workspace.manualControls=settings;scheduleSave()
    }
    func setManualPlate(event:Int,number:Int) {
        guard !manualControlsLocked else { return }
        guard [1,2].contains(event),workspace.worktable(manualControls.tableID).array("WorkTablets").contains(where:{ $0.integer("Number")==number }) else { error="请选择有效板位";return }
        var settings=manualControls
        if event==1 {
            guard settings.loadPlate != number else { return }
            settings.loadPlate=number;settings.loadRow=0;settings.loadColumn=0;settings.liftAfterLoad=false
        } else {
            guard settings.unloadPlate != number else { return }
            settings.unloadPlate=number;settings.unloadRow=0;settings.unloadColumn=0;settings.liftAfterUnload=false
        }
        workspace.manualControls=settings;scheduleSave()
    }
    func setManualPosition(event:Int,row:Int,column:Int) {
        guard !manualControlsLocked else { return }
        guard [1,2].contains(event) else { error="不支持此手动动作";return }
        let settings=manualControls,number=event==1 ? settings.loadPlate : settings.unloadPlate
        let material=workspace.worktable(settings.tableID).array("WorkTablets").first { $0.integer("Number")==number }?.object("Material") ?? [:]
        do {
            let rows=try compiler.whole(material,"HoleRow",within:1...48),columns=try compiler.whole(material,"HoleColum",within:1...48)
            guard (0..<rows).contains(row),(0..<columns).contains(column) else { throw ControlError.invalid("起始孔位超出所选板位") }
            var next=settings
            if event==1 { next.loadRow=row;next.loadColumn=column }
            else { next.unloadRow=row;next.unloadColumn=column }
            guard next != settings else { return }
            workspace.manualControls=next;scheduleSave()
        } catch { self.error=error.localizedDescription }
    }
    func setManualColumnCount(event:Int,count:Int) {
        guard !manualControlsLocked else { return }
        guard [1,2].contains(event) else { error="不支持此手动动作";return }
        let settings=manualControls,number=event==1 ? settings.loadPlate : settings.unloadPlate
        let material=workspace.worktable(settings.tableID).array("WorkTablets").first { $0.integer("Number")==number }?.object("Material") ?? [:]
        do {
            let columns=try compiler.whole(material,"HoleColum",within:1...48)
            guard (1...columns).contains(count) else { throw ControlError.invalid("排数应为 1–\(columns)") }
            setManualPosition(event:event,row:event==1 ? settings.loadRow : settings.unloadRow,column:columns-count)
        } catch { self.error=error.localizedDescription }
    }
    func setManualGear(event:Int,gear:Int) {
        guard !manualControlsLocked else { return }
        guard [1,2].contains(event) else { error="不支持此手动动作";return }
        do {
            let types=event==1 ? ["XSpeed","YSpeed","ZSpeed","LoadSecondSpeed"] : ["XSpeed","YSpeed","ZSpeed"]
            let updates=try Dictionary(uniqueKeysWithValues:types.map { ($0,try workspace.checkedSpeedSetting($0,gear:gear)) })
            var settings=manualControls
            settings.seedMotionSpeeds(workspace:workspace)
            for (type,value) in updates { settings.motionSpeeds[type]=value }
            if event==1 { settings.loadGear=gear } else { settings.unloadGear=gear }
            workspace.manualControls=settings;scheduleSave()
        } catch { self.error=error.localizedDescription }
    }
    @discardableResult func setManualMotionSpeeds(_ values:[String:ProgramSpeed])->Bool {
        guard !manualControlsLocked else { return false }
        for type in ProgramSpeed.types {
            guard let value=values[type],(1...10).contains(value.gear),
                  (0...255).contains(value.acceleration),(0...255).contains(value.speed) else {
                error="手动\(ProgramSpeed.labels[type] ?? type)的档位应为1–10，加速度和速度应为0–255整数"
                return false
            }
        }
        var settings=manualControls;settings.motionSpeeds=values
        workspace.manualControls=settings;scheduleSave();notice="已保存手动通用速度"
        return true
    }
    func mutate(_ change: (inout Program) -> Void) {
        guard !programEditingLocked,let i=workspace.programs.firstIndex(where: { $0.id == selection }) else { return }
        undoHistory.append(workspace.programs[i]);if undoHistory.count>100 { undoHistory.removeFirst() }
        if !redoHistory.isEmpty { redoHistory=[] }
        change(&workspace.programs[i]);invalidateCompilation();scheduleSave()
    }
    func undoEdit() {
        guard canUndo,let i=workspace.programs.firstIndex(where:{ $0.id == selection }),let p=undoHistory.popLast() else { return }
        redoHistory.append(workspace.programs[i]);workspace.programs[i]=p;finishHistoryEdit()
    }
    func redoEdit() {
        guard canRedo,let i=workspace.programs.firstIndex(where:{ $0.id == selection }),let p=redoHistory.popLast() else { return }
        undoHistory.append(workspace.programs[i]);workspace.programs[i]=p;finishHistoryEdit()
    }
    private func finishHistoryEdit() {
        let valid=Set(program?.steps.map(\.id) ?? [])
        stepSelection.ids.formIntersection(valid)
        if !valid.contains(selectedStep ?? "") { selectStep(program?.steps.first?.id) }
        invalidateCompilation();scheduleSave()
    }
    func setField(_ key: String,_ value: Any) {
        guard let id=selectedStep else { return }
        mutate { p in guard let i=p.steps.firstIndex(where: { $0.id == id }) else { return };p.steps[i].raw[key]=value;p.orderConfirmed=false }
    }
    func moveStep(_ delta: Int) {
        let ids=chosenStepIDs;guard !ids.isEmpty else { return }
        mutate { $0.moveSteps(ids:ids,delta:delta) }
    }
    func reorderSteps(ids:Set<String>,to boundary:Int) {
        guard !programEditingLocked,var reordered=program,reordered.reorderSteps(ids:ids,to:boundary) else { return }
        mutate { $0=reordered }
        selectSteps(ids)
        notice="已调整步骤顺序"
    }
    func deleteStep() {
        let ids=chosenStepIDs;guard !programEditingLocked,!ids.isEmpty else { return }
        let index=program?.steps.firstIndex { ids.contains($0.id) } ?? 0
        mutate { $0.steps.removeAll { ids.contains($0.id) };$0.orderConfirmed=false }
        let remaining=program?.steps ?? [];selectStep(remaining.isEmpty ? nil : remaining[min(index,remaining.count-1)].id)
    }
    @discardableResult func copySelectedSteps(copies:Int,afterIndex:Int)->Bool {
        guard !programEditingLocked,var p=program else { return false }
        do { let ids=try p.copySteps(ids:chosenStepIDs,copies:copies,afterIndex:afterIndex);mutate { $0=p };selectSteps(Set(ids));notice="已复制 \(ids.count) 步";return true }
        catch { self.error=error.localizedDescription;return false }
    }
    func pasteSteps(_ originals:[Step]) {
        guard !programEditingLocked,var program=program,!originals.isEmpty else { return }
        let selected=chosenStepIDs
        let insertion=program.steps.lastIndex { selected.contains($0.id) }.map { $0+1 } ?? program.steps.count
        do {
            let ids=try program.insertCopiedSteps(originals,copies:1,at:insertion)
            mutate { $0=program }
            selectSteps(Set(ids));notice="已粘贴 \(ids.count) 步"
        } catch { self.error=error.localizedDescription }
    }
    @discardableResult func changeSelectedPositions(row:Int,column:Int,relative:Bool)->Bool {
        guard !programEditingLocked,var p=program,!chosenStepIDs.isEmpty else { return false }
        do { try p.changePositions(ids:chosenStepIDs,workspace:workspace,row:row,column:column,relative:relative);mutate { $0=p };notice="已更新所选步骤孔位";return true }
        catch { self.error=error.localizedDescription;return false }
    }
    func createProgramFolder(_ name:String,parentID:String?=nil,including children:Set<String>=[]) -> String? {
        guard !programLibraryLocked else { return nil }
        do { let id=try workspace.createProgramFolder(name,parentID:parentID,including:children);scheduleSave();return id }
        catch { self.error=error.localizedDescription;return nil }
    }
    @discardableResult func renameProgramFolder(_ id:String,to name:String) -> Bool {
        guard !programLibraryLocked else { return false }
        do { try workspace.renameProgramFolder(id,to:name);scheduleSave();return true }
        catch { self.error=error.localizedDescription;return false }
    }
    @discardableResult func moveProgramFolder(_ id:String,toParent parent:String?)->Bool {
        guard !programLibraryLocked,workspace.moveProgramFolder(id,toParent:parent) else { return false }
        scheduleSave();return true
    }
    @discardableResult func reorderProgramFolder(_ id:String,relativeTo anchor:String,after:Bool) -> Bool {
        guard !programLibraryLocked,workspace.reorderProgramFolder(id,relativeTo:anchor,after:after) else { return false }
        scheduleSave();return true
    }
    func removeProgramFolder(_ id:String) {
        guard !programLibraryLocked,workspace.removeProgramFolder(id) else { return }
        notice="已移除文件夹，原有内容已移至上一级";scheduleSave()
    }
    @discardableResult func moveProgram(_ id:String,toFolder folderID:String?) -> Bool {
        guard !programLibraryLocked,workspace.moveProgram(id,toFolder:folderID) else { return false }
        scheduleSave();return true
    }
    @discardableResult func arrangePrograms(_ ids:[String],at destination:ProgramLibraryDestination) -> Bool {
        guard !programLibraryLocked,workspace.arrangePrograms(ids,at:destination) else { return false }
        scheduleSave();return true
    }
    func deletePrograms(_ ids:Set<String>,archive:Bool=true) {
        guard !programLibraryLocked,!ids.isEmpty else { return }
        let programs=workspace.programs
        let removed=programs.filter { ids.contains($0.id) }
        guard let first=removed.first else { return }
        let selectionIndex=programs.firstIndex { $0.id==selection }
        for program in removed { _=workspace.removeProgram(program.id,archive:archive) }
        if let index=selectionIndex,ids.contains(programs[index].id) {
            undoHistory=[];redoHistory=[]
            let nextIndex=programs[..<index].filter { !ids.contains($0.id) }.count
            if !workspace.programs.isEmpty { select(workspace.programs[min(nextIndex,workspace.programs.count-1)].id) }
            else { selection=nil;selectStep(nil);invalidateCompilation() }
        }
        notice=removed.count==1 ? "已删除「\(first.name)」" : "已删除 \(removed.count) 个程序";scheduleSave()
    }
    func restoreProgram(_ id:String) {
        guard !programLibraryLocked,let restored=workspace.restoreProgram(id) else { return };select(restored);notice="程序已恢复";scheduleSave()
    }
    func setProgramSpeed(_ type:String,gear:Int) {
        do { let setting=try workspace.checkedSpeedSetting(type,gear:gear);mutate { $0.motionSpeeds[type]=setting } }
        catch { self.error=error.localizedDescription }
    }
    func setProgramSpeedValue(_ type:String,value:Int,acceleration:Bool) {
        guard var setting=program?.motionSpeeds[type] else { return }
        if acceleration { setting.acceleration=value } else { setting.speed=value }
        mutate { $0.motionSpeeds[type]=setting }
    }
    func resetProgramSpeeds() {
        do { let defaults=try workspace.checkedDefaultMotionSpeeds();mutate { $0.motionSpeeds=defaults } }
        catch { self.error=error.localizedDescription }
    }
    func addStep(_ event: Int) {
        guard !programEditingLocked,let program else { return }
        let selected=step
        let added=Step.newAction(event,after:selected ?? program.steps.last,range:programHeadRange,plate:selected?.plate ?? 2)
        let after=selectedStep
        mutate { $0.insert(added,after:after) };selectStep(added.id)
    }
    func duplicateStep() {
        let selected=chosenStepIDs
        let last=program?.steps.lastIndex { selected.contains($0.id) }
        _=copySelectedSteps(copies:1,afterIndex:last.map { $0+1 } ?? 0)
    }
    func ungroupLoop() {
        guard !programEditingLocked,let id=selectedStep,let index=program?.steps.firstIndex(where:{ $0.id == id }) else { return }
        mutate { $0.ungroup(id) };selectStep(program?.steps.indices.contains(index) == true ? program?.steps[index].id : nil)
    }
    func createProgram(name:String,range:Int,table:Int,folderID:String?=nil) {
        guard !programLibraryLocked else { return }
        guard !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { error="请输入程序名称";return }
        var p=Program.blank(name:name.trimmingCharacters(in:.whitespacesAndNewlines),range:range,table:table)
        do { try p.selectTable(table,workspace:workspace);p.motionSpeeds=try workspace.checkedDefaultMotionSpeeds() }
        catch { self.error=error.localizedDescription;return }
        workspace.programs.append(p);workspace.moveProgram(p.id,toFolder:folderID);select(p.id);save();showNewProgram=false
    }
    func duplicatePrograms(_ ids:Set<String>) {
        guard !programLibraryLocked else { return }
        let originals=workspace.programs.filter { ids.contains($0.id) }
        var lastID:String?
        for var program in originals {
            let folder=workspace.programFolderAssignments[program.id]
            program.id=UUID().uuidString;program.name += " · 副本";program.origin="Mac 副本";program.orderConfirmed=false
            program.steps=program.steps.map { $0.copied() }
            workspace.programs.append(program);workspace.moveProgram(program.id,toFolder:folder)
            lastID=program.id
        }
        if let lastID=lastID { select(lastID);save() }
    }
    func createTemplate(kind: String,columns: Int,volume: Double) {
        guard !programLibraryLocked else { return }
        let name=kind == "split" ? (columns == 2 ? "RT-split-4" : "lig-split-13") : (columns == 2 ? "RT-pool-15" : "lig-pool-14")
        guard var p=workspace.programs.first(where: { $0.raw.text("name") == name && $0.origin == "平板导出" }) else { error="当前工作区缺少模板来源方案 \(name)";return }
        guard volume>0,volume<=Double(p.range),volume.isFinite else { error="体积应大于 0 且不超过 \(p.range) µL";return }
        p.id=UUID().uuidString;p.name="\(columns)列 \(kind == "split" ? "Split" : "Pool") · \(formatNumber(volume)) µL";p.origin="Mac 模板 · \(name)";p.orderConfirmed=false
        func updated(_ source:JSONObject)->JSONObject {
            var raw=source
            if raw.integer("event_type")==8 { raw["loop_steps"]=raw.array("loop_steps").map(updated) }
            else if [3,4].contains(raw.integer("event_type")) { raw["dose"]=formatNumber(volume) }
            raw["status"]=0;return raw
        }
        p.steps=p.steps.map { Step(id:UUID().uuidString,raw:updated($0.raw),sourceIndex:$0.sourceIndex) }
        workspace.programs.append(p);select(p.id);save();showTemplate=false
    }
    func createLoop(from: Int,to: Int,count: Int) {
        guard !programEditingLocked,var p=program else { return }
        do {
            let id=try p.group(from:from,to:to,count:count)
            mutate { $0=p };selectStep(id);showLoop=false
        } catch { self.error=error.localizedDescription }
    }
    func saveLoop(children:[Step],count:Int) {
        guard !children.isEmpty,(1...1000).contains(count),children.count*count<=10000 else { error="循环需要至少一步、1–1000 次，展开后不超过 10,000 步";return }
        var raw=selectedRaw;raw["loop_count"]=count;raw["loop_steps"]=children.map(\.raw);selectedRaw=raw;showLoopEditor=false
    }
    func editRaw() { guard let s=step else { return };rawText=pretty(s.raw);showRaw=true }
    func applyRaw() {
        do {
            guard let d=try jsonObject(Data(rawText.utf8)) as? JSONObject,let id=selectedStep else { throw ControlError.invalid("步骤参数需要 JSON 对象") }
            mutate { p in if let i=p.steps.firstIndex(where: { $0.id == id }) { p.steps[i].raw=d;p.orderConfirmed=false } };showRaw=false
        } catch { self.error=error.localizedDescription }
    }
    func importData() {
        guard !manualControlsLocked else { return }
        let panel=NSOpenPanel();panel.canChooseDirectories=true;panel.canChooseFiles=true;panel.allowsMultipleSelection=false;panel.message="选择原 APP 的 dataJson 文件夹，或本软件导出的工作区 JSON"
        guard panel.runModal() == .OK,let url=panel.url,!manualControlsLocked else { return }
        do {
            var imported:Workspace
            if url.hasDirectoryPath { imported=try Workspace.load(directory:url) }
            else {
                guard let d=try jsonObject(Data(contentsOf:url)) as? JSONObject,d.text("format")=="9210-mac-workspace-v1" else { throw ControlError.invalid("请选择本软件导出的完整工作区 JSON，或 dataJson 文件夹") }
                imported=try Workspace.restore(d);imported.source=url.path
            }
            try flush()
            // Preserve the prior local workspace before replacing the editable copy.
            if FileManager.default.fileExists(atPath:dataDirectory.appendingPathComponent("workspace.json").path) {
                try FileManager.default.copyItem(at:dataDirectory.appendingPathComponent("workspace.json"),to:dataDirectory.appendingPathComponent("workspace-backup-\(UUID().uuidString).json"))
            }
            imported.seedProgramSpeeds()
            if imported.manualControls==nil { imported.manualControls=ManualControlSettings.defaults(workspace:imported) }
            imported.seedManualSpeeds()
            workspace=imported;workspaceIdentity=UUID();selection=nil;selectStep(nil);undoHistory=[];redoHistory=[];invalidateCompilation()
            if let id=imported.programs.first?.id { select(id) };save()
        } catch { self.error="导入失败：\(error.localizedDescription)" }
    }
    func exportData() {
        let panel=NSSavePanel();panel.allowedContentTypes=[.json];panel.nameFieldStringValue="9210-Mac-工作区.json"
        guard panel.runModal() == .OK,let url=panel.url else { return }
        do { try jsonData(workspace.saved).write(to:url,options:.atomic);notice="工作区已导出" }
        catch { self.error=error.localizedDescription }
    }
    func exportPrograms(_ ids:Set<String>,name:String?) {
        guard !programLibraryLocked,!ids.isEmpty else { return }
        do {
            let data=try workspace.exportPrograms(ids)
            let panel=NSSavePanel()
            panel.title="导出程序";panel.allowedContentTypes=[.json]
            let fileName=(name ?? "9210-程序").replacingOccurrences(of:"/",with:"-")
            panel.nameFieldStringValue=fileName+".json"
            guard panel.runModal() == .OK,let url=panel.url else { return }
            try data.write(to:url,options:.atomic)
            notice="已导出 \(ids.count) 个程序"
        } catch { self.error="导出程序失败：\(error.localizedDescription)" }
    }
    // Serialize behind queued saves. Publish the new model only after the atomic
    // disk write succeeds, so a failed CLI request leaves the editor intact.
    func commitProgramImport(_ next:Workspace,selecting id:String,backup:Bool,undoable:Bool=false,preserveEditor:Bool=false) throws -> URL? {
        let prior = undoable && backup && selection==id ? program : nil
        let backupURL=backup ? dataDirectory.appendingPathComponent("workspace-backup-\(UUID().uuidString).json") : nil
        if let backupURL { try writer.writeAndWait(workspace.saved(selecting:selection),to:backupURL) }
        try writer.writeAndWait(next.saved(selecting:id),to:dataDirectory.appendingPathComponent("workspace.json"))
        saveTask?.cancel()
        saveTask=nil
        saveRevision+=1
        workspace=next
        if preserveEditor {
            saveStatus="已保存 · 自动保存开启"
            return backupURL
        }
        selection=id
        selectStep(program?.steps.first?.id)
        if let prior {
            undoHistory.append(prior)
            if undoHistory.count>100 { undoHistory.removeFirst() }
        } else { undoHistory=[] }
        redoHistory=[]
        invalidateCompilation()
        saveStatus="已保存 · 自动保存开启"
        return backupURL
    }
    func importPrograms() {
        guard !programLibraryLocked else { return }
        let panel=NSOpenPanel()
        panel.title="导入程序";panel.allowedContentTypes=[.json]
        panel.canChooseDirectories=false;panel.allowsMultipleSelection=false
        panel.message="选择程序导出的 JSON 文件。导入的程序会添加到当前列表。"
        guard panel.runModal() == .OK,let url=panel.url,!programLibraryLocked else { return }
        do {
            let imported=try workspace.importPrograms(Data(contentsOf:url))
            if let first=imported.ids.first { select(first) }
            notice="已导入 \(imported.ids.count) 个程序"
            if !imported.addedTableNames.isEmpty {
                notice+=" · 已添加板位组合"
                let alert=NSAlert()
                alert.alertStyle = .informational
                alert.messageText="已导入程序和板位组合"
                alert.informativeText="新增板位组合：\(imported.addedTableNames.joined(separator:"、"))。实机运行前请在「位置／底板」核对台面坐标。"
                alert.addButton(withTitle:"知道了")
                alert.runModal()
            }
        } catch { self.error="导入程序失败：\(error.localizedDescription)" }
    }
    private func persistRun() async throws {
        guard let run=run,let file=runFile else { return }
        try await withCheckedThrowingContinuation { (c:CheckedContinuation<Void,Error>) in writer.write(run,to:file) { error in if let error=error { c.resume(throwing:error) } else { c.resume() } } }
    }
    private func checkpoint() async throws { while paused { try await Task.sleep(nanoseconds:100_000_000) };try Task.checkCancellation() }
    func runStep(_ id:String) {
        guard !manualControlsLocked,program?.steps.contains(where:{ $0.id==id }) == true else { return }
        selectSteps([id])
        start(selectedOnly:true)
    }
    func start(selectedOnly:Bool=false) {
        guard var p=program else { return }
        if selectedOnly { guard let step=step else { return };p.steps=[step];p.name += " · 所选步骤" }
        startExecution(p,selectedOnly:selectedOnly,quickRun:nil)
    }
    /// A quick run owns an independent program snapshot and never selects or saves a library entry.
    func startQuickRun(_ program:Program,metadata:JSONObject) {
        startExecution(program,selectedOnly:false,quickRun:metadata)
    }
    private func startExecution(_ p:Program,selectedOnly:Bool,quickRun:JSONObject?) {
        guard !manualControlsLocked else { return }
        let executionCompiler=compiler
        if let quickRun {
            guard workspaceLoadedSafely else { error="工作区读取失败，无法使用快捷运行";return }
            guard !p.id.isEmpty,!workspace.programs.contains(where:{ $0.id==p.id }) else {
                error="快捷运行需要独立的临时程序";return
            }
            guard JSONSerialization.isValidJSONObject(quickRun) else { error="无法记录快捷运行参数";return }
            let issues=executionCompiler.workspace.preflight(p)
            guard issues.isEmpty else { error=issues.joined(separator:"\n");return }
        }
        let snapshot:[CompiledStep]
        do {
            snapshot=try executionCompiler.compile(p)
            if quickRun==nil { compiled=snapshot;compileError=nil }
        } catch {
            if quickRun==nil { compileError=error.localizedDescription }
            self.error=error.localizedDescription;return
        }
        guard !snapshot.isEmpty else { error="方案没有可执行步骤";return }
        let live=mode == "hardware"
        if live {
            guard bluetooth.ready else { showDevice=true;return }
            guard manualFault==nil,!bluetooth.uncertain else { error="设备坐标状态未同步，请先复位并读取位置";return }
        }
        let id=UUID().uuidString
        let scope=quickRun != nil ? "quick" : (selectedOnly ? "step" : "program")
        do {
            let dir=dataDirectory.appendingPathComponent("runs",isDirectory:true);try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
            runFile=dir.appendingPathComponent((quickRun==nil ? "":"quick-")+id+".json")
            run=["id":id,"mode":mode,"started":ISO8601DateFormatter().string(from:Date()),"state":"running","scope":scope,"program":p.saved,"tables":executionCompiler.workspace.tables,"configurationSHA256":try fingerprint(executionCompiler.workspace.tables),"compiled":snapshot.map(\.saved),"completed":0,"responses":[]]
            if let quickRun { run?["quickRun"]=quickRun }
        } catch { self.error="运行快照保存失败，未启动：\(error.localizedDescription)";return }
        runningCompiled=snapshot;isRunningSingleStep=selectedOnly;isRunning=true;paused=false;progress=0;currentIndex=0;phase=live ? "运行中" : "模拟运行";notice="";log("运行",p.name+" · "+(live ? "工作站" : "模拟 / 等待按实际时间"))
        task=Task {
            do {
                try await self.persistRun()
                for (i,c) in snapshot.enumerated() {
                    try await self.checkpoint();self.currentIndex=i
                    if c.step.event==9 {
                        let request=try SegmentedAspirationRequest.parse(c.step.raw,range:p.range,compiler:executionCompiler)
                        let record=try await self.runSegmentedAspiration(request,live:live,xy:[c.fields["xPos"]!,c.fields["yPos"]!],executionCompiler:executionCompiler) { done,total,_ in
                            self.phase="分段下降吸液 · \(done)/\(total) 段"
                        }
                        var responses=self.run?["responses"] as? [JSONObject] ?? []
                        responses.append(["index":i,"segmentedActionID":record.text("id"),"state":record.text("state")]);self.run?["responses"]=responses
                    } else if let bytes=c.bytes {
                        if let blowout=c.deferredBlowout {
                            var response:JSONObject
                            do {
                                response=try await self.runDeferredBlowout(blowout,primary:bytes,timeout:c.timeoutSeconds,live:live)
                            } catch {
                                if live { await self.liquidActionInterrupted(error) }
                                throw error
                            }
                            response["index"]=i
                            var responses=self.run?["responses"] as? [JSONObject] ?? []
                            responses.append(response);self.run?["responses"]=responses
                            self.phase=self.paused ? "暂停后续步骤" : live ? "运行中" : "模拟运行"
                        } else if live {
                            let reply=try await self.bluetooth.request(bytes,timeoutSeconds:c.timeoutSeconds)
                            var response:JSONObject=["index":i,"hex":reply.data.hex,"at":ISO8601DateFormatter().string(from:Date())]
                            if c.completionLiftZ != nil && (c.step.event<=2 || (snapshot[(i+1)...].first { $0.step.event != 7 }?.fields["frontAirPos"] ?? 0)>0) {
                                do {
                                    let positions=try await self.readPositions().map(Int.init)
                                    _=try c.checkedLiftZ(positions:positions)
                                    response["positions"]=positions
                                } catch {
                                    await self.liquidActionInterrupted(error)
                                    throw error
                                }
                            }
                            var responses=self.run?["responses"] as? [JSONObject] ?? [];responses.append(response);self.run?["responses"]=responses
                        } else {
                            self.log("模拟 TX",bytes.hex);try await Task.sleep(nanoseconds:450_000_000)
                        }
                    }
                    if c.hostWaitMS>0 {
                        let timing=try await self.runHostWait(c)
                        var responses=self.run?["responses"] as? [JSONObject] ?? []
                        if let last=responses.indices.last,responses[last].integer("index")==i {
                            responses[last]["timing"]=timing
                        } else {
                            responses.append(["index":i,"timing":timing])
                        }
                        self.run?["responses"]=responses
                        self.phase=self.paused ? "暂停后续步骤" : live ? "运行中" : "模拟运行"
                    }
                    try Task.checkCancellation();self.progress=Double(i+1)/Double(snapshot.count);self.run?["completed"]=i+1;try await self.persistRun()
                }
                self.phase="已完成";self.run?["state"]="complete";self.log("完成",p.name)
            } catch ControlError.stopped { self.phase="已停止";self.run?["state"]="stopped" }
            catch is CancellationError { self.phase="已停止";self.run?["state"]="stopped" }
            catch { self.phase="运行失败";self.run?["state"]=live ? "uncertain" : "failed";self.run?["error"]=error.localizedDescription;self.error=error.localizedDescription;self.log("错误",error.localizedDescription) }
            self.run?["finished"]=ISO8601DateFormatter().string(from:Date())
            do { try await self.persistRun() } catch { self.error="运行记录写入失败：\(error.localizedDescription)" }
            // A temporary action index must never point at the editor's compiled steps.
            if quickRun != nil { self.currentIndex = -1 }
            self.isRunning=false;self.isRunningSingleStep=false;self.runningCompiled=[];self.paused=false;self.task=nil
        }
    }
    func togglePause() { guard isRunning,!isRunningSingleStep else { return };paused.toggle();phase=paused ? "暂停后续步骤" : (mode == "hardware" ? "运行中" : "模拟运行") }
    func stop() {
        guard !isStopping else { return }
        manualLiftZ=nil
        let hardware=(mode=="hardware" || manualUsesHardware) && bluetooth.ready
        isStopping=hardware
        task?.cancel();paused=false
        manualTask?.cancel()
        if hardware {
            Task {
                defer { isStopping=false }
                do { try await bluetooth.stop();notice="停止指令已完成" }
                catch ControlError.stopped {} catch { self.error=error.localizedDescription }
            }
        }
    }
    func jog(direction:Int,distance:String) {
        performManual { commands,positions in try commands.plannedJog(direction:direction,distance:distance,positions:positions) }
    }
    func moveToPlate(tableID:Int,number:Int) {
        performManual { commands,positions in try commands.plateMove(tableID:tableID,number:number,positions:positions) }
    }
    private func persistManualRecord(_ record:JSONObject,to file:URL) async throws {
        try await withCheckedThrowingContinuation { (c:CheckedContinuation<Void,Error>) in
            writer.write(record,to:file) { error in if let error=error { c.resume(throwing:error) } else { c.resume() } }
        }
    }
    private func timedWait(_ stage:String,milliseconds:Int,pausable:Bool=false) async throws -> Double {
        let seconds=String(format:"%.8g",Double(milliseconds)/1000)
        let message="\(stage) \(seconds) 秒"
        if isRunning { phase=message } else { manualStatus=message }
        log("计时",message)
        let elapsed:Double
        if pausable {
            elapsed=try await StationTiming.wait(milliseconds:milliseconds,pauses:{ self.waitPauses })
        } else {
            elapsed=try await StationTiming.wait(milliseconds:milliseconds)
        }
        log("计时","\(stage)结束 · 设定 \(milliseconds) ms · 实测 \(String(format:"%.3f",elapsed)) ms")
        return elapsed
    }
    private func runHostWait(_ command:CompiledStep) async throws -> JSONObject {
        let standalone=command.step.event==7
        let elapsed=try await timedWait(standalone ? "等待" : "完成后悬停",milliseconds:command.hostWaitMS,pausable:standalone)
        return ["waitMS":command.hostWaitMS,"actualWaitMS":elapsed]
    }
    private func runDeferredBlowout(_ plan:DeferredBlowout,primary:Data,timeout:Double,live:Bool) async throws -> JSONObject {
        let positions:(() async throws -> [Int32])? = live ? { try await self.readPositions() } : nil
        let showStage:(String)->Void = { stage in
            if self.isRunning { self.phase=stage }
            else { self.manualStatus=stage }
            self.log("吹样流程",stage)
        }
        let result=try await plan.execute(primary:primary,timeout:timeout,readPositions:positions,send:{ stage,bytes,limit in
            showStage(stage)
            var response:JSONObject=["stage":stage,"txHex":bytes.hex,"at":ISO8601DateFormatter().string(from:Date())]
            if live {
                let reply=try await self.bluetooth.request(bytes,timeoutSeconds:limit)
                response["hex"]=reply.data.hex
            } else {
                self.log("模拟 TX",bytes.hex)
                try await Task.sleep(nanoseconds:150_000_000)
            }
            return response
        },wait:{ stage,milliseconds in
            try await self.timedWait(stage,milliseconds:milliseconds)
        })
        if !live {
            simulatedPositions[0]=Int32(plan.holdXYZ[0])
            simulatedPositions[1]=Int32(plan.holdXYZ[1])
            simulatedPositions[2]=Int32(plan.finalZ)
        }
        return result
    }
    private func liquidActionInterrupted(_ error:Error) async {
        manualFault="液体动作中断，设备状态未同步，请复位";bluetooth.uncertain=true
        if !(error is CancellationError),bluetooth.ready,!isStopping {
            if case ControlError.stopped=error {} else {
                isStopping=true;try? await bluetooth.stop();isStopping=false;bluetooth.uncertain=true
            }
        }
    }
    func executeManualLiquid(_ event:Int) {
        guard !manualControlsLocked else { return }
        let live=mode=="hardware",settings=manualControls
        if live {
            guard bluetooth.ready else { showDevice=true;return }
            guard manualFault==nil,!bluetooth.uncertain else { error="设备坐标状态未同步，请先复位并读取位置";return }
        }
        let command:CompiledStep,initialRecord:JSONObject
        do {
            command=try compiler.compileManualLiquid(event:event,raw:settings.liquidRaw(event:event,workspace:workspace),settings:settings,previousLiftZ:manualLiftZ)
            initialRecord=["id":UUID().uuidString,"mode":mode,"kind":"manual-liquid","event":event,
                           "started":ISO8601DateFormatter().string(from:Date()),"state":"running",
                           "settings":settings.saved,"tables":workspace.tables,
                           "configurationSHA256":try fingerprint(workspace.tables),"compiled":command.saved,
                           "timeoutSeconds":command.timeoutSeconds]
        } catch { self.error=error.localizedDescription;return }
        guard let bytes=command.bytes else { return }
        let title=[3:"吸液",4:"放液",5:"混匀"][event] ?? "液体操作"
        let table=workspace.worktable(settings.tableID)
        let summary="\(title) · \(table.text("NickName","台面 \(settings.tableID)")) · \(command.step.detail) · \(command.step.displayDose)"
        let file=dataDirectory.appendingPathComponent("manual-actions/"+initialRecord.text("id")+".json")
        manualBusy=true;manualUsesHardware=live;manualStatus=summary+" · 准备执行"
        manualTask=Task {
            var record=initialRecord,sent=false
            defer { manualBusy=false;manualUsesHardware=false;manualTask=nil }
            do {
                try await persistManualRecord(record,to:file)
                try Task.checkCancellation()
                log(live ? "手动操作" : "模拟手动",summary)
                manualStatus=summary+(live ? " · 等待完成" : " · 模拟中")
                if let blowout=command.deferredBlowout {
                    sent=live
                    let response=try await runDeferredBlowout(blowout,primary:bytes,timeout:command.timeoutSeconds,live:live)
                    record["response"]=response
                    record["positions"]=live ? response["positions"] : simulatedPositions.map(Int.init)
                    if !live { record["simulatedXYZUpdated"]=true;record["liquidDeliverySimulated"]=false }
                } else if live {
                    sent=true
                    let reply=try await bluetooth.request(bytes,timeoutSeconds:command.timeoutSeconds)
                    record["response"]=["hex":reply.data.hex,"at":ISO8601DateFormatter().string(from:Date())]
                    try Task.checkCancellation()
                    let positions=try await readPositions()
                    record["positions"]=positions.map(Int.init)
                    log("手动位置","\(title)完成后步数 \(positions)")
                } else {
                    log("模拟 TX",bytes.hex)
                    try await Task.sleep(nanoseconds:450_000_000)
                    try Task.checkCancellation()
                    // This checks command flow, not liquid delivery or plunger inventory.
                    // Wall-assisted dispense paths have not been simulated here.
                    if event != 4 || (command.fields["trappingType"] ?? 0)==0 {
                        simulatedPositions[0]=Int32(command.fields["xPos"] ?? 0)
                        simulatedPositions[1]=Int32(command.fields["yPos"] ?? 0)
                        let finalZKey=event==3 ? "completedImbibingPos" : event==4 ? "zTrappingPos" : "mixWellCompletedImbibingZPos"
                        simulatedPositions[2]=Int32(command.fields[finalZKey] ?? 0)
                        record["simulatedXYZUpdated"]=true
                    } else { record["simulatedXYZUpdated"]=false }
                    record["positions"]=simulatedPositions.map(Int.init)
                    record["liquidDeliverySimulated"]=false
                }
                if command.hostWaitMS>0 { record["timing"]=try await runHostWait(command) }
                try Task.checkCancellation()
                if live || record["simulatedXYZUpdated"] as? Bool == true {
                    manualLiftZ=try command.checkedLiftZ(positions:record["positions"] as? [Int] ?? [])
                }
                record["state"]="complete";manualStatus=summary+(live ? " · 已完成" : " · 模拟完成");notice=manualStatus
            } catch {
                if live,sent { await liquidActionInterrupted(error) }
                let stopped=error is CancellationError || { if case ControlError.stopped=error { return true };return false }()
                record["state"]=live && sent ? "uncertain" : stopped ? "stopped" : "failed"
                record["error"]=error.localizedDescription;manualStatus=summary+(stopped ? " · 已停止" : " · 未完成")
                log("手动操作中止",error.localizedDescription)
                if !stopped { self.error=error.localizedDescription }
            }
            record["finished"]=ISO8601DateFormatter().string(from:Date())
            do { try await persistManualRecord(record,to:file) }
            catch { self.error="手动记录保存失败：\(error.localizedDescription)" }
        }
    }
    func executeManualTip(_ event:Int) {
        guard !manualControlsLocked else { return }
        let live=mode=="hardware",settings=manualControls
        if live {
            guard bluetooth.ready else { showDevice=true;return }
            guard manualFault==nil,!bluetooth.uncertain else { error="设备坐标状态未同步，请先复位并读取位置";return }
        }
        let command:CompiledStep,initialRecord:JSONObject
        do {
            command=try compiler.compileManualTip(event:event,settings:settings)
            initialRecord=["id":UUID().uuidString,"mode":mode,"kind":"manual-tip","started":ISO8601DateFormatter().string(from:Date()),"state":"running","settings":settings.saved,"tables":workspace.tables,"configurationSHA256":try fingerprint(workspace.tables),"compiled":command.saved]
        } catch { self.error=error.localizedDescription;return }
        guard let bytes=command.bytes else { return }
        let title=event==1 ? "插枪头" : "卸枪头"
        let table=workspace.worktable(settings.tableID),material=table.array("WorkTablets")[command.step.plate-1].object("Material")
        let row=command.step.raw.integer("x_axis"),column=command.step.raw.integer("y_axis")
        let range="\(WellAddress.label(row:row,column:column)) → \(WellAddress.label(row:material.integer("HoleRow")-1,column:material.integer("HoleColum")-1))"
        let summary="\(title) · \(table.text("NickName","台面 \(settings.tableID)")) · T\(command.step.plate) · \(range) · \(material.integer("HoleColum")-column) 排／\(command.step.holes.count) 孔 · 手动通用速度"
        let file=dataDirectory.appendingPathComponent("manual-actions/"+initialRecord.text("id")+".json")
        manualBusy=true;manualUsesHardware=live;manualStatus=summary+" · 准备执行"
        manualTask=Task {
            var record=initialRecord,sent=false
            defer { manualBusy=false;manualUsesHardware=false;manualTask=nil }
            do {
                // Keep a reproducible command/configuration snapshot before any hardware action.
                try await persistManualRecord(record,to:file)
                try Task.checkCancellation()
                log(live ? "手动操作" : "模拟手动",summary)
                manualStatus=summary+(live ? " · 等待完成" : " · 模拟中")
                if live {
                    sent=true
                    let reply=try await bluetooth.request(bytes,timeoutSeconds:90)
                    record["response"]=["hex":reply.data.hex,"at":ISO8601DateFormatter().string(from:Date())]
                    let positions=try await readPositions()
                    record["positions"]=positions.map(Int.init)
                    log("手动位置","\(title)完成后步数 \(positions)")
                } else {
                    log("模拟 TX",bytes.hex)
                    try await Task.sleep(nanoseconds:450_000_000)
                    try Task.checkCancellation()
                    // Simulated end pose only; real tip actions use their completion reply, not the working depth.
                    simulatedPositions[0]=Int32(command.fields["xPos"] ?? 0)
                    simulatedPositions[1]=Int32(command.fields["yPos"] ?? 0)
                    simulatedPositions[2]=Int32(command.fields["zUpPos"] ?? 0)
                }
                try Task.checkCancellation()
                manualLiftZ=try command.checkedLiftZ(positions:live ? record["positions"] as? [Int] ?? [] : simulatedPositions.map(Int.init))
                record["state"]="complete";manualStatus=summary+(live ? " · 已完成" : " · 模拟完成");notice=manualStatus
            } catch {
                if live,sent {
                    manualFault="手动动作中断，设备状态未同步，请复位";bluetooth.uncertain=true
                    if !(error is CancellationError),bluetooth.ready,!isStopping {
                        if case ControlError.stopped=error {} else { isStopping=true;try? await bluetooth.stop();isStopping=false;bluetooth.uncertain=true }
                    }
                }
                let stopped=error is CancellationError || { if case ControlError.stopped=error { return true };return false }()
                record["state"]=live && sent ? "uncertain" : stopped ? "stopped" : "failed"
                record["error"]=error.localizedDescription;manualStatus=summary+(stopped ? " · 已停止" : " · 未完成")
                log("手动操作中止",error.localizedDescription)
                if !stopped { self.error=error.localizedDescription }
            }
            record["finished"]=ISO8601DateFormatter().string(from:Date())
            do { try await persistManualRecord(record,to:file) }
            catch { self.error="手动记录保存失败：\(error.localizedDescription)" }
        }
    }
    func addSegmentedAspirationToProgram(_ request:SegmentedAspirationRequest) {
        guard !manualControlsLocked,let program=program else { error="请先选择或创建程序";return }
        guard program.range==request.range else { error="当前程序为 \(program.range) µL，请选同量程程序再添加";return }
        guard program.worktableID==manualControls.tableID else { error="当前程序与手动操作的板位组合不同，请先为程序选择同一组合";return }
        do {
            let added=try compiler.compileManualSegmentedAspiration(request,settings:manualControls).step
            _ = try compiler.compile(added,program:program)
            mutate { $0.insert(added,after:selectedStep) };selectStep(added.id);notice="已加入当前程序，沿用所选板位与孔位"
        } catch { self.error=error.localizedDescription }
    }
    func executeSegmentedAspiration(_ request:SegmentedAspirationRequest) {
        guard !manualControlsLocked else { return }
        let live=mode=="hardware"
        if live {
            guard bluetooth.ready else { showDevice=true;return }
            guard manualFault==nil,!bluetooth.uncertain else { error="设备坐标状态未同步，请先复位";return }
        }
        let settings=manualControls,coordinate:CompiledStep
        do { coordinate=try compiler.compileManualSegmentedAspiration(request,settings:settings) }
        catch { self.error=error.localizedDescription;return }
        manualBusy=true;manualUsesHardware=live;manualStatus="分段下降吸液 · 正常速度定位到起始 Z \(formatNumber(request.startZMM)) mm…"
        manualTask=Task {
            defer { manualBusy=false;manualUsesHardware=false;manualTask=nil }
            do {
                _ = try await runSegmentedAspiration(request,live:live,xy:[coordinate.fields["xPos"]!,coordinate.fields["yPos"]!],manualSettings:settings) { done,total,_ in
                    self.manualStatus="分段下降吸液 · \(done)/\(total) 段"
                }
                manualStatus=live ? "分段下降吸液 · 已完成，Z 已回到 0" : "分段下降吸液 · 模拟完成，Z 已回到 0";notice=manualStatus
            } catch is CancellationError { manualStatus="分段下降吸液 · 已停止" }
            catch ControlError.stopped { manualStatus="分段下降吸液 · 已停止" }
            catch { manualStatus="分段下降吸液 · 未完成";self.error=error.localizedDescription }
        }
    }
    /// One executor serves manual and program actions. Positioning to a program
    /// well raises Z first; calibrated aspiration totals are split only once.
    private func runSegmentedAspiration(_ request:SegmentedAspirationRequest,live:Bool,xy:[Int]?=nil,manualSettings:ManualControlSettings?=nil,executionCompiler:Compiler?=nil,
        onProgress:@escaping (Int,Int,[Int32])->Void) async throws -> JSONObject {
        try Task.checkCancellation()
        let snapshotCompiler=executionCompiler ?? compiler
        let commands=ManualCommands(compiler:snapshotCompiler)
        let before=live ? try await readPositions() : simulatedPositions
        var positioned=before,navigation:[ManualMotionPlan]=[]
        if let xy=xy {
            guard xy.count==2,xy.allSatisfy({ $0>=0 && $0<=Int(Int32.max) }) else { throw ControlError.invalid("程序孔位坐标无效") }
            if Int(before[0]) != xy[0] || Int(before[1]) != xy[1] {
                func appendNavigation(_ coordinates:[Int]) throws {
                    var target=positioned;for axis in 0..<3 { target[axis]=Int32(coordinates[axis]) }
                    navigation.append(try commands.segmentedPositioning(coordinates,positions:positioned));positioned=target
                }
                // Cached Z0 may come from a still-running 0102. Establish a
                // completed Z0 movement before changing XY in either case.
                try appendNavigation([Int(before[0]),Int(before[1]),0])
                try appendNavigation([xy[0],xy[1],0])
            }
        }
        let plan=try commands.segmentedAspiration(request,positions:positioned)
        let id=UUID().uuidString,file=dataDirectory.appendingPathComponent("manual-actions/"+id+".json")
        var record:JSONObject=["id":id,"kind":"segmented-aspiration","mode":live ? "hardware" : "simulation","state":"running",
            "started":ISO8601DateFormatter().string(from:Date()),"tables":snapshotCompiler.workspace.tables,"configurationSHA256":try fingerprint(snapshotCompiler.workspace.tables),
            "initialPositions":before.map(Int.init),"positioning":navigation.map { ["hex":$0.bytes.hex,"target":$0.target.map(Int.init)] },"plan":plan.saved]
        if let manualSettings=manualSettings { record["manualSettings"]=manualSettings.saved }
        try await persistManualRecord(record,to:file)
        var sent=false,writes:[JSONObject]=[],samples:[JSONObject]=[],failure:Error?
        var pauseDurations:[Double]=[]
        // Zero-dose positioning can reuse identical bytes with a different live
        // plunger origin (e.g. start Z0 and final Z0). Consume the ordered plan.
        let simulationFrames=navigation.map { ($0.bytes,$0.target) }+[(plan.seek.bytes,plan.seek.target)]
            + plan.segments.map { ($0.bytes,$0.target) }+[(plan.returnToZero.bytes,plan.finalTarget)]
        var simulationFrameIndex=0
        let executeFrame:(Data) async throws -> Void = { bytes in
            try Task.checkCancellation()
            writes.append(["hex":bytes.hex,"simulation":!live,"at":ISO8601DateFormatter().string(from:Date())])
            if live {
                sent=true
                let reply=try await self.bluetooth.request(bytes,timeoutSeconds:600)
                writes[writes.count-1]["replyHex"]=reply.data.hex
            } else {
                self.log("模拟 TX",bytes.hex)
                guard simulationFrames.indices.contains(simulationFrameIndex),simulationFrames[simulationFrameIndex].0==bytes else { throw ControlError.invalid("模拟动作与计划顺序不符") }
                self.simulatedPositions=simulationFrames[simulationFrameIndex].1;simulationFrameIndex+=1
                try await Task.sleep(nanoseconds:40_000_000)
            }
        }
        let positions:() async throws -> [Int32] = {
            let value=live ? try await self.readPositions() : self.simulatedPositions
            samples.append(["at":ISO8601DateFormatter().string(from:Date()),"positions":value.map(Int.init)])
            return value
        }
        do {
            try Task.checkCancellation();log("分段吸液",plan.summary)
            for movement in navigation {
                try await executeFrame(movement.bytes);try Task.checkCancellation()
                let actual=try await positions()
                guard actual.count==4,(0..<4).allSatisfy({ abs(Int64(actual[$0])-Int64(movement.target[$0]))<=2 }) else { throw ControlError.invalid("程序孔位定位回读不符，未开始分段吸液") }
            }
            let executor=SegmentedAspirationExecutor(requestCompletion:executeFrame,readPositions:positions,
                pause:{ ms in
                    let elapsed=try await StationTiming.wait(milliseconds:ms)
                    pauseDurations.append(elapsed)
                },onProgress:onProgress,
                onReturnToZero:{
                    if self.isRunning { self.phase="分段下降吸液 · 正在回到 Z0…" }
                    else { self.manualStatus="分段下降吸液 · 正在回到 Z0…" }
                })
            let final=try await executor.execute(plan)
            record["positions"]=final.map(Int.init);record["state"]="complete"
        } catch {
            failure=error
            let cancelled=error is CancellationError || { if case ControlError.stopped=error { return true };return false }()
            record["state"]=live && sent ? "uncertain" : cancelled ? "stopped" : "failed";record["error"]=error.localizedDescription
            if !live { record["positions"]=simulatedPositions.map(Int.init) }
            if live,sent {
                manualFault="分段吸液中断，设备状态未同步，请复位";bluetooth.uncertain=true
                if !cancelled,bluetooth.ready,!isStopping {
                    isStopping=true;try? await bluetooth.stop();isStopping=false;bluetooth.uncertain=true
                }
            }
        }
        record["actualPausesMS"]=pauseDurations
        record["writes"]=writes;record["positionsReadback"]=samples;record["finished"]=ISO8601DateFormatter().string(from:Date())
        do { try await persistManualRecord(record,to:file) } catch { if failure==nil { failure=error } }
        if let failure=failure { throw failure }
        return record
    }
    private func readPositions() async throws -> [Int32] {
        try Task.checkCancellation()
        let reply=try await bluetooth.request(Wire.query(true),timeoutSeconds:8)
        try Task.checkCancellation()
        guard let values=reply.positions,values.count==4 else { throw ControlError.invalid("未收到有效位置回包") }
        return values
    }
    private func performManual(_ makePlan:@escaping (ManualCommands,[Int32]) throws -> ManualMotionPlan) {
        guard !isRunning,!manualBusy,!isStopping,!bluetooth.busy else { return }
        let live=mode=="hardware",commands=ManualCommands(compiler:compiler)
        if live {
            guard bluetooth.ready else { showDevice=true;return }
            guard manualFault==nil,!bluetooth.uncertain else { error="设备坐标状态未同步，请先复位并读取位置";return }
        }
        manualBusy=true;manualUsesHardware=live;manualStatus=live ? "正在读取移动前位置…" : "正在模拟移动…"
        manualTask=Task {
            var sent=false
            defer { manualBusy=false;manualUsesHardware=false;manualTask=nil }
            do {
                let before=live ? try await readPositions() : simulatedPositions
                let plan=try makePlan(commands,before)
                try Task.checkCancellation()
                log(live ? "手动移动" : "模拟移动",plan.summary+" · 起始步数 \(before) · 目标步数 \(plan.target)")
                manualStatus=plan.summary+" · 等待到位"
                if !live {
                    log("模拟 TX",plan.bytes.hex);simulatedPositions=plan.target
                    manualStatus=plan.summary+" · 模拟到位";notice=manualStatus;return
                }
                sent=true
                let executor=ManualMotionExecutor(requestCompletion:{ bytes in _ = try await self.bluetooth.request(bytes,timeoutSeconds:60) },sendOnly:{ bytes in try await self.bluetooth.sendOnly(bytes) },readPositions:{ try await self.readPositions() },onPosition:{ values in self.log("位置核对","目标 \(plan.target) · 回读 \(values)") })
                _ = try await executor.execute(plan)
                manualStatus=plan.summary+" · 已读回到位";notice=manualStatus
            } catch {
                if live,sent {
                    manualFault="移动后坐标未同步，请复位"
                    if !(error is CancellationError),bluetooth.ready,!isStopping {
                        if case ControlError.stopped=error {} else {
                            isStopping=true;try? await bluetooth.stop();isStopping=false
                        }
                    }
                    bluetooth.uncertain=true
                }
                manualStatus="移动未完成";log("手动移动中止",error.localizedDescription)
                if error is CancellationError {} else if case ControlError.stopped=error {} else { self.error=error.localizedDescription }
            }
        }
    }
    var positionMM:[Double] { ManualCommands(compiler:compiler).positionMM(mode=="simulation" ? simulatedPositions : bluetooth.positions) }
    func query(_ position: Bool) {
        guard !isRunning,!manualBusy,!isStopping,!bluetooth.busy,bluetooth.ready else { return }
        manualBusy=true;manualUsesHardware=true;manualStatus=position ? "正在读取当前位置…" : "正在读取设备信息…"
        manualTask=Task {
            defer { manualBusy=false;manualUsesHardware=false;manualTask=nil }
            do {
                try Task.checkCancellation()
                let frame=try await bluetooth.request(Wire.query(position),timeoutSeconds:8)
                try Task.checkCancellation()
                notice=position ? "已读取当前位置" : "设备信息：\(Data(frame.payload).hex)";manualStatus=notice
            } catch ControlError.stopped { manualStatus="查询已停止" }
            catch is CancellationError { manualStatus="查询已停止" }
            catch { manualStatus="查询未完成";self.error=error.localizedDescription }
        }
    }
    func resetDevice() {
        guard canReset else { return }
        let live=mode=="hardware"
        isResetting=true;manualBusy=true;manualUsesHardware=live
        if live { manualFault="复位尚未完成" }
        manualStatus=live ? "工作站复位中…" : "正在模拟复位…"
        manualTask=Task {
            var completed=false
            defer {
                manualBusy=false;isResetting=false;manualUsesHardware=false;manualTask=nil
                if completed { showResetCompletion() }
            }
            do {
                try Task.checkCancellation()
                if !live {
                    log("模拟 TX",try Wire.frame(payload:[1,1]).hex)
                    try await Task.sleep(nanoseconds:250_000_000)
                    try Task.checkCancellation()
                    simulatedPositions=[0,0,0,0];manualStatus="模拟复位完成";notice=manualStatus
                    completed=true
                    return
                }
                _ = try await bluetooth.request(Wire.frame(payload:[1,1]),timeoutSeconds:90)
                let positions=try await readPositions()
                guard positions.prefix(3).allSatisfy({ abs(Int64($0))<=2 }) else { throw ControlError.invalid("复位完成后 XYZ 回报未归零，请检查设备") }
                bluetooth.uncertain=false;manualFault=nil;manualStatus="工作站复位并读回零点";notice=manualStatus
                completed=true
            } catch {
                if live { bluetooth.uncertain=true;manualFault="复位未完成，请重新复位";manualStatus=manualFault! }
                else { manualStatus="模拟复位已停止" }
                if error is CancellationError {} else if case ControlError.stopped=error {} else { self.error=error.localizedDescription }
            }
        }
    }
    private func showResetCompletion() {
        dismissResetCompletion()
        let id=UUID();resetCompletionID=id
        resetCompletionTask=Task { [weak self] in
            do { try await Task.sleep(nanoseconds:3_000_000_000) } catch { return }
            guard let self=self,!Task.isCancelled,self.resetCompletionID==id else { return }
            self.resetCompletionID=nil;self.resetCompletionTask=nil
        }
    }
    private func dismissResetCompletion() {
        resetCompletionTask?.cancel();resetCompletionTask=nil;resetCompletionID=nil
    }
    func openRecords() { do { try FileManager.default.createDirectory(at:dataDirectory,withIntermediateDirectories:true);NSWorkspace.shared.open(dataDirectory) } catch { self.error=error.localizedDescription } }
}
