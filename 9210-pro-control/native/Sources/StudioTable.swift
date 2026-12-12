import AppKit

@MainActor final class StudioTableRow:NSTableRowView {
    private var tracking:NSTrackingArea?
    private var hovering=false {
        didSet { if hovering != oldValue { needsDisplay=true } }
    }
    var accent=StudioAccent.standard {
        didSet { if accent != oldValue { needsDisplay=true } }
    }
    var sidebar=false
    override var interiorBackgroundStyle:NSView.BackgroundStyle { sidebar && isSelected ? .emphasized : .normal }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if tracking==nil {
            let area=NSTrackingArea(rect:.zero,options:[.inVisibleRect,.mouseEnteredAndExited,.activeInKeyWindow],owner:self,userInfo:nil)
            tracking=area
            addTrackingArea(area)
        }
        hovering=window.map { $0.isKeyWindow && visibleRect.contains(convert($0.mouseLocationOutsideOfEventStream,from:nil)) } ?? false
    }
    override func mouseEntered(with event:NSEvent) { hovering=true }
    override func mouseExited(with event:NSEvent) { hovering=false }
    override func drawBackground(in dirtyRect:NSRect) {
        super.drawBackground(in:dirtyRect)
        if hovering && !isSelected {
            NSColor.black.withAlphaComponent(0.045).setFill()
            NSBezierPath(roundedRect:bounds.insetBy(dx:8,dy:2),xRadius:10,yRadius:10).fill()
        }
    }
    override func drawSelection(in dirtyRect:NSRect) {
        let rect=bounds.insetBy(dx:8,dy:2)
        (sidebar ? accent.buttonColor : accent.selectionColor).setFill()
        NSBezierPath(roundedRect:rect,xRadius:10,yRadius:10).fill()
    }
}

@MainActor class StudioTableView:NSTableView {
    override func hitTest(_ point:NSPoint)->NSView? {
        let local=convert(point,from:superview)
        if !isHiddenOrHasHiddenAncestor,visibleRect.contains(local),row(at:local)>=0 { return self }
        return super.hitTest(point)
    }
    var accent=StudioAccent.standard {
        didSet {
            guard accent != oldValue else { return }
            enumerateAvailableRowViews { view,_ in (view as? StudioTableRow)?.accent=self.accent }
        }
    }
    func themedRow(sidebar:Bool=false)->NSTableRowView {
        let identifier=NSUserInterfaceItemIdentifier("studioRow")
        let row=(makeView(withIdentifier:identifier,owner:self) as? StudioTableRow) ?? StudioTableRow()
        row.identifier=identifier
        row.sidebar=sidebar
        row.accent=accent
        return row
    }
}
