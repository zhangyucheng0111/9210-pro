import SwiftUI
import AppKit

/// Only the sidebar rows use AppKit, for native modifier-key selection and local block dragging.
struct ProgramLibraryTable:NSViewRepresentable {
    struct Row:Equatable {
        enum Kind:Equatable { case folder(expanded:Bool),program(range:Int,indented:Bool),emptyRoot }
        let id:String,name:String,kind:Kind
        var showSeparator:Bool=false
        var depth:Int=0
        var programID:String? { if case .program=kind { return id };return nil }
        var folderID:String? { if case .folder=kind { return id };return nil }
        var level:Int {
            if case .program(_,true)=kind { return max(1,depth) }
            return depth
        }
    }
    struct Action {
        let title:String
        let run:()->Void
    }
    struct Selection:Equatable {
        var programIDs:Set<String>=[]
        var folderID:String?
    }
    let model:AppModel
    @Environment(\.studioAccent) private var accent
    let rows:[Row]
    let searching:Bool
    @Binding var sidebarSelection:Selection
    let toggleFolder:(String)->Void
    let actions:(Selection)->[Action]
    let expandFolder:(String)->Void

    func makeCoordinator()->Coordinator { Coordinator(self) }
    func makeNSView(context:Context)->NSScrollView {
        let table=LibraryTableView()
        table.style = .fullWidth
        table.selectionHighlightStyle = .regular
        table.rowHeight=38
        table.intercellSpacing=NSSize(width:0,height:0)
        table.headerView=nil
        table.allowsMultipleSelection=true;table.allowsEmptySelection=true
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.backgroundColor = .clear
        table.setAccessibilityLabel("程序列表")
        let column=NSTableColumn(identifier:NSUserInterfaceItemIdentifier("program"))
        column.minWidth=48;column.resizingMask=[.autoresizingMask];table.addTableColumn(column)
        let coordinator=context.coordinator
        table.delegate=coordinator;table.dataSource=coordinator
        table.rowMenu={ [weak coordinator,weak table] index in
            guard let table=table else { return nil }
            return coordinator?.menu(at:index,in:table)
        }
        table.canSelect={ [weak coordinator] in coordinator?.canSelect ?? false }
        table.beginDrag={ [weak coordinator,weak table] index,indexes in
            guard let coordinator=coordinator,let table=table else { return nil }
            return coordinator.localDrag(from:index,selected:indexes,in:table)
        }
        let scroll=NSScrollView()
        scroll.documentView=table;scroll.hasVerticalScroller=true;scroll.autohidesScrollers=true
        scroll.borderType = .noBorder;scroll.drawsBackground=false
        table.applyTheme(accent,in:scroll)
        coordinator.refresh(table,owner:self)
        return scroll
    }
    func updateNSView(_ scroll:NSScrollView,context:Context) {
        if let table=scroll.documentView as? LibraryTableView {
            if table.accent != accent { table.applyTheme(accent,in:scroll) }
            context.coordinator.refresh(table,owner:self)
        }
    }
    static func dismantleNSView(_ scroll:NSScrollView,coordinator:Coordinator) {
        if let table=scroll.documentView as? LibraryTableView {
            table.delegate=nil;table.dataSource=nil;table.rowMenu=nil;table.canSelect=nil;table.beginDrag=nil
        }
    }

    @MainActor final class Coordinator:NSObject,NSTableViewDelegate,NSTableViewDataSource {
        private var owner:ProgramLibraryTable
        private var rows:[Row]=[]
        private var rowsRevision=0
        private var leadID:String?
        private var identity:UUID?
        private var syncing=false
        var canSelect:Bool { !owner.model.programNavigationLocked }
        init(_ owner:ProgramLibraryTable) { self.owner=owner }

        func refresh(_ table:NSTableView,owner:ProgramLibraryTable) {
            let wasSearching=self.owner.searching
            self.owner=owner
            let active=owner.model.selection,workspace=owner.model.workspaceIdentity
            let activeChanged=leadID != active || identity != workspace
            let rowsChanged=rows != owner.rows
            let restoreActive=activeChanged || (wasSearching && table.selectedRowIndexes.isEmpty && !owner.searching)
            guard rowsChanged || restoreActive else { return }
            let selection=restoreActive ? Selection(programIDs:active.map { [$0] } ?? []) : selection(for:table.selectedRowIndexes)
            syncing=true;defer { syncing=false }
            identity=workspace;leadID=active
            if rowsChanged {
                let previous=rows
                rows=owner.rows;rowsRevision+=1
                if previous.count==rows.count && zip(previous,rows).allSatisfy({ $0.id==$1.id }) {
                    let changed=IndexSet(rows.indices.filter { previous[$0] != rows[$0] })
                    table.reloadData(forRowIndexes:changed,columnIndexes:IndexSet(integer:0))
                } else {
                    table.reloadData()
                }
            }
            let indexes:IndexSet
            if let folder=selection.folderID { indexes=IndexSet(rows.indices.filter { rows[$0].folderID==folder }) }
            else { indexes=IndexSet(rows.indices.filter { rows[$0].programID.map(selection.programIDs.contains) ?? false }) }
            if table.selectedRowIndexes != indexes { table.selectRowIndexes(indexes,byExtendingSelection:false) }
            if restoreActive,let selected=indexes.first { table.scrollRowToVisible(selected) }
            // SwiftUI owns the menu. Publish native selection after its update pass.
            DispatchQueue.main.async { [weak self,weak table] in
                guard let self=self,let table=table else { return }
                self.publishSelection(self.selection(for:table.selectedRowIndexes))
            }
        }
        private func selection(for indices:IndexSet)->Selection {
            let selected=indices.compactMap { rows.indices.contains($0) ? rows[$0] : nil }
            return Selection(programIDs:Set(selected.compactMap(\.programID)),folderID:selected.first?.folderID)
        }
        private func publishSelection(_ selection:Selection) {
            if owner.sidebarSelection != selection { owner.sidebarSelection=selection }
        }
        func numberOfRows(in tableView:NSTableView)->Int { rows.count }
        func tableView(_ tableView:NSTableView,rowViewForRow row:Int)->NSTableRowView? {
            (tableView as? StudioTableView)?.themedRow(sidebar:true)
        }
        func tableView(_ tableView:NSTableView,viewFor column:NSTableColumn?,row:Int)->NSView? {
            guard rows.indices.contains(row),let id=column?.identifier else { return nil }
            let cell=(tableView.makeView(withIdentifier:id,owner:self) as? ProgramLibraryCell) ?? ProgramLibraryCell(identifier:id)
            cell.accent=(tableView as? StudioTableView)?.accent ?? owner.accent
            let value=rows[row]
            cell.configure(value) { [weak self] in
                guard let self=self,!self.owner.searching,self.canSelect else { return }
                self.owner.toggleFolder(value.id)
            }
            return cell
        }
        func selectionShouldChange(in tableView:NSTableView)->Bool { canSelect }
        func tableView(_ tableView:NSTableView,shouldSelectRow row:Int)->Bool {
            canSelect && rows.indices.contains(row) && rows[row].kind != .emptyRoot
        }
        func tableView(_ tableView:NSTableView,selectionIndexesForProposedSelection proposed:IndexSet)->IndexSet {
            guard proposed.count>1 else { return proposed }
            // Modifier-key batches contain programs only; folders select one at a time.
            let programs=IndexSet(proposed.filter { rows.indices.contains($0) && rows[$0].programID != nil })
            if !programs.isEmpty { return programs }
            return proposed.first.map { IndexSet(integer:$0) } ?? []
        }
        func tableViewSelectionDidChange(_ notification:Notification) {
            guard !syncing,canSelect,let table=notification.object as? NSTableView else { return }
            let indices=table.selectedRowIndexes
            let selection=selection(for:indices)
            publishSelection(selection)
            // A folder in the sidebar does not replace the program open in the editor.
            guard !selection.programIDs.isEmpty else { return }
            let clicked=table.clickedRow
            let index=indices.contains(clicked) ? clicked : table.selectedRow
            // If a modifier deselected a different program, keep the editor on its current program.
            if clicked>=0,!indices.contains(clicked),let leadID=leadID,
               indices.contains(where:{ rows.indices.contains($0) && rows[$0].programID==leadID }) { return }
            guard rows.indices.contains(index),let id=rows[index].programID,id != leadID else { return }
            leadID=id;owner.model.select(id)
        }
        func menu(at index:Int,in table:NSTableView)->NSMenu? {
            guard canSelect,!owner.model.programLibraryLocked,rows.indices.contains(index),rows[index].kind != .emptyRoot else { return nil }
            if !table.selectedRowIndexes.contains(index) {
                table.selectRowIndexes(IndexSet(integer:index),byExtendingSelection:false)
            }
            let menu=NSMenu()
            for action in owner.actions(selection(for:table.selectedRowIndexes)) {
                let item=NSMenuItem(title:action.title,action:#selector(runMenuAction(_:)),keyEquivalent:"")
                item.target=self;item.representedObject=action.run;menu.addItem(item)
            }
            return menu.items.isEmpty ? nil : menu
        }
        @objc private func runMenuAction(_ item:NSMenuItem) { (item.representedObject as? ()->Void)?() }

        fileprivate func localDrag(from index:Int,selected indexes:IndexSet,in table:NSTableView)->LibraryDrag? {
            guard canSelect,rows.indices.contains(index) else { return nil }
            let workspace=owner.model.workspaceIdentity
            if let folder=rows[index].folderID { return folderDrag(folder,workspace:workspace) }
            guard !owner.model.programLibraryLocked,!owner.searching,rows[index].programID != nil else { return nil }
            let ids=indexes.compactMap { rows.indices.contains($0) ? rows[$0].programID : nil }
            guard !ids.isEmpty else { return nil }
            let moving=Set(ids)
            return LibraryDrag(target:{ [weak self,weak table] index,fraction in
                guard let self=self,let table=table,self.canDrag(in:workspace) else { return nil }
                let destination:ProgramLibraryDestination,marker:Int,into:Bool
                var depth=0
                if self.rows.indices.contains(index) {
                    let row=self.rows[index]
                    switch row.kind {
                    case .folder:destination = .end(row.id);marker=index;into=true
                    case .emptyRoot:destination = .end(nil);marker=index;into=true
                    case .program:
                        guard !moving.contains(row.id) else { return nil }
                        let after=fraction>=0.5
                        depth=row.level
                        destination = after ? .after(row.id) : .before(row.id);marker=index+(after ? 1 : 0);into=false
                    }
                } else { destination = .end(nil);marker=table.numberOfRows;into=false }
                return .init(index:marker,into:into,depth:depth,perform:{ [weak self] in
                    guard let self=self,self.canDrag(in:workspace) else { return }
                    self.owner.model.arrangePrograms(ids,at:destination)
                    if case .end(let folder?)=destination { self.owner.expandFolder(folder) }
                })
            })
        }
        private func canDrag(in workspace:UUID)->Bool {
            canSelect && !owner.model.programLibraryLocked && !owner.searching && workspace==owner.model.workspaceIdentity
        }
        private func folderDrag(_ source:String,workspace:UUID)->LibraryDrag {
            // Include collapsed children when deciding whether a folder can be nested.
            var parents:[String:String]=[:]
            for folder in owner.model.workspace.programFolders { parents[folder.id]=folder.parentID }
            let hasChildren=parents.values.contains(source)
            // A folder's lower edge belongs after its entire visible subtree. Map
            // each program to its closest header once, outside the mouse-move loop.
            var headers:[Int?]=[],open:[Int]=[],ends:[Int:Int]=[:]
            var lastRoot:String?
            for (index,row) in rows.enumerated() {
                while let start=open.last,rows[start].level>=row.level {
                    ends[start]=index;open.removeLast()
                }
                if let folder=row.folderID {
                    open.append(index)
                    if row.level==0 { lastRoot=folder }
                }
                headers.append(open.last)
            }
            let rootStart=headers.firstIndex(of:nil) ?? rows.count
            let revision=rowsRevision
            return LibraryDrag(target:{ [weak self] row,fraction in
                guard let self=self,self.canDrag(in:workspace),self.rowsRevision==revision else { return nil }
                let parent:String?,reorder:(anchor:String,after:Bool)?,marker:Int,into:Bool
                if headers.indices.contains(row),let start=headers[row] {
                    let anchor=self.rows[start].id
                    guard anchor != source else { return nil }
                    if row==start && (0.25...0.75).contains(fraction) {
                        // Only the middle of a root folder accepts a leaf folder.
                        guard !hasChildren,parents[anchor]==nil,parents[source] != anchor else { return nil }
                        parent=anchor;reorder=nil;marker=start;into=true
                    } else {
                        parent=parents[anchor]
                        guard parent==nil || (!hasChildren && parent != source) else { return nil }
                        let after=row != start || fraction>0.75
                        reorder=(anchor,after);marker=after ? (ends[start] ?? self.rows.count) : start;into=false
                    }
                } else {
                    // Root programs, the empty-root placeholder and blank space
                    // all point to the end of the top-level folder list.
                    parent=nil;marker=rootStart;into=false
                    if parents[source] != nil { reorder=nil }
                    else {
                        guard let lastRoot=lastRoot,lastRoot != source else { return nil }
                        reorder=(lastRoot,true)
                    }
                }
                return .init(index:marker,into:into,depth:parent==nil ? 0 : 1,perform:{ [weak self] in
                    guard let self=self,self.canDrag(in:workspace),self.rowsRevision==revision else { return }
                    let moved:Bool
                    if let reorder=reorder {
                        moved=self.owner.model.reorderProgramFolder(source,relativeTo:reorder.anchor,after:reorder.after)
                    } else {
                        moved=self.owner.model.moveProgramFolder(source,toParent:parent)
                    }
                    if moved,let parent=parent { self.owner.expandFolder(parent) }
                })
            },toggleFolder:{ [weak self] in
                guard let self=self,self.canSelect,!self.owner.searching,self.owner.model.workspaceIdentity==workspace else { return }
                self.owner.toggleFolder(source)
            })
        }
    }
}

private struct LibraryDropTarget {
    let index:Int,into:Bool
    let depth:Int
    let perform:()->Void
}
private struct LibraryDrag {
    let target:(Int,CGFloat)->LibraryDropTarget?
    var toggleFolder:(()->Void)?=nil
}

@MainActor private final class LibraryTableView:StudioTableView {
    var rowMenu:((Int)->NSMenu?)?
    var canSelect:(()->Bool)?
    var beginDrag:((Int,IndexSet)->LibraryDrag?)?
    private let marker=LibraryDropMarker()
    private var tracking:(origin:NSPoint,drag:LibraryDrag,moved:Bool,singleClick:Bool)?
    override func mouseDown(with event:NSEvent) {
        let index=row(at:convert(event.locationInWindow,from:nil))
        let modifiers=event.modifierFlags.intersection([.command,.shift,.control,.option])
        guard modifiers.isEmpty else { super.mouseDown(with:event);return }
        guard canSelect?()==true,index>=0 else { super.mouseDown(with:event);return }
        let indexes=selectedRowIndexes.contains(index) ? selectedRowIndexes : IndexSet(integer:index)
        guard let drag=beginDrag?(index,indexes) else { super.mouseDown(with:event);return }
        // Native modifier and keyboard navigation stay with NSTableView; only plain
        // mouse drags are tracked locally, including drops in the scroll view's blank area.
        window?.makeFirstResponder(self)
        if !selectedRowIndexes.contains(index) { selectRowIndexes(indexes,byExtendingSelection:false) }
        tracking=(event.locationInWindow,drag,false,event.clickCount==1)
    }
    override func mouseDragged(with event:NSEvent) {
        guard var state=tracking else { super.mouseDragged(with:event);return }
        let point=event.locationInWindow
        if !state.moved && hypot(point.x-state.origin.x,point.y-state.origin.y)<4 { return }
        state.moved=true;tracking=state
        _=autoscroll(with:event)
        showMarker(target(event,state.drag))
    }
    override func mouseUp(with event:NSEvent) {
        guard let state=tracking else { super.mouseUp(with:event);return }
        tracking=nil;showMarker(nil)
        let point=event.locationInWindow
        if state.moved || hypot(point.x-state.origin.x,point.y-state.origin.y)>=4 {
            target(event,state.drag)?.perform()
        } else if let toggle=state.drag.toggleFolder {
            if state.singleClick { toggle() }
        } else {
            let index=row(at:convert(state.origin,from:nil))
            if index>=0,selectedRowIndexes != IndexSet(integer:index) { selectRowIndexes(IndexSet(integer:index),byExtendingSelection:false) }
        }
    }
    override func cancelOperation(_ sender:Any?) {
        if tracking != nil { tracking=nil;showMarker(nil) }
        else { super.cancelOperation(sender) }
    }
    private func target(_ event:NSEvent,_ drag:LibraryDrag)->LibraryDropTarget? {
        guard let clip=enclosingScrollView?.contentView,clip.bounds.contains(clip.convert(event.locationInWindow,from:nil)),numberOfRows>0 else { return nil }
        let point=convert(event.locationInWindow,from:nil),index=row(at:point)
        // Gaps above the first row are not the root drop area.
        if index<0 && point.y<rect(ofRow:0).minY { return nil }
        guard index>=0 else { return drag.target(index,1) }
        let rect=rect(ofRow:index)
        return drag.target(index,(point.y-rect.minY)/max(1,rect.height))
    }
    private func showMarker(_ drop:LibraryDropTarget?) {
        guard let drop=drop,numberOfRows>0 else { marker.removeFromSuperview();return }
        let lineY=drop.index<numberOfRows ? rect(ofRow:drop.index).minY : rect(ofRow:numberOfRows-1).maxY
        let inset=drop.into ? 0 : CGFloat(drop.depth)*ProgramLibraryCell.indent
        let x=visibleRect.minX+10+inset,width=max(1,visibleRect.width-20-inset)
        let rect=drop.into ? NSRect(x:x,y:lineY+2,width:width,height:rect(ofRow:drop.index).height-4) : NSRect(x:x,y:lineY-1,width:width,height:2)
        if marker.superview != nil,marker.into==drop.into,marker.frame==rect { return }
        marker.into=drop.into;marker.frame=rect;marker.needsDisplay=true
        if marker.superview==nil { addSubview(marker,positioned:.above,relativeTo:nil) }
    }
    override func menu(for event:NSEvent)->NSMenu? { rowMenu?(row(at:convert(event.locationInWindow,from:nil))) }
}

@MainActor private final class LibraryDropMarker:NSView {
    var into=false
    override func hitTest(_ point:NSPoint)->NSView? { nil }
    override func draw(_ dirtyRect:NSRect) {
        let color=(superview as? StudioTableView)?.dropIndicatorColor ?? .labelColor
        if into {
            let shape=NSBezierPath(roundedRect:bounds.insetBy(dx:1,dy:1),xRadius:5,yRadius:5)
            color.withAlphaComponent(0.14).setFill();shape.fill();color.setStroke();shape.lineWidth=2;shape.stroke()
        } else { color.setFill();bounds.fill() }
    }
}

@MainActor private final class ProgramLibraryCell:StudioTableCell {
    static let indent:CGFloat=22
    private let name=NSTextField(labelWithString:"")
    private let range=NSTextField(labelWithString:"")
    private let disclosure=NSButton(image:NSImage(),target:nil,action:nil)
    private let folder=NSImageView()
    private var disclosureLeading:NSLayoutConstraint!
    private var iconLeading:NSLayoutConstraint!
    private var onToggle:(()->Void)?
    private let separator=NSBox()
    private var leading:NSLayoutConstraint!
    private var programTrailing:NSLayoutConstraint!
    private var folderTrailing:NSLayoutConstraint!
    init(identifier:NSUserInterfaceItemIdentifier) {
        super.init(frame:.zero);self.identifier=identifier
        name.lineBreakMode = .byTruncatingMiddle
        name.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        range.font = .monospacedDigitSystemFont(ofSize:11,weight:.regular)
        range.alignment = .right
        range.setContentCompressionResistancePriority(.required,for:.horizontal)
        disclosure.isBordered=false;disclosure.target=self;disclosure.action=#selector(toggle)
        folder.setAccessibilityElement(false)
        separator.boxType = .separator;separator.setAccessibilityElement(false)
        for view in [separator,name,range,disclosure,folder] { view.translatesAutoresizingMaskIntoConstraints=false;addSubview(view) }
        leading=name.leadingAnchor.constraint(equalTo:leadingAnchor,constant:6)
        disclosureLeading=disclosure.leadingAnchor.constraint(equalTo:leadingAnchor,constant:13)
        iconLeading=folder.leadingAnchor.constraint(equalTo:leadingAnchor,constant:21)
        programTrailing=name.trailingAnchor.constraint(lessThanOrEqualTo:range.leadingAnchor,constant:-7)
        folderTrailing=name.trailingAnchor.constraint(lessThanOrEqualTo:trailingAnchor,constant:-18)
        NSLayoutConstraint.activate([
            separator.leadingAnchor.constraint(equalTo:leadingAnchor,constant:18),separator.trailingAnchor.constraint(equalTo:trailingAnchor,constant:-18),separator.topAnchor.constraint(equalTo:topAnchor),separator.heightAnchor.constraint(equalToConstant:1),
            leading,programTrailing,name.centerYAnchor.constraint(equalTo:centerYAnchor),
            range.trailingAnchor.constraint(equalTo:trailingAnchor,constant:-19),range.centerYAnchor.constraint(equalTo:centerYAnchor),
            disclosureLeading,disclosure.widthAnchor.constraint(equalToConstant:16),disclosure.heightAnchor.constraint(equalToConstant:26),disclosure.centerYAnchor.constraint(equalTo:centerYAnchor),
            iconLeading,folder.widthAnchor.constraint(equalToConstant:15),folder.heightAnchor.constraint(equalToConstant:16),folder.centerYAnchor.constraint(equalTo:centerYAnchor)
        ])
        textField=name
    }
    required init?(coder:NSCoder) { nil }
    override func updateColors() {
        let selected=backgroundStyle == .emphasized
        name.textColor=selected ? .white : folder.isHidden ? secondaryColor : .labelColor
        range.textColor=selected ? .white.withAlphaComponent(accent.isDark ? 1 : 0.9) : secondaryColor
        folder.contentTintColor=selected ? .white : secondaryColor
        disclosure.contentTintColor=folder.contentTintColor
    }
    func configure(_ row:ProgramLibraryTable.Row,onToggle:@escaping ()->Void) {
        name.stringValue=row.name;toolTip=row.name;separator.isHidden = !row.showSeparator
        name.font = .systemFont(ofSize:13,weight:.regular)
        let indent=CGFloat(row.level)*Self.indent
        disclosureLeading.constant=13+indent
        switch row.kind {
        case .program(let volume,_):
            folderTrailing.isActive=false;programTrailing.isActive=true
            iconLeading.constant=17+indent
            folder.image=NSImage(systemSymbolName:"doc",accessibilityDescription:nil)
            leading.constant=iconLeading.constant+21;range.stringValue="\(volume) µL"
            range.isHidden=false;folder.isHidden=false;disclosure.isHidden=true;self.onToggle=nil
        case .emptyRoot:
            programTrailing.isActive=false;folderTrailing.isActive=true;leading.constant=18
            range.isHidden=true;folder.isHidden=true;disclosure.isHidden=true;self.onToggle=nil
        case .folder(let expanded):
            iconLeading.constant=32+indent
            folder.image=NSImage(systemSymbolName:"folder.fill",accessibilityDescription:nil)
            name.font = .systemFont(ofSize:13,weight:.semibold)
            programTrailing.isActive=false;folderTrailing.isActive=true
            leading.constant=54+indent
            range.isHidden=true;folder.isHidden=false;disclosure.isHidden=false;self.onToggle=onToggle
            disclosure.image=NSImage(systemSymbolName:expanded ? "chevron.down" : "chevron.right",accessibilityDescription:nil)?.withSymbolConfiguration(.init(pointSize:9,weight:.semibold))
            disclosure.setAccessibilityLabel("\(expanded ? "折叠" : "展开")文件夹 \(row.name)")
        }
        updateColors()
    }
    @objc private func toggle() { onToggle?() }
}
