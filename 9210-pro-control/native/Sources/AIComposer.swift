import AppKit
import SwiftUI

/// An editor local to this window. Let the input method own Return while it
/// has marked text. A SwiftUI multiline TextField otherwise selects all on Return.
struct AIComposer:NSViewRepresentable {
    @Binding var text:String
    @Binding var focused:Bool
    var dictation:String?
    var cancelDictation:(()->Void)?
    let submit:()->Void

    final class Editor:NSTextView {
        var onSend:(()->Void)?
        var cancelDictation:(()->Void)?
        override func keyDown(with event:NSEvent) {
            if event.keyCode==53,let cancelDictation { cancelDictation();return }
            let modifiers=event.modifierFlags.intersection([.shift,.option,.control,.command])
            guard [36,76].contains(event.keyCode),!hasMarkedText() else { super.keyDown(with:event);return }
            if modifiers.isEmpty || modifiers == .command {
                if !event.isARepeat { onSend?() }
            } else { insertNewline(nil) }
        }
    }
    final class Coordinator:NSObject,NSTextViewDelegate {
        var parent:AIComposer
        init(_ parent:AIComposer) { self.parent=parent }
        func textDidChange(_ notification:Notification) {
            guard parent.dictation==nil,let view=notification.object as? Editor else { return }
            parent.text=view.string
        }
        func textDidBeginEditing(_ notification:Notification) { parent.focused=true }
        func textDidEndEditing(_ notification:Notification) { parent.focused=false }
    }
    func makeCoordinator()->Coordinator { Coordinator(self) }
    func makeNSView(context:Context)->NSScrollView {
        let scroll=NSScrollView()
        scroll.drawsBackground=false
        scroll.hasVerticalScroller=true
        scroll.autohidesScrollers=true
        scroll.borderType = .noBorder
        let view=Editor(frame:scroll.contentView.bounds)
        view.isRichText=false
        view.allowsUndo=true
        view.drawsBackground=false
        view.isAutomaticQuoteSubstitutionEnabled=false
        view.isAutomaticDashSubstitutionEnabled=false
        view.isAutomaticSpellingCorrectionEnabled=false
        view.font = .systemFont(ofSize:14)
        view.textContainerInset=NSSize(width:0,height:2)
        view.textContainer?.lineFragmentPadding=0
        view.textContainer?.widthTracksTextView=true
        view.isHorizontallyResizable=false
        view.isVerticallyResizable=true
        view.autoresizingMask=[.width]
        view.minSize=NSSize(width:0,height:42)
        view.maxSize=NSSize(width:CGFloat.greatestFiniteMagnitude,height:CGFloat.greatestFiniteMagnitude)
        view.setAccessibilityLabel("输入问题或修改要求")
        view.delegate=context.coordinator
        scroll.documentView=view
        return scroll
    }
    func updateNSView(_ scroll:NSScrollView,context:Context) {
        context.coordinator.parent=self
        guard let view=scroll.documentView as? Editor else { return }
        view.onSend=submit
        view.cancelDictation=dictation==nil ? nil : cancelDictation
        let displayed=AIDictation.appending(dictation ?? "",to:text)
        if view.isEditable != (dictation==nil) { view.isEditable=dictation==nil }
        if view.string != displayed,!view.hasMarkedText() {
            view.string=displayed
            view.setSelectedRange(NSRange(location:(displayed as NSString).length,length:0))
            view.scrollRangeToVisible(view.selectedRange())
        }
        if dictation==nil,focused,view.window?.firstResponder !== view {
            DispatchQueue.main.async { [weak view] in
                guard let view,view.isEditable,view.window?.attachedSheet==nil else { return }
                view.window?.makeFirstResponder(view)
            }
        }
    }
}
