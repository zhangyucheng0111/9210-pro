import AppKit
import SwiftUI

// Run with test-program-interaction.sh --layout in a macOS desktop session.
// Deliver clicks to this offscreen window only, without moving the system cursor.
private final class LayoutWindow:NSWindow { override var canBecomeKey:Bool { true } }

@main struct StepLayoutChecks {
    @MainActor static func main() throws {
        let args=CommandLine.arguments
        guard let i=args.firstIndex(of:"--workspace"),args.indices.contains(i+1),args.contains("--no-auto-connect"),
              URL(fileURLWithPath:args[i+1]).deletingLastPathComponent().lastPathComponent.hasPrefix("9210-program-interaction."),
              try FileManager.default.contentsOfDirectory(atPath:args[i+1]).isEmpty else {
            throw ControlError.invalid("Requires a new isolated workspace from test-program-interaction.sh")
        }
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        let model=AppModel()
        precondition(model.mode=="simulation" && !model.bluetooth.hasStartedBluetooth)
        var program=Program.blank(name:"步骤位置检查 · 长名称与等待状态")
        program.motionSpeeds=model.workspace.defaultMotionSpeeds
        program.steps=(0..<50).map { _ in
            var step=Step.blank(7);step.raw["wait_time"]="0.50";return step
        }
        model.workspace.programs=[program]
        model.select(program.id)
        let window=LayoutWindow(contentRect:NSRect(x:-8000,y:-8000,width:1120,height:738),
                                styleMask:[.titled,.closable,.resizable,.fullSizeContentView],backing:.buffered,defer:false)
        let host=NSHostingView(rootView:MainView(model:model))
        host.sizingOptions=[];window.contentView=host
        window.setFrameOrigin(NSPoint(x:-8000,y:-8000));window.orderFrontRegardless();window.makeKey()
        defer { window.orderOut(nil) }
        func settle(_ seconds:Double=0.18) {
            RunLoop.main.run(until:Date(timeIntervalSinceNow:seconds))
            host.layoutSubtreeIfNeeded();window.displayIfNeeded()
        }
        func steps(in view:NSView)->NSTableView? {
            if let table=view as? NSTableView,table.tableColumns.first?.identifier.rawValue=="order" { return table }
            for child in view.subviews { if let table=steps(in:child) { return table } }
            return nil
        }
        settle(0.4)
        guard let table=steps(in:host),let scroll=table.enclosingScrollView else {
            throw ControlError.invalid("Step table missing")
        }
        let clip=scroll.contentView
        var samples=0
        func verify(_ row:Int) {
            let point=table.convert(NSPoint(x:85,y:table.rect(ofRow:row).midY),to:nil)
            let visible=table.visibleRect,frame=scroll.convert(scroll.bounds,to:nil)
            func screen(_ i:Int)->NSRect { window.convertToScreen(table.convert(table.rect(ofRow:i),to:nil)) }
            let current=screen(row),next=screen(row+1)
            func check() {
                samples+=1
                precondition(table.row(at:table.convert(point,from:nil))==row)
                precondition(visible==table.visibleRect && frame==scroll.convert(scroll.bounds,to:nil))
                precondition(current==screen(row) && next==screen(row+1))
            }
            // Track native layout changes between samples, including the first click.
            var observers=[NSObjectProtocol]()
            for view in [scroll,clip,table] as [NSView] {
                view.postsFrameChangedNotifications=true;view.postsBoundsChangedNotifications=true
                for event in [NSView.frameDidChangeNotification,NSView.boundsDidChangeNotification] {
                    observers.append(NotificationCenter.default.addObserver(forName:event,object:view,queue:nil) { _ in
                        MainActor.assumeIsolated { check() }
                    })
                }
            }
            defer { for observer in observers { NotificationCenter.default.removeObserver(observer) } }
            let hit=scroll.hitTest(scroll.superview!.convert(point,from:nil))
            precondition(hit === table,"An overlay intercepted the step at \(point)")
            check()
            for count in 1...2 {
                for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
                    window.sendEvent(NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],
                        timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,
                        context:nil,eventNumber:count,clickCount:count,pressure:1)!)
                    check()
                }
                settle(0.014);check()
            }
            precondition(model.isRunningSingleStep && model.selectedStep==program.steps[row].id)
            let deadline=Date().addingTimeInterval(5)
            while model.isRunning && Date()<deadline { settle(0.008);check() }
            for _ in 0..<8 { settle(0.008);check() }
            precondition(!model.isRunning && model.error==nil)
        }
        verify(2);verify(3);verify(4)
        table.scrollRowToVisible(49);settle();verify(47);verify(48)
        let edge=18
        clip.scroll(to:NSPoint(x:0,y:table.rect(ofRow:edge).maxY-table.visibleRect.height-14))
        scroll.reflectScrolledClipView(clip)
        model.compileError=String(repeating:"长提示",count:50)
        settle()
        precondition(!table.visibleRect.contains(table.rect(ofRow:edge)))
        verify(edge)
        clip.scroll(to:NSPoint(x:0,y:table.rect(ofRow:edge).minY-(table.headerView?.frame.height ?? 0)+7))
        scroll.reflectScrolledClipView(clip);settle()
        verify(edge);verify(edge+1)
        window.setContentSize(NSSize(width:1450,height:880));settle()
        table.scrollRowToVisible(0);settle();verify(3)
        table.scrollRowToVisible(49);settle();verify(48)
        precondition(!model.bluetooth.hasStartedBluetooth)
        print("PASS \(samples) layout checks at two sizes, consecutive clicks and both visible edges")
    }
}
