import SwiftUI
import AppKit

/// AppKit owns table selection and local drag events; the program remains in AppModel.
struct StepTableView:NSViewRepresentable {
    @ObservedObject var model:AppModel
    let selection:Set<String>
    @Environment(\.studioAccent) private var accent
    func makeCoordinator()->Coordinator { Coordinator(model:model) }
    func makeNSView(context:Context)->NSScrollView {
        let table=StepDragTableView()
        table.style = .inset
        table.rowHeight=42
        table.intercellSpacing=NSSize(width:4,height:0)
        let corner=NSView()
        corner.wantsLayer=true
        table.cornerView=corner
        table.gridStyleMask = .solidHorizontalGridLineMask
        table.allowsMultipleSelection=true
        table.allowsEmptySelection=true
        table.allowsColumnSelection=false
        table.allowsColumnReordering=false
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.selectionHighlightStyle = .regular
        table.setAccessibilityLabel("程序步骤")
        // Let the last column grow into available space. Starting it at 200pt
        // put a horizontal scroller over the bottom row at the default narrow width.
        for definition in [("order","序号",40.0,40.0,40.0),("action","动作",104.0,80.0,220.0),("position","位置 / 详情",92.0,70.0,240.0),("dose","体积",76.0,64.0,120.0),("supplement","补充",44.0,44.0,10000.0)] {
            let column=NSTableColumn(identifier:NSUserInterfaceItemIdentifier(definition.0))
            column.title=definition.1;column.width=definition.2;column.minWidth=definition.3;column.maxWidth=definition.4
            column.resizingMask=definition.0=="order" ? [] : definition.0=="supplement" ? [.userResizingMask,.autoresizingMask] : [.userResizingMask]
            if definition.0=="dose" || definition.0=="order" { column.headerCell.alignment = .center }
            table.addTableColumn(column)
        }
        table.delegate=context.coordinator;table.dataSource=context.coordinator
        table.canReorder={ [weak coordinator=context.coordinator] in coordinator?.model.programEditingLocked == false }
        table.canBrowse={ [weak coordinator=context.coordinator] in coordinator?.model.programNavigationLocked == false }
        table.rowMenu={ [weak coordinator=context.coordinator,weak table] index in
            guard let table=table else { return nil }
            return coordinator?.menu(at:index,in:table)
        }
        table.copySteps={ [weak coordinator=context.coordinator] in coordinator?.copySteps() }
        table.pasteSteps={ [weak coordinator=context.coordinator,weak table] in
            guard let table=table else { return }
            coordinator?.pasteSteps(in:table)
        }
        table.doubleClickRow={ [weak coordinator=context.coordinator] row in coordinator?.runStep(at:row) }
        table.beginReorder={ [weak coordinator=context.coordinator,weak table] indexes in
            guard let coordinator=coordinator,let table=table else { return nil }
            return coordinator.reorderCommit(for:indexes,table:table)
        }
        let scroll=NSScrollView()
        scroll.documentView=table;scroll.hasVerticalScroller=true;scroll.hasHorizontalScroller=true
        scroll.autohidesScrollers=true;scroll.borderType = .noBorder;scroll.drawsBackground=false
        applyTheme(to:table,in:scroll)
        context.coordinator.refresh(table,model:model,selection:selection)
        return scroll
    }
    func updateNSView(_ scroll:NSScrollView,context:Context) {
        guard let table=scroll.documentView as? StepDragTableView else { return }
        if table.accent != accent { applyTheme(to:table,in:scroll) }
        context.coordinator.refresh(table,model:model,selection:selection)
    }
    private func applyTheme(to table:StudioTableView,in scroll:NSScrollView) {
        table.applyTheme(accent,in:scroll)
        table.backgroundColor=accent.surfaceColor
        table.cornerView?.layer?.backgroundColor=accent.surfaceColor.cgColor
        table.gridColor=accent.inkColor.withAlphaComponent(accent.isDark ? 0.16 : 0.10)
    }
    static func dismantleNSView(_ scroll:NSScrollView,coordinator:Coordinator) {
        if let table=scroll.documentView as? StepDragTableView {
            table.delegate=nil;table.dataSource=nil;table.canReorder=nil;table.beginReorder=nil
            table.doubleClickRow=nil;table.copySteps=nil;table.pasteSteps=nil
            table.rowMenu=nil;table.canBrowse=nil
        }
    }
    @MainActor final class Coordinator:NSObject,NSTableViewDelegate,NSTableViewDataSource {
        private struct Row {
            let id:String,number:String,name:String,detail:String,dose:String,supplement:String,symbol:String
            let revision:UUID
            init(_ step:Step,at index:Int) {
                id=step.id;revision=step.displayRevision
                number=String(format:"%02d",index+1)
                name=step.name;detail=step.detail;dose=step.displayDose
                supplement=StepSupplement.text(event:step.event,raw:step.raw)
                symbol=StudioActionSymbol.name(for:step.event)
            }
        }
        private var rows:[Row]=[]
        private var revision:UUID?
        private var activeID:String?
        private var selectedIDs:Set<String>?
        private var leadID:String?
        private func isActive(_ rowID:String,_ active:String?)->Bool { active==rowID || active?.hasPrefix(rowID+"-")==true }
        private var syncingSelection=false
        private var programID:String?
        var model:AppModel
        init(model:AppModel) { self.model=model }
        func refresh(_ table:NSTableView,model:AppModel,selection:Set<String>) {
            self.model=model
            let program=model.program, active=model.viewingRunningProgram ? model.activeCompiled?.step.id : nil
            let contentChanged=revision != program?.stepsRevision || programID != program?.id
            let selectionChanged=selectedIDs != selection || leadID != model.selectedStep
            guard contentChanged || active != activeID || selectionChanged else { return }
            syncingSelection=true
            defer { syncingSelection=false }
            let previousActive=activeID;activeID=active
            var fullReload=false, changed=IndexSet()
            if contentChanged {
                let steps=program?.steps ?? []
                fullReload=programID != program?.id || rows.count != steps.count || !zip(rows,steps).allSatisfy { $0.id==$1.id }
                if fullReload {
                    rows=steps.enumerated().map { Row($0.element,at:$0.offset) }
                } else {
                    for index in steps.indices where steps[index].displayRevision != rows[index].revision {
                        rows[index]=Row(steps[index],at:index)
                        changed.insert(index)
                    }
                }
                programID=program?.id;revision=program?.stepsRevision
            }
            if fullReload { table.reloadData() }
            else {
                if !changed.isEmpty { table.reloadData(forRowIndexes:changed,columnIndexes:IndexSet(integersIn:0..<table.numberOfColumns)) }
                if previousActive != active {
                    // Only the glyph changes. Preserve the row, its tracking area and all
                    // five cells under the pointer. Offscreen rows use activeID on creation.
                    let column=table.column(withIdentifier:NSUserInterfaceItemIdentifier("action"))
                    if column>=0 {
                        table.enumerateAvailableRowViews { [self] view,index in
                            guard rows.indices.contains(index) else { return }
                            let value=rows[index],playing=isActive(value.id,active)
                            guard playing != isActive(value.id,previousActive) else { return }
                            (view.view(atColumn:column) as? StepActionCell)?.setSymbol(playing ? "play.fill" : value.symbol)
                        }
                    }
                }
            }
            if contentChanged || selectionChanged {
                let ids=model.chosenStepIDs
                let indices=model.stepIndices
                let selected=IndexSet(ids.compactMap { indices[$0] })
                if table.selectedRowIndexes != selected { table.selectRowIndexes(selected,byExtendingSelection:false) }
                if model.viewingRunningProgram,selectionChanged,let lead=model.selectedStep,let row=indices[lead],
                   !model.isRunningSingleStep || !table.visibleRect.intersects(table.rect(ofRow:row)) {
                    // A double-click can land on a partially visible row. Don't snap it under the pointer.
                    table.scrollRowToVisible(row)
                }
                selectedIDs=selection;leadID=model.selectedStep
            }
        }
        func numberOfRows(in tableView:NSTableView)->Int { rows.count }
        func tableView(_ tableView:NSTableView,rowViewForRow row:Int)->NSTableRowView? {
            (tableView as? StudioTableView)?.themedRow()
        }
        func tableView(_ tableView:NSTableView,viewFor tableColumn:NSTableColumn?,row:Int)->NSView? {
            guard rows.indices.contains(row),let column=tableColumn else { return nil }
            let value=rows[row]
            let accent=(tableView as? StudioTableView)?.accent ?? .standard
            if column.identifier.rawValue=="action" {
                let cell=(tableView.makeView(withIdentifier:column.identifier,owner:self) as? StepActionCell) ?? StepActionCell(identifier:column.identifier)
                cell.accent=accent
                cell.configure(name:value.name,detail:value.detail,symbol:isActive(value.id,activeID) ? "play.fill" : value.symbol)
                return cell
            }
            let cell=(tableView.makeView(withIdentifier:column.identifier,owner:self) as? StepTextCell) ?? StepTextCell(identifier:column.identifier)
            cell.accent=accent
            switch column.identifier.rawValue {
            case "order":cell.configure(value.number,font:.monospacedDigitSystemFont(ofSize:12,weight:.regular),secondary:true,alignment:.center)
            case "position":cell.configure(value.detail,font:.monospacedDigitSystemFont(ofSize:13,weight:.regular),secondary:false,alignment:.left)
            case "dose":cell.configure(value.dose,font:.monospacedDigitSystemFont(ofSize:13,weight:.semibold),secondary:false,alignment:.center)
            default:cell.configure(value.supplement,font:.monospacedDigitSystemFont(ofSize:12,weight:.regular),secondary:true,alignment:.left)
            }
            return cell
        }
        func tableViewSelectionDidChange(_ notification:Notification) {
            guard !syncingSelection,!model.programNavigationLocked,model.selection==programID,let table=notification.object as? NSTableView else { return }
            model.selectSteps(Set(table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].id : nil }))
        }
        func selectionShouldChange(in tableView:NSTableView)->Bool { !model.programNavigationLocked }
        func tableView(_ tableView:NSTableView,shouldSelectRow row:Int)->Bool { !model.programNavigationLocked }
        func menu(at index:Int,in table:NSTableView)->NSMenu? {
            guard !model.programNavigationLocked,rows.indices.contains(index),let program=model.program,
                  program.id==programID,program.stepsRevision==revision else { return nil }
            if !table.selectedRowIndexes.contains(index) {
                table.selectRowIndexes(IndexSet(integer:index),byExtendingSelection:false)
            }
            let ids=model.chosenStepIDs
            guard ids.contains(rows[index].id) else { return nil }
            let menu=NSMenu()
            let suffix=ids.count>1 ? "所选 \(ids.count) 步" : "步骤"
            let sourceID=program.id,sourceRevision=program.stepsRevision
            func add(_ title:String,_ symbol:String,editing:Bool=true,action:@escaping (Coordinator,NSTableView)->Void) {
                guard !editing || !model.programEditingLocked else { return }
                let item=NSMenuItem(title:title,action:#selector(runMenuAction(_:)),keyEquivalent:"")
                item.target=self
                item.image=NSImage(systemSymbolName:symbol,accessibilityDescription:nil)
                item.representedObject={ [weak self,weak table] in
                    guard let self,let table,!self.model.programNavigationLocked,
                          !editing || !self.model.programEditingLocked,self.model.selection==sourceID,
                          self.model.program?.stepsRevision==sourceRevision,self.model.chosenStepIDs==ids else { return }
                    action(self,table)
                    self.refresh(table,model:self.model,selection:self.model.selectedSteps)
                    if editing,let first=table.selectedRowIndexes.first { table.scrollRowToVisible(first) }
                } as ()->Void
                menu.addItem(item)
            }
            add("复制"+suffix,"plus.square.on.square") { owner,_ in owner.model.duplicateStep() }
            add("复制到剪贴板","doc.on.doc",editing:false) { owner,_ in owner.copySteps() }
            if NSPasteboard.general.availableType(from:[StepDragTableView.clipboardType]) != nil {
                add("粘贴到所选步骤后","doc.on.clipboard") { owner,table in owner.pasteSteps(in:table) }
            }
            if !model.programEditingLocked {
                menu.addItem(.separator())
                add("上移","arrow.up") { owner,_ in owner.model.moveStep(-1) }
                add("下移","arrow.down") { owner,_ in owner.model.moveStep(1) }
                menu.addItem(.separator())
                add("删除"+suffix,"trash") { owner,_ in owner.model.deleteStep() }
            }
            return menu
        }
        @objc private func runMenuAction(_ item:NSMenuItem) { (item.representedObject as? ()->Void)?() }
        func runStep(at row:Int) {
            guard !model.manualControlsLocked,rows.indices.contains(row),let program=model.program,
                  program.id==programID,program.steps.contains(where:{ $0.id==rows[row].id }) else { return }
            model.runStep(rows[row].id)
        }
        func copySteps() {
            guard !model.programNavigationLocked,let program=model.program,program.id==programID else { return }
            let selected=model.chosenStepIDs
            let originals=program.steps.filter { selected.contains($0.id) }
            guard !originals.isEmpty else { return }
            do {
                let data=try jsonData(originals.map(\.saved))
                let clipboard=NSPasteboard.general
                clipboard.clearContents()
                if clipboard.setData(data,forType:StepDragTableView.clipboardType) {
                    model.notice="已复制 \(originals.count) 步"
                }
            } catch { model.error="复制步骤失败：\(error.localizedDescription)" }
        }
        func pasteSteps(in table:NSTableView) {
            guard !model.programEditingLocked,model.program?.id==programID,
                  let data=NSPasteboard.general.data(forType:StepDragTableView.clipboardType) else { return }
            do {
                guard let entries=try jsonObject(data) as? [JSONObject],!entries.isEmpty,entries.count<=10000,
                      entries.allSatisfy({ $0["raw"] is JSONObject }) else {
                    throw ControlError.invalid("剪贴板里的步骤格式有误")
                }
                let originals=entries.map { Step(id:$0.text("id"),raw:$0.object("raw"),sourceIndex:$0.integer("sourceIndex",-1)) }
                model.pasteSteps(originals)
                refresh(table,model:model,selection:model.selectedSteps)
                if let first=table.selectedRowIndexes.first { table.scrollRowToVisible(first) }
            } catch { model.error="粘贴步骤失败：\(error.localizedDescription)" }
        }
        func reorderCommit(for indexes:IndexSet,table:NSTableView)->((Int)->Void)? {
            guard !model.programEditingLocked,let program=model.program,program.id==programID,
                  program.stepsRevision==revision,let last=indexes.last,last<rows.count else { return nil }
            let sourceProgramID=program.id,sourceRevision=program.stepsRevision
            return { [weak self,weak table] boundary in
                guard let self=self,let table=table,!self.model.programEditingLocked,
                      let current=self.model.program,current.id==sourceProgramID,current.stepsRevision==sourceRevision else { return }
                let movingIDs=Set(indexes.map { current.steps[$0].id })
                self.model.reorderSteps(ids:movingIDs,to:boundary)
                self.refresh(table,model:self.model,selection:self.model.selectedSteps)
            }
        }
    }
}

/// Local tracking keeps reordering inside this table instead of exporting a system drag session.
@MainActor private final class StepDragTableView:StudioTableView {
    static let clipboardType=NSPasteboard.PasteboardType("local.lab.pipetter9210.program-steps")
    var canReorder:(()->Bool)?
    var canBrowse:(()->Bool)?
    var rowMenu:((Int)->NSMenu?)?
    var beginReorder:((IndexSet)->((Int)->Void)?)?
    var doubleClickRow:((Int)->Void)?
    var copySteps:(()->Void)?
    var pasteSteps:(()->Void)?
    private var insertionBoundary:Int?
    private var tracking:(origin:NSPoint,source:Int,commit:(Int)->Void,dragging:Bool)?

    // The Edit menu resolves these selectors through the native responder chain.
    // Text fields keep the standard text actions when they have focus.
    @objc func copy(_ sender:Any?) { copySteps?() }
    @objc func paste(_ sender:Any?) { pasteSteps?() }
    override func validateUserInterfaceItem(_ item:NSValidatedUserInterfaceItem)->Bool {
        switch item.action {
        case #selector(copy(_:)):return canBrowse?()==true && !selectedRowIndexes.isEmpty
        case #selector(paste(_:)):return canReorder?()==true && NSPasteboard.general.availableType(from:[Self.clipboardType]) != nil
        default:return super.validateUserInterfaceItem(item)
        }
    }
    private func insertionY(_ boundary:Int)->CGFloat {
        boundary<numberOfRows ? rect(ofRow:boundary).minY : rect(ofRow:numberOfRows-1).maxY
    }
    private func showInsertion(_ boundary:Int?) {
        guard boundary != insertionBoundary else { return }
        let previous=insertionBoundary;insertionBoundary=boundary
        for row in [previous,boundary].compactMap({ $0 }) where numberOfRows>0 {
            let y=insertionY(row),rect=visibleRect
            setNeedsDisplay(NSRect(x:rect.minX,y:y-2,width:rect.width,height:4))
        }
        setDropRow(boundary ?? -1,dropOperation:boundary == nil ? .on : .above)
    }
    override func menu(for event:NSEvent)->NSMenu? {
        endTracking()
        let index=row(at:convert(event.locationInWindow,from:nil))
        guard index>=0,canBrowse?()==true else { return nil }
        window?.makeFirstResponder(self)
        return rowMenu?(index)
    }
    override func mouseDown(with event:NSEvent) {
        endTracking()
        let modifiers=event.modifierFlags.intersection([.command,.shift,.control,.option])
        guard modifiers.isEmpty,let window=window else { super.mouseDown(with:event);return }
        let source=row(at:convert(event.locationInWindow,from:nil))
        guard source>=0,source<numberOfRows else { super.mouseDown(with:event);return }
        guard canReorder?()==true else { super.mouseDown(with:event);return }
        window.makeFirstResponder(self)
        // This view consumes mouse tracking itself, so NSTableView.doubleAction
        // would never reliably receive the second click. Resolve its actual row
        // before starting drag tracking, then let the model guard execution.
        if event.clickCount==2 {
            selectRowIndexes(IndexSet(integer:source),byExtendingSelection:false)
            doubleClickRow?(source)
            return
        }
        if !selectedRowIndexes.contains(source) { selectRowIndexes(IndexSet(integer:source),byExtendingSelection:false) }
        guard let commit=beginReorder?(selectedRowIndexes) else { return }
        tracking=(event.locationInWindow,source,commit,false)
    }
    override func mouseDragged(with event:NSEvent) {
        guard let state=tracking else { super.mouseDragged(with:event);return }
        guard canReorder?()==true else { endTracking();return }
        let location=event.locationInWindow
        guard state.dragging || hypot(location.x-state.origin.x,location.y-state.origin.y)>=4 else { return }
        tracking?.dragging=true
        _=autoscroll(with:event)
        showInsertion(boundary(for:event))
    }
    private func boundary(for event:NSEvent)->Int? {
        guard numberOfRows>0,let clip=enclosingScrollView?.contentView,
              clip.bounds.contains(clip.convert(event.locationInWindow,from:nil)) else { return nil }
        let point=convert(event.locationInWindow,from:nil)
        let target=row(at:point)
        if target<0 { return point.y<rect(ofRow:0).minY ? 0 : numberOfRows }
        return target+(point.y>=rect(ofRow:target).midY ? 1 : 0)
    }
    override func mouseUp(with event:NSEvent) {
        guard let state=tracking else { super.mouseUp(with:event);return }
        endTracking()
        guard canReorder?()==true else { return }
        if state.dragging {
            if let destination=boundary(for:event) { state.commit(destination) }
        } else if selectedRowIndexes.count>1,selectedRowIndexes.contains(state.source) {
            selectRowIndexes(IndexSet(integer:state.source),byExtendingSelection:false)
        }
    }
    private func endTracking() {
        tracking=nil
        showInsertion(nil)
    }
    override func cancelOperation(_ sender:Any?) {
        if tracking != nil { endTracking() } else { super.cancelOperation(sender) }
    }
    override func resignFirstResponder()->Bool {
        endTracking()
        return super.resignFirstResponder()
    }
    override func viewWillMove(toWindow newWindow:NSWindow?) {
        if newWindow !== window { endTracking() }
        super.viewWillMove(toWindow:newWindow)
    }
    override func draw(_ dirtyRect:NSRect) {
        super.draw(dirtyRect)
        guard let boundary=insertionBoundary,numberOfRows>0 else { return }
        let y=insertionY(boundary)
        let line=NSBezierPath();line.move(to:NSPoint(x:visibleRect.minX+6,y:y));line.line(to:NSPoint(x:visibleRect.maxX-6,y:y))
        dropIndicatorColor.setStroke();line.lineWidth=2;line.stroke()
    }
}

@MainActor private final class StepTextCell:StudioTableCell {
    private let label=NSTextField(labelWithString:"")
    private var secondary=false
    init(identifier:NSUserInterfaceItemIdentifier) {
        super.init(frame:.zero);self.identifier=identifier
        label.translatesAutoresizingMaskIntoConstraints=false;label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines=1;addSubview(label);textField=label
        NSLayoutConstraint.activate([label.leadingAnchor.constraint(equalTo:leadingAnchor),label.trailingAnchor.constraint(equalTo:trailingAnchor),label.centerYAnchor.constraint(equalTo:centerYAnchor)])
    }
    required init?(coder:NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func updateColors() {
        label.textColor=secondary ? secondaryColor : .labelColor
    }
    func configure(_ value:String,font:NSFont,secondary:Bool,alignment:NSTextAlignment) {
        self.secondary=secondary
        label.stringValue=value;label.font=font;label.alignment=alignment;toolTip=value.isEmpty ? nil : value
        updateColors()
    }
}

@MainActor private final class StepActionCell:StudioTableCell {
    private let symbol=NSImageView()
    private let action=NSTextField(labelWithString:"")
    init(identifier:NSUserInterfaceItemIdentifier) {
        super.init(frame:.zero);self.identifier=identifier
        action.font = .systemFont(ofSize:13,weight:.medium);action.textColor = .labelColor
        symbol.symbolConfiguration=NSImage.SymbolConfiguration(pointSize:12,weight:.medium)
        action.lineBreakMode = .byTruncatingTail
        action.maximumNumberOfLines=1
        let views:[NSView]=[symbol,action]
        for view in views { view.translatesAutoresizingMaskIntoConstraints=false;addSubview(view) }
        NSLayoutConstraint.activate([
            symbol.leadingAnchor.constraint(equalTo:leadingAnchor),symbol.centerYAnchor.constraint(equalTo:centerYAnchor),symbol.widthAnchor.constraint(equalToConstant:16),symbol.heightAnchor.constraint(equalToConstant:16),
            action.leadingAnchor.constraint(equalTo:symbol.trailingAnchor,constant:8),action.centerYAnchor.constraint(equalTo:centerYAnchor),
            action.trailingAnchor.constraint(equalTo:trailingAnchor)
        ])
    }
    required init?(coder:NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func updateColors() {
        symbol.contentTintColor=backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : secondaryColor
    }
    func setSymbol(_ nameOfSymbol:String) {
        symbol.image=NSImage(systemSymbolName:nameOfSymbol,accessibilityDescription:nil)
    }
    func configure(name:String,detail:String,symbol nameOfSymbol:String) {
        action.stringValue=name
        setSymbol(nameOfSymbol)
        updateColors()
        toolTip=name+" · "+detail
        setAccessibilityLabel(name+" · "+detail)
    }
}
