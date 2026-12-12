import SwiftUI
import AppKit

enum StudioAccent:String,CaseIterable {
    case frost,olive,persimmon
    static let preference="studioAccent"
    static let standard=StudioAccent.frost
    var title:String {
        switch self {
        case .frost:return "雾蓝"
        case .olive:return "橄榄绿"
        case .persimmon:return "陶橙"
        }
    }
    private var palette:(accent:Int,ink:Int,button:Int,selection:Int,canvas:Int,titleBar:Int) {
        switch self {
        case .frost:return (0x607F9F,0x385470,0x486888,0xDFE9F3,0xF2F5F8,0x304760)
        case .olive:return (0x738568,0x43593A,0x556D4B,0xE4ECDE,0xF4F6F2,0x384B36)
        case .persimmon:return (0xCC673B,0x8B4224,0xA8522C,0xF7E7DE,0xF8F6F4,0x753F2B)
        }
    }
    private func rgb(_ hex:Int)->NSColor {
        NSColor(srgbRed:CGFloat(hex>>16)/255,green:CGFloat((hex>>8)&255)/255,blue:CGFloat(hex&255)/255,alpha:1)
    }
    var color:NSColor { rgb(palette.accent) }
    var titleBarColor:NSColor { rgb(palette.titleBar) }
    var buttonColor:NSColor { rgb(palette.button) }
    var selectionColor:NSColor { rgb(palette.selection) }
    var fill:Color { Color(nsColor:color) }
    var ink:Color { Color(nsColor:rgb(palette.ink)) }
    var button:Color { Color(nsColor:buttonColor) }
    var selection:Color { Color(nsColor:selectionColor) }
    var canvas:Color { Color(nsColor:rgb(palette.canvas)) }
}

struct StudioWindowStyle:NSViewRepresentable {
    let accent:StudioAccent
    func makeNSView(context:Context)->WindowAnchor { WindowAnchor() }
    func updateNSView(_ view:WindowAnchor,context:Context) { view.accent=accent }

    final class WindowAnchor:NSView {
        var accent=StudioAccent.standard {
            didSet { if oldValue != accent { applyStyle() } }
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applyStyle()
        }
        private func applyStyle() {
            guard let window,window.styleMask.contains(.titled) else { return }
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent=true
            window.titlebarSeparatorStyle = .none
            window.backgroundColor=accent.titleBarColor
        }
    }
}

private struct StudioAccentKey:EnvironmentKey {
    static let defaultValue=StudioAccent.standard
}

private struct StudioListFocusKey:EnvironmentKey {
    static let defaultValue=false
}

extension EnvironmentValues {
    fileprivate var studioListFocused:Bool {
        get { self[StudioListFocusKey.self] }
        set { self[StudioListFocusKey.self]=newValue }
    }
    var studioAccent:StudioAccent {
        get { self[StudioAccentKey.self] }
        set { self[StudioAccentKey.self]=newValue }
    }
}

struct StudioThemePicker:View {
    @Binding var selection:StudioAccent
    @State private var showing=false
    var body:some View {
        Button { showing.toggle() } label:{
            HStack(spacing:5) {
                Circle().fill(selection.fill).frame(width:10,height:10)
                Text("主题")
                Image(systemName:"chevron.up").font(.system(size:8,weight:.semibold))
            }.font(StudioTypography.caption).padding(.horizontal,8).frame(height:24).contentShape(Rectangle())
        }
        .buttonStyle(StudioChoiceStyle(selected:false)).accessibilityLabel("主题色").accessibilityValue(selection.title)
        .help("切换主题色 · "+selection.title)
        .popover(isPresented:$showing,arrowEdge:.top) {
            VStack(alignment:.leading,spacing:4) {
                Text("主题色").font(StudioTypography.section).foregroundStyle(.secondary).padding(8)
                ForEach(StudioAccent.allCases,id:\.self) { option in
                    let selected=selection==option
                    Button {
                        selection=option
                        showing=false
                    } label:{
                        HStack(spacing:10) {
                            HStack(spacing:0) {
                                option.selection
                                option.fill
                                option.ink
                            }.frame(width:48,height:18).clipShape(Capsule()).accessibilityHidden(true)
                            Text(option.title)
                            Spacer()
                            if selected { Image(systemName:"checkmark").foregroundStyle(option.ink) }
                        }.padding(.horizontal,10).frame(height:38).contentShape(Rectangle())
                    }.buttonStyle(StudioChoiceStyle(selected:selected)).accessibilityAddTraits(selected ? .isSelected : [])
                }
            }.padding(10).frame(width:190).preferredColorScheme(.light)
        }
    }
}

enum Style {
    static let ink=Color(white:0.125)
    static let canvas=Color(red:0.962,green:0.962,blue:0.966)
    static let surface=Color.white
    static let line=Color.black.opacity(0.11)
    static let muted=Color.secondary
    static let graphite=Color(red:0.186,green:0.193,blue:0.21)
    static let secondaryInk=Color(red:0.38,green:0.39,blue:0.41)
    static let hairline=Color(white:0.90)
    static let fieldBorder=Color.black.opacity(0.19)
    static let rowSurface=Color.black.opacity(0.026)
    static let tableHeader=Color.black.opacity(0.045)
    static func title(_ size:CGFloat)->Font { .system(size:size,weight:.semibold) }
}

enum StudioTypography {
    static let pageTitle=Font.system(size:22,weight:.semibold)
    static let paneTitle=Font.system(size:17,weight:.semibold)
    static let section=Font.system(size:13,weight:.semibold)
    static let body=Font.system(size:13)
    static let row=Font.system(size:13,weight:.medium)
    static let metadata=Font.system(size:12)
    static let caption=Font.system(size:11)
}

struct StudioButtonStyle:ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.studioAccent) private var accent
    @State private var hovering=false
    var primary=false
    var compact=false
    func makeBody(configuration:Configuration)->some View {
        let hovered=enabled && hovering
        let background=primary ? (hovered ? accent.ink : accent.button) : (hovered ? accent.canvas : Style.surface)
        configuration.label.font(compact ? StudioTypography.metadata : StudioTypography.row)
            .padding(.horizontal,compact ? 9 : primary ? 17 : 12).frame(height:compact ? 28 : primary ? 34 : 30)
            .foregroundStyle(configuration.role == .destructive ? Color.red : primary ? Color.white : Style.ink)
            .background(background,in:RoundedRectangle(cornerRadius:compact ? 8 : 10))
            .overlay(RoundedRectangle(cornerRadius:compact ? 8 : 10).strokeBorder(primary ? Color.clear : hovered ? Style.secondaryInk.opacity(0.55) : Style.fieldBorder))
            .contentShape(RoundedRectangle(cornerRadius:10))
            .opacity(enabled ? (configuration.isPressed ? 0.65 : 1) : 0.38)
            .onHover { hovering=$0 }
    }
}

struct StudioChoiceStyle:ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.studioAccent) private var accent
    @Environment(\.studioListFocused) private var listFocused
    @State private var hovering=false
    let selected:Bool
    func makeBody(configuration:Configuration)->some View {
        configuration.label.font(StudioTypography.row)
            .foregroundStyle(selected ? accent.ink : Style.ink)
            .background(selected ? accent.selection : accent.fill.opacity(hovering && enabled ? 0.07 : 0),in:RoundedRectangle(cornerRadius:10))
            .overlay(alignment:.leading) {
                if selected && listFocused {
                    Capsule().fill(accent.ink).frame(width:3,height:16).padding(.leading,3)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
            .opacity(enabled ? (configuration.isPressed ? 0.70 : 1) : 0.5)
            .onHover { hovering=$0 }
    }
}

struct StudioSelectionList<Value:Hashable,Row:View>:View {
    let items:[Value]
    let selection:Value?
    let select:(Value)->Void
    @ViewBuilder let row:(Value,Bool)->Row
    @FocusState private var focused:Bool
    @Environment(\.isEnabled) private var enabled
    var body:some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing:0) {
                    ForEach(items,id:\.self) { item in
                        row(item,item==selection).id(item)
                    }
                }.frame(maxWidth:.infinity).environment(\.studioListFocused,focused && enabled)
            }
            .focusable(enabled).focused($focused).focusEffectDisabled()
            .simultaneousGesture(TapGesture().onEnded { if enabled { focused=true } })
            .onKeyPress(.upArrow) { move(-1) }
            .onKeyPress(.downArrow) { move(1) }
            .onChange(of:selection,initial:true) { _,value in
                if let value { proxy.scrollTo(value) }
            }
        }
    }
    private func move(_ distance:Int)->KeyPress.Result {
        guard enabled,!items.isEmpty else { return .ignored }
        let current=selection.flatMap { items.firstIndex(of:$0) }
        let next=current.map { min(max($0+distance,0),items.count-1) } ?? 0
        if selection != items[next] { select(items[next]) }
        return .handled
    }
}

struct StudioRule:View {
    var body:some View { Rectangle().fill(Style.hairline).frame(height:1).accessibilityHidden(true) }
}

private struct StudioDisclosureStyle:DisclosureGroupStyle {
    func makeBody(configuration:Configuration)->some View {
        VStack(alignment:.leading,spacing:0) {
            Button { configuration.isExpanded.toggle() } label:{
                HStack(spacing:8) {
                    Image(systemName:configuration.isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size:11,weight:.semibold)).foregroundStyle(Style.secondaryInk)
                        .frame(width:14).accessibilityHidden(true)
                    configuration.label
                    Spacer(minLength:0)
                }.padding(.horizontal,6).frame(maxWidth:.infinity,minHeight:32,alignment:.leading)
                    .contentShape(Rectangle())
            }.buttonStyle(StudioChoiceStyle(selected:false))
                .accessibilityValue(configuration.isExpanded ? "已展开" : "已折叠")
            if configuration.isExpanded { configuration.content }
        }
    }
}

struct StudioAxisReadout:View {
    @Environment(\.studioAccent) private var accent
    let values:[Double]
    var body:some View {
        let axes=["X","Y","Z"]
        HStack(spacing:0) {
            if values.count>=axes.count {
                ForEach(axes.indices,id:\.self) { index in
                    if index>0 { Rectangle().fill(accent.fill.opacity(0.22)).frame(width:1,height:30) }
                    VStack(spacing:4) {
                        Text(axes[index]).font(StudioTypography.caption).foregroundStyle(Style.secondaryInk)
                        Text(formatNumber(values[index])).monospacedDigit().font(.system(size:17,weight:.medium,design:.rounded))
                            .lineLimit(1).minimumScaleFactor(0.6).help(formatNumber(values[index])+" mm")
                    }.frame(maxWidth:.infinity).accessibilityElement(children:.combine)
                }
            } else { Text("尚未读取位置").font(StudioTypography.body).frame(maxWidth:.infinity) }
        }.foregroundStyle(accent.ink).frame(height:66).background(accent.canvas,in:RoundedRectangle(cornerRadius:12))
    }
}

struct StudioGroupBoxStyle:GroupBoxStyle {
    func makeBody(configuration:Configuration)->some View {
        VStack(alignment:.leading,spacing:12) {
            configuration.label.font(.system(size:13,weight:.semibold))
            configuration.content.frame(maxWidth:.infinity,alignment:.leading)
        }
        .padding(16)
        .background(Style.surface,in:RoundedRectangle(cornerRadius:12))
    }
}

struct StudioSectionTitle:View {
    let title:String
    var body:some View { Text(title).font(.system(size:12,weight:.semibold)).foregroundStyle(Style.ink).frame(maxWidth:.infinity,alignment:.leading).padding(.top,8) }
}

struct StudioActionSymbol:View {
    let event:Int
    nonisolated static func name(for event:Int)->String {
        [1:"arrow.down.to.line",2:"arrow.up.to.line",3:"eyedropper",4:"drop",5:"arrow.triangle.2.circlepath",6:"waveform",7:"clock",8:"repeat",9:"arrow.down.right"][event] ?? "circle"
    }
    var body:some View { Image(systemName:Self.name(for:event)).font(.system(size:12,weight:.medium)).frame(width:20).accessibilityHidden(true) }
}

struct ContextSaveControls:View {
    @ObservedObject var model:AppModel
    @Environment(\.studioAccent) private var accent
    let title:String
    var programScoped=false
    var body:some View {
        VStack(alignment:.trailing,spacing:4) {
            Button(title) { model.save() }.buttonStyle(.borderless).foregroundStyle(accent.ink)
                .font(StudioTypography.row).disabled(programScoped ? model.programEditingLocked : model.manualControlsLocked)
            Text(model.saveStatus).font(StudioTypography.caption).foregroundStyle(.secondary)
                .lineLimit(1).accessibilityLabel("保存状态："+model.saveStatus)
        }.fixedSize()
    }
}

extension View {
    func studioPanel()->some View {
        self.background(Style.surface,in:RoundedRectangle(cornerRadius:16))
            .overlay(RoundedRectangle(cornerRadius:16).strokeBorder(Style.line,lineWidth:0.8).allowsHitTesting(false))
    }
    func studioGroupLabel()->some View {
        self.font(.system(size:12,weight:.semibold)).foregroundStyle(Style.secondaryInk)
            .frame(maxWidth:.infinity,alignment:.leading).padding(.leading,10).padding(.top,16).padding(.bottom,6)
    }
    func studioTheme(_ accent:StudioAccent)->some View {
        environment(\.studioAccent,accent).tint(accent.button).groupBoxStyle(StudioGroupBoxStyle())
            .disclosureGroupStyle(StudioDisclosureStyle())
    }
    func studioLiquidPicker()->some View {
        self.font(StudioTypography.metadata).controlSize(.small)
            .frame(maxWidth:160,alignment:.trailing).frame(maxWidth:.infinity,alignment:.trailing)
    }
    func studioInput(width:CGFloat?=nil)->some View {
        modifier(StudioInputModifier(width:width))
    }
    func studioParameterRow()->some View {
        self.padding(.horizontal,10).padding(.vertical,6)
            .frame(minHeight:40)
            .background(Style.rowSurface,in:RoundedRectangle(cornerRadius:11))
    }
}

private struct StudioInputModifier:ViewModifier {
    @Environment(\.studioAccent) private var accent
    let width:CGFloat?
    @FocusState private var focused:Bool
    func body(content:Content)->some View {
        content.textFieldStyle(.plain)
            .focused($focused)
            .padding(.horizontal,8).padding(.vertical,5)
            .frame(minHeight:28)
            .background(Style.surface,in:RoundedRectangle(cornerRadius:8))
            .overlay(RoundedRectangle(cornerRadius:8).strokeBorder(focused ? accent.fill : Style.fieldBorder,lineWidth:focused ? 2 : 1).allowsHitTesting(false))
            .frame(width:width)
    }
}
