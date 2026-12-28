import SwiftUI

struct StudioThemePicker:View {
    @Binding var selection:StudioAccent
    @State private var showing=false

    var body:some View {
        Button { showing.toggle() } label:{
            HStack(spacing:6) {
                Circle().fill(selection.indicator).frame(width:12,height:12)
                Text("主题").font(StudioTypography.caption)
                Text(selection.title).font(StudioTypography.metadata).foregroundStyle(selection.ink)
                Image(systemName:"chevron.up").font(.system(size:8,weight:.semibold))
            }.padding(.horizontal,8).frame(height:24).contentShape(Rectangle())
        }
        .buttonStyle(StudioChoiceStyle(selected:showing))
        .accessibilityLabel("主题").accessibilityValue(selection.title)
        .help("切换主题 · "+selection.title)
        .popover(isPresented:$showing,arrowEdge:.top) {
            StudioThemeGallery(selection:$selection)
                .studioTheme(selection)
                .preferredColorScheme(selection.scheme)
        }
    }
}

struct StudioThemeGallery:View {
    @Binding var selection:StudioAccent
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused:Bool
    private let columns=4

    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text("外观主题").font(StudioTypography.paneTitle)
                Spacer()
                Button("完成") { dismiss() }.buttonStyle(StudioButtonStyle(compact:true))
                    .keyboardShortcut(.defaultAction)
            }
            VStack(alignment:.leading,spacing:16) {
                options(dark:false)
                options(dark:true)
            }
            .focusable().focused($focused).focusEffectDisabled()
            .onKeyPress(.leftArrow) { move(-1) }
            .onKeyPress(.rightArrow) { move(1) }
            .onKeyPress(.upArrow) { move(-columns) }
            .onKeyPress(.downArrow) { move(columns) }
        }
        .padding(18)
        .frame(width:560)
        .background(selection.surface)
        .onAppear { focused=true }
        .onExitCommand { dismiss() }
    }

    private func options(dark:Bool)->some View {
        VStack(alignment:.leading,spacing:8) {
            Label(dark ? "深色":"浅色",systemImage:dark ? "moon.fill":"sun.max")
                .font(StudioTypography.section).foregroundStyle(selection.secondary)
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns:Array(repeating:GridItem(.fixed(122),spacing:12),count:columns),spacing:12) {
                ForEach(StudioAccent.allCases.filter { $0.isDark == dark }) { theme in
                    ThemeOption(theme:theme,selected:theme==selection) { selection=theme;focused=true }
                }
            }
        }
    }

    private func move(_ offset:Int)->KeyPress.Result {
        let themes=StudioAccent.allCases
        guard let current=themes.firstIndex(of:selection) else { return .ignored }
        let next=current+offset
        if themes.indices.contains(next) { selection=themes[next] }
        return .handled
    }
}

private struct ThemeOption:View {
    let theme:StudioAccent
    let selected:Bool
    let choose:()->Void
    @State private var hover=false
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.studioAccent) private var current

    var body:some View {
        let frame=RoundedRectangle(cornerRadius:10,style:.continuous)
        Button(action:choose) {
            VStack(spacing:7) {
                ThemeThumbnail(theme:theme)
                    .frame(width:114,height:74)
                    .clipShape(RoundedRectangle(cornerRadius:7,style:.continuous))
                    .padding(4)
                    .overlay(frame.strokeBorder(selected || hover ? current.indicator:current.ink.opacity(contrast == .increased ? 0.8:0.22),
                                                lineWidth:selected ? 2.5:hover ? 1.5:1))
                HStack(spacing:5) {
                    if selected { Image(systemName:"checkmark.circle.fill") }
                    Text(theme.title).font(StudioTypography.row)
                }
                .foregroundStyle(selected ? current.ink:Style.ink)
                .frame(height:18)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover=$0 }
        .accessibilityLabel(theme.title)
        .accessibilityAddTraits(selected ? .isSelected:[])
    }
}

/// A miniature of the real three-pane editor, including its selected row and well origin.
private struct ThemeThumbnail:View {
    let theme:StudioAccent

    var body:some View {
        Canvas { ctx,size in
            func rect(_ x:CGFloat,_ y:CGFloat,_ width:CGFloat,_ height:CGFloat,_ radius:CGFloat=0)->Path {
                Path(roundedRect:CGRect(x:x,y:y,width:width,height:height),cornerRadius:radius)
            }
            func block(_ path:Path,_ color:Color) { ctx.fill(path,with:.color(color)) }
            block(rect(0,0,size.width,size.height),theme.surface)
            ctx.fill(rect(0,0,114,14),with:.style(theme.toolbar))
            for x:CGFloat in [6,10,14] {
                block(Path(ellipseIn:CGRect(x:x,y:6,width:2.5,height:2.5)),theme.toolbarText.opacity(0.75))
            }
            block(rect(21,3,22,8,2),theme.darkToolbar ? theme.selection:theme.button)
            block(rect(47,6,13,2,1),theme.toolbarText.opacity(0.5))
            block(rect(64,6,13,2,1),theme.toolbarText.opacity(0.5))
            ctx.fill(rect(0,14,28,60),with:.style(theme.rail))
            block(rect(3,20,22,7,2),theme.button)
            for n in 0..<4 {
                block(rect(5,CGFloat(n)*7+32,CGFloat(n%2)*4+13,2,1),theme.ink.opacity(0.42))
            }
            block(rect(32,20,23,3,1),theme.ink)
            block(rect(31,29,44,8,2),theme.selection)
            for n in 0..<4 {
                let y=CGFloat(n)*8+32
                block(rect(34,y,3,2,1),theme.fill)
                block(rect(40,y,17,2,1),theme.ink.opacity(0.53))
                block(rect(63,y,9,2,1),theme.ink.opacity(0.53))
            }
            block(rect(78,14,1,60),theme.rule)
            block(rect(83,20,16,3,1),theme.ink)
            block(rect(83,27,27,21,3),theme.canvas)
            for row in 0..<4 {
                for col in 0..<6 {
                    let hole=CGRect(x:85.3+CGFloat(col)*4,y:30+CGFloat(row)*4,width:2.6,height:2.6)
                    block(Path(ellipseIn:hole),row==0 && col==0 ? theme.indicator:theme.fill.opacity(0.56))
                }
            }
            block(rect(83,52,22,2,1),theme.ink.opacity(0.45))
            block(rect(83,57,17,2,1),theme.ink.opacity(0.35))
            ctx.fill(rect(55,63,19,7,2),with:.style(theme.action))
        }.accessibilityHidden(true)
    }
}
