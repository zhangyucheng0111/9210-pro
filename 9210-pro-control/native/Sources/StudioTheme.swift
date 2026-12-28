import SwiftUI
import AppKit

enum StudioAccent:String,CaseIterable,Identifiable {
    case frost,olive,persimmon
    case midnight,iris,champagne,rosewood,titanium
    case graphite,nebula,glacier,obsidian
    static let preference="studioAccent"
    static let standard=StudioAccent.frost
    var id:String { rawValue }
    var title:String {
        switch self {
        case .frost:return "雾蓝"
        case .olive:return "橄榄绿"
        case .persimmon:return "陶橙"
        case .midnight:return "深海蓝"
        case .iris:return "鸢尾紫"
        case .champagne:return "香槟金"
        case .rosewood:return "玫瑰木"
        case .titanium:return "钛银灰"
        case .graphite:return "石墨蓝"
        case .nebula:return "星云紫"
        case .glacier:return "冰川青"
        case .obsidian:return "黑曜金"
        }
    }
    var isDark:Bool {
        switch self {
        case .graphite,.nebula,.glacier,.obsidian:return true
        default:return false
        }
    }
    var scheme:ColorScheme { isDark ? .dark:.light }
    var appearance:NSAppearance? { NSAppearance(named:isDark ? .darkAqua:.aqua) }
    var darkToolbar:Bool { isDark || self == .midnight || self == .rosewood }
    private struct Palette {
        var accent:Int,ink:Int,button:Int,selection:Int,canvas:Int,titleBar:Int
        var surface:Int,secondary:Int
    }
    private var palette:Palette {
        switch self {
        case .frost:
            return Palette(accent:0x507797,ink:0x304D69,button:0x3D6383,selection:0xD5E5F0,canvas:0xF0F5F8,
                           titleBar:0x304760,surface:0xFDFEFF,secondary:0x485C6B)
        case .olive:
            return Palette(accent:0x707D50,ink:0x404D29,button:0x536336,selection:0xDFE7CD,canvas:0xF3F5EC,
                           titleBar:0x39422B,surface:0xFEFEFA,secondary:0x545B46)
        case .persimmon:
            return Palette(accent:0xB45A33,ink:0x80391E,button:0x9B4621,selection:0xF6DCCB,canvas:0xFBF2ED,
                           titleBar:0x69311F,surface:0xFFFDFA,secondary:0x6B5145)
        case .midnight:
            return Palette(accent:0x2672AA,ink:0x13416C,button:0x14558C,selection:0xCDE7FC,canvas:0xEAF2FA,
                           titleBar:0x10233D,surface:0xFCFDFF,secondary:0x44586F)
        case .iris:
            return Palette(accent:0x7863B5,ink:0x4E387E,button:0x644C9E,selection:0xE4DAFB,canvas:0xF1EEFA,
                           titleBar:0x41375F,surface:0xFEFDFF,secondary:0x5D536E)
        case .champagne:
            return Palette(accent:0xA27736,ink:0x684710,button:0x7A541F,selection:0xF3E1BA,canvas:0xF8F3E8,
                           titleBar:0x564125,surface:0xFFFEFA,secondary:0x625440)
        case .rosewood:
            return Palette(accent:0xAC5368,ink:0x75293F,button:0x923D56,selection:0xF5D9E0,canvas:0xFAEFF0,
                           titleBar:0x552B39,surface:0xFFFCFB,secondary:0x6C4E56)
        case .titanium:
            return Palette(accent:0x576170,ink:0x252F40,button:0x364152,selection:0xD9E0EA,canvas:0xEFF1F4,
                           titleBar:0x282F39,surface:0xFCFCFD,secondary:0x4D5662)
        case .graphite:
            return Palette(accent:0x64B1FF,ink:0xAED6FF,button:0x1263CA,selection:0x233F60,canvas:0x1C1C1E,
                           titleBar:0x252527,surface:0x2C2C2E,secondary:0xBEC4CC)
        case .nebula:
            return Palette(accent:0xB99BFF,ink:0xDFCDFF,button:0x7449BA,selection:0x453362,canvas:0x191620,
                           titleBar:0x282236,surface:0x2B2636,secondary:0xC8BED6)
        case .glacier:
            return Palette(accent:0x66D3ED,ink:0xB7EEFF,button:0x09677F,selection:0x164455,canvas:0x101C24,
                           titleBar:0x192C38,surface:0x1D2F39,secondary:0xB2C9D1)
        case .obsidian:
            return Palette(accent:0xF6B85E,ink:0xFFDE9E,button:0x8B5A17,selection:0x523B21,canvas:0x1D1916,
                           titleBar:0x2B2520,surface:0x302924,secondary:0xD1C2B4)
        }
    }
    private func rgb(_ hex:Int)->NSColor {
        NSColor(srgbRed:CGFloat(hex>>16)/255,green:CGFloat((hex>>8)&255)/255,blue:CGFloat(hex&255)/255,alpha:1)
    }
    private func swatch(_ hex:Int)->Color { Color(nsColor:rgb(hex)) }
    var color:NSColor { rgb(palette.accent) }
    var titleBarColor:NSColor { rgb(palette.titleBar) }
    var buttonColor:NSColor { rgb(palette.button) }
    var selectionColor:NSColor { rgb(palette.selection) }
    var canvasColor:NSColor { rgb(palette.canvas) }
    var surfaceColor:NSColor { rgb(palette.surface) }
    var inkColor:NSColor { rgb(palette.ink) }
    var secondaryColor:NSColor { rgb(palette.secondary) }
    // A solid button needs white text. Thin marks need contrast against the panel.
    var indicatorColor:NSColor { isDark ? color:buttonColor }
    var indicator:Color { Color(nsColor:indicatorColor) }
    var fill:Color { Color(nsColor:color) }
    var ink:Color { Color(nsColor:inkColor) }
    var button:Color { Color(nsColor:buttonColor) }
    var selection:Color { Color(nsColor:selectionColor) }
    var canvas:Color { Color(nsColor:canvasColor) }
    var surface:Color { Color(nsColor:surfaceColor) }
    var secondary:Color { Color(nsColor:secondaryColor) }
    var textSurface:Color { isDark ? surface:Color(nsColor:.textBackgroundColor) }
    var rule:Color { ink.opacity(0.16) }
    var toolbarText:Color { darkToolbar ? swatch(0xF1F7FF):swatch(0x202020) }
    var toolbarMark:Color {
        if self == .rosewood { return swatch(0xFFBFC1) }
        return self == .midnight ? swatch(0x79D5FF):indicator
    }
    var toolbarCaption:Color {
        if self == .rosewood { return swatch(0xFBDCE2) }
        return self == .midnight ? swatch(0xCDDEF0):secondary
    }

    // Keep the gradient stops addressable for contrast checks. The data surface stays flat.
    var toolbarStops:[NSColor] {
        let stops:[Int]
        switch self {
        case .midnight:stops=[0x10233D,0x173C62,0x1B4E72,0x172F50]
        case .iris:stops=[0xE1E1FA,0xF1EBFF,0xFAEBF5,0xE2E7FB]
        case .champagne:stops=[0xE8D4B0,0xF6EBD2,0xFFFAEB,0xEFE0C0,0xF8EFDF]
        case .rosewood:stops=[0x442534,0x642E42,0x7B394D,0x542637]
        case .titanium:stops=[0xF8FAFC,0xE9EDF2,0xE0E5EB,0xD7DDE5]
        case .frost:stops=[0xDBE7F0,0xF7FAFC,0xDDEAF4]
        case .olive:stops=[0xDCE3C9,0xF4F5E9,0xEAEAD8]
        case .persimmon:stops=[0xF4D5C2,0xF9E7D9,0xFAF0E9]
        case .graphite:stops=[0x29292C,0x2D2E32,0x262629]
        case .nebula:stops=[0x282236,0x372C48,0x30263D,0x251F30]
        case .glacier:stops=[0x192C38,0x1B3846,0x15313D]
        case .obsidian:stops=[0x2B2520,0x3C3023,0x302720]
        }
        return stops.map(rgb)
    }
    var toolbar:LinearGradient {
        LinearGradient(colors:toolbarStops.map { Color(nsColor:$0) },
                       startPoint:self == .titanium ? .top:.leading,endPoint:self == .titanium ? .bottom:.trailing)
    }
    var worktop:LinearGradient {
        let stops:[Int]
        switch self {
        case .midnight:stops=[0xD3E6F7,0xEFF5FB,0xDEEBF7]
        case .iris:stops=[0xE2DEF9,0xF7F0F8,0xE4E7FC]
        case .champagne:stops=[0xF2E4C9,0xFBF7EF,0xEFE4D2]
        case .rosewood:stops=[0xF2DADE,0xFBF2EE,0xF2E0E4]
        case .titanium:stops=[0xDBE0E8,0xF3F5F7,0xDFE3E9]
        case .frost:stops=[0xDDE9F1,0xF5F8FA,0xE3ECF5]
        case .olive:stops=[0xE6EAD7,0xF9F9F2,0xE8EDDD]
        case .persimmon:stops=[0xF6E2D6,0xFCF6F1,0xF7E9DD]
        case .graphite:stops=[0x202023,palette.canvas,0x18181A]
        case .nebula:stops=[0x211C2F,palette.canvas,0x211924]
        case .glacier:stops=[0x122633,palette.canvas,0x10222B]
        case .obsidian:stops=[0x261F18,palette.canvas,0x191714]
        }
        return LinearGradient(colors:stops.map(swatch),startPoint:.topLeading,endPoint:.bottomTrailing)
    }
    var rail:LinearGradient {
        LinearGradient(colors:[isDark ? surface:selection,canvas,canvas],startPoint:.top,endPoint:.bottom)
    }
    var actionStops:[NSColor] {
        let stops:[Int]
        switch self {
        case .midnight:stops=[0x1B659F,palette.button,0x144773]
        case .iris:stops=[0x7456AB,palette.button,0x584893]
        case .champagne:stops=[0x8E682B,palette.button,0x674418]
        case .rosewood:stops=[0xA3445F,palette.button,0x812F48]
        case .titanium:stops=[0x515E70,0x3C4757,palette.button,0x293340]
        case .frost:stops=[0x4E7392,palette.button,0x34546E]
        case .olive:stops=[0x647446,palette.button,0x49572D]
        case .persimmon:stops=[0xAD542F,palette.button,0x873B1B]
        case .graphite:stops=[0x1A6CDA,palette.button,0x0D59B9]
        case .nebula:stops=[0x8055C7,palette.button,0x6940AD]
        case .glacier:stops=[0x097590,palette.button,0x0A5D73]
        case .obsidian:stops=[0x99651C,palette.button,0x805015]
        }
        return stops.map(rgb)
    }
    var action:LinearGradient {
        LinearGradient(colors:actionStops.map { Color(nsColor:$0) },startPoint:.top,endPoint:.bottom)
    }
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

enum Style {
    // Shared neutral details used inside both SwiftUI and AppKit-hosted views.
    private static func adaptive(_ light:NSColor,_ dark:NSColor)->Color {
        Color(nsColor:NSColor(name:nil) { appearance in
            appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua ? dark:light
        })
    }
    static let ink=adaptive(NSColor(white:0.125,alpha:1),NSColor(white:0.94,alpha:1))
    static let surface=adaptive(.white,NSColor(white:0.19,alpha:1))
    static let line=adaptive(NSColor(white:0,alpha:0.11),NSColor(white:1,alpha:0.15))
    static let muted=Color.secondary
    static let graphite=adaptive(NSColor(srgbRed:0.186,green:0.193,blue:0.21,alpha:1),NSColor(white:0.88,alpha:1))
    static let secondaryInk=adaptive(NSColor(srgbRed:0.38,green:0.39,blue:0.41,alpha:1),NSColor(white:0.75,alpha:1))
    static let hairline=adaptive(NSColor(white:0.90,alpha:1),NSColor(white:1,alpha:0.13))
    static let rowSurface=adaptive(NSColor(white:0,alpha:0.026),NSColor(white:1,alpha:0.05))
    static let tableHeader=adaptive(NSColor(white:0,alpha:0.045),NSColor(white:1,alpha:0.075))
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
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovering=false
    var primary=false
    var compact=false
    func makeBody(configuration:Configuration)->some View {
        let hovered=enabled && hovering
        let dark=scheme == .dark && accent.darkToolbar
        let shape=RoundedRectangle(cornerRadius:compact ? 8 : 10,style:.continuous)
        let face=dark ? Color.white.opacity(hovered ? 0.22:0.10) : (hovered ? accent.canvas:accent.surface)
        let edge=dark ? Color.white.opacity(contrast == .increased || hovered ? 0.5:accent.isDark ? 0.16:0.36)
                      : accent.ink.opacity(contrast == .increased || hovered ? 0.68:0.27)
        return configuration.label.font(compact ? StudioTypography.metadata : StudioTypography.row)
            .padding(.horizontal,compact ? 9 : primary ? 17 : 12).frame(height:compact ? 28 : primary ? 34 : 30)
            .foregroundStyle(configuration.role == .destructive ? Color.red : (primary || dark ? Color.white : Style.ink))
            .background {
                if primary {
                    shape.fill(accent.action)
                        .overlay(shape.fill(Color.black.opacity(configuration.isPressed ? 0.22:hovered ? 0.09:0)))
                        .shadow(color:(accent.isDark ? Color.black:accent.ink).opacity(enabled && !configuration.isPressed ? 0.18:0),radius:3,y:2)
                } else {
                    shape.fill(face).overlay(shape.strokeBorder(edge))
                }
            }
            .contentShape(shape)
            .opacity(enabled ? (configuration.isPressed && !primary ? 0.7:1) : 0.40)
            .onHover { hovering=$0 }
    }
}

struct StudioActiveTab:View {
    @Environment(\.studioAccent) private var accent
    @Environment(\.colorSchemeContrast) private var contrast
    var body:some View {
        let shape=RoundedRectangle(cornerRadius:10,style:.continuous)
        shape.fill(accent.selection)
            .overlay {
                if accent.isDark { shape.strokeBorder(accent.indicator.opacity(contrast == .increased ? 1:0.55)) }
            }
    }
}

struct StudioNavigationStyle:ButtonStyle {
    @Environment(\.studioAccent) private var accent
    @State private var hovering=false
    let selected:Bool
    func makeBody(configuration:Configuration)->some View {
        let shape=RoundedRectangle(cornerRadius:10,style:.continuous)
        return configuration.label.font(StudioTypography.row)
            .foregroundStyle(selected ? (accent.darkToolbar ? accent.ink:Color.white):accent.toolbarText)
            .background {
                if selected {
                    if accent.darkToolbar { StudioActiveTab() }
                    else { shape.fill(accent.action) }
                } else {
                    shape.fill(accent.toolbarText.opacity(hovering ? 0.09:0))
                }
            }
            .contentShape(shape).opacity(configuration.isPressed ? 0.75:1)
            .onHover { hovering=$0 }
    }
}

struct StudioChoiceStyle:ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.studioAccent) private var accent
    @Environment(\.studioListFocused) private var listFocused
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovering=false
    let selected:Bool
    func makeBody(configuration:Configuration)->some View {
        configuration.label.font(StudioTypography.row)
            .foregroundStyle(selected ? accent.ink : Style.ink)
            .background(selected ? accent.selection : accent.fill.opacity(hovering && enabled ? 0.07 : 0),in:RoundedRectangle(cornerRadius:10))
            .overlay {
                if selected && contrast == .increased {
                    RoundedRectangle(cornerRadius:10).strokeBorder(accent.ink,lineWidth:1.5).allowsHitTesting(false)
                }
            }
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
    @Environment(\.studioAccent) private var accent
    func makeBody(configuration:Configuration)->some View {
        VStack(alignment:.leading,spacing:12) {
            configuration.label.font(.system(size:13,weight:.semibold))
            configuration.content.frame(maxWidth:.infinity,alignment:.leading)
        }
        .padding(16)
        .background(accent.surface,in:RoundedRectangle(cornerRadius:12))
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
        modifier(StudioPanelModifier())
    }
    func studioGroupLabel()->some View {
        self.font(.system(size:12,weight:.semibold)).foregroundStyle(Style.secondaryInk)
            .frame(maxWidth:.infinity,alignment:.leading).padding(.leading,10).padding(.top,16).padding(.bottom,6)
    }
    func studioTheme(_ accent:StudioAccent)->some View {
        environment(\.studioAccent,accent).environment(\.colorScheme,accent.scheme)
            .tint(accent.indicator).groupBoxStyle(StudioGroupBoxStyle())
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

private struct StudioPanelModifier:ViewModifier {
    @Environment(\.studioAccent) private var accent
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content:Content)->some View {
        let shape=RoundedRectangle(cornerRadius:16,style:.continuous)
        content.background {
            if contrast == .increased || accent == .titanium {
                shape.fill(accent.surface).overlay(shape.strokeBorder(accent.ink.opacity(contrast == .increased ? 0.65:0.22)))
            } else if accent.isDark {
                shape.fill(accent.surface).overlay(shape.strokeBorder(Color.white.opacity(0.09)))
                    .shadow(color:Color.black.opacity(0.15),radius:5,y:2)
            } else {
                shape.fill(accent.surface).shadow(color:accent.ink.opacity(0.105),radius:9,y:3)
            }
        }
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
            .background(accent.isDark ? accent.canvas:accent.surface,in:RoundedRectangle(cornerRadius:8))
            .overlay(RoundedRectangle(cornerRadius:8).strokeBorder(focused ? accent.indicator : accent.ink.opacity(0.27),lineWidth:focused ? 2 : 1).allowsHitTesting(false))
            .frame(width:width)
    }
}
