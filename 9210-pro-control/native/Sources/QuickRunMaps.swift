import SwiftUI

/// Read-only view of the plates saved on the selected worktable. Slot IDs and
/// the strip column use the labels printed on the deck (one-based).
struct QuickDeckMap: View {
    let plates: [JSONObject]
    let tips: Int
    let source: Int?
    let target: Int
    let unload: Int
    let column: Int
    let compact: Bool
    var extra: CGFloat = 0

    @Environment(\.studioAccent) private var accent
    @State private var page = 0

    private enum Usage {
        case tips, source, target, unload, idle, conflict
    }

    private func usage(_ number: Int) -> Usage {
        var matches: [Usage] = []
        if number == tips { matches.append(.tips) }
        if number == source { matches.append(.source) }
        if number == target { matches.append(.target) }
        if number == unload { matches.append(.unload) }
        return matches.count > 1 ? .conflict : (matches.first ?? .idle)
    }

    private func title(_ usage: Usage) -> String {
        switch usage {
        case .tips: return "新枪头"
        case .source: return "八联排 · 第 \(column) 列"
        case .target: return "目标板"
        case .unload: return "卸头空盒"
        case .idle: return "本次不用"
        case .conflict: return "板位冲突"
        }
    }

    var body: some View {
        let ordered = plates.sorted { $0.integer("Number") < $1.integer("Number") }
        let last = max(0, ordered.count - 1) / 8
        let current = min(page, last)
        let slots = Array(ordered.dropFirst(current * 8).prefix(8))
        let gap: CGFloat = compact ? 6 : 8
        let height: CGFloat = compact ? 132 : 300 + extra
        VStack(spacing: gap) {
            if last > 0 {
                HStack(spacing: 8) {
                    let elsewhere = ordered.enumerated().compactMap { index, plate -> String? in
                        let number = plate.integer("Number")
                        return index / 8 != current && usage(number) != .idle ? "T\(number)" : nil
                    }
                    if !elsewhere.isEmpty {
                        Text("其他页使用 " + elsewhere.joined(separator: "、"))
                            .font(StudioTypography.metadata).foregroundStyle(accent.ink).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Button { page = current - 1 } label: {
                        Image(systemName: "chevron.left").frame(width: 28, height: 26)
                    }.disabled(current == 0).accessibilityLabel("上一页板位")
                    Text("\(current + 1) / \(last + 1)").monospacedDigit().font(StudioTypography.metadata)
                    Button { page = current + 1 } label: {
                        Image(systemName: "chevron.right").frame(width: 28, height: 26)
                    }.disabled(current == last).accessibilityLabel("下一页板位")
                }.buttonStyle(StudioChoiceStyle(selected: false))
            }
            if slots.isEmpty {
                Text("未配置板位").foregroundStyle(accent.secondary)
                    .frame(maxWidth: .infinity).frame(height: height)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: gap), count: 4), spacing: gap) {
                    ForEach(slots.indices, id: \.self) { i in
                        tile(slots[i]).frame(height: (height - gap) / 2)
                    }
                }.frame(height: height, alignment: .top)
            }
        }
        .onChange(of: ordered.map { $0.integer("Number") }) { _, _ in page = 0 }
        .onChange(of: [tips, source ?? 0, target, unload]) { old, new in
            if let i = new.indices.first(where: { new[$0] != old[$0] && new[$0] > 0 }),
               let slot = ordered.firstIndex(where: { $0.integer("Number") == new[i] }) {
                page = slot / 8
            }
        }
    }

    private func tile(_ plate: JSONObject) -> some View {
        let number = plate.integer("Number")
        let material = plate.object("Material")
        let name = material.text("Name").isEmpty ? "未设耗材" : material.text("Name")
        let role = usage(number)
        let idle = role == .idle
        let unusedFill = accent.isDark ? accent.canvas.opacity(0.32) : Style.rowSurface
        let border = role == .conflict ? Color.red : (idle ? Style.line : accent.fill.opacity(role == .source ? 1 : 0.48))
        let shape = RoundedRectangle(cornerRadius: compact ? 8 : 11)
        let label = "T\(number) · \(title(role)) · \(name)"
        return VStack(spacing: compact ? 4 : 5) {
            HStack(spacing: 4) {
                Text("T\(number)").font(.system(size: compact ? 13 : 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(idle ? accent.secondary : accent.ink)
                Spacer(minLength: 0)
                if compact { roleLabel(role) }
            }
            if !compact {
                if idle || role == .conflict {
                    Spacer(minLength: 0)
                } else {
                    pattern(material, role: role).frame(height: 56 + extra * 0.31).accessibilityHidden(true)
                }
                roleLabel(role)
            }
            Text(name).font(compact ? StudioTypography.caption : StudioTypography.metadata)
                .foregroundStyle(idle ? Style.muted : accent.secondary)
                .lineLimit(compact ? 1 : 2).minimumScaleFactor(0.8).multilineTextAlignment(.center)
                .frame(height: compact ? 15 : 29, alignment: .top)
            if !compact && (idle || role == .conflict) { Spacer(minLength: 0) }
        }
        .padding(.horizontal, compact ? 7 : 9)
        .padding(.vertical, compact ? 0 : 7 + extra * 0.05)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(idle ? unusedFill : (role == .source ? accent.selection : accent.canvas), in: shape)
        .overlay(shape.strokeBorder(border, style: StrokeStyle(lineWidth: role == .source ? 1.35 : 1,
                                                               dash: idle ? [4, 3] : [])))
        .help(label).accessibilityElement(children: .ignore).accessibilityLabel(label)
    }

    private func roleLabel(_ role: Usage) -> some View {
        let color = role == .conflict ? Color.red : (role == .idle ? accent.secondary : accent.ink)
        return Text(title(role)).font(compact ? StudioTypography.metadata : StudioTypography.row)
            .foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.78)
    }

    private func pattern(_ material: JSONObject, role: Usage) -> some View {
        let rows = material.integer("HoleRow"), columns = material.integer("HoleColum")
        return Canvas { context, size in
            guard (1...48).contains(rows), (1...48).contains(columns) else { return }
            let pitch = min(size.width / CGFloat(columns + 1), size.height / CGFloat(rows + 1))
            let width = pitch * CGFloat(columns + 1), height = pitch * CGFloat(rows + 1)
            let x = (size.width - width) * 0.5, y = (size.height - height) * 0.5
            let outline = Path(roundedRect: CGRect(x: x, y: y, width: width, height: height).insetBy(dx: 0.5, dy: 0.5), cornerRadius: 4)
            context.fill(outline, with: .color(accent.isDark ? accent.surface : .white))
            context.stroke(outline, with: .color(accent.fill.opacity(0.55)), lineWidth: 1)
            if role == .source && (1...columns).contains(column) {
                let left = x + (CGFloat(column) - 0.5) * pitch
                let track = CGRect(x: left, y: y + pitch * 0.4, width: pitch, height: height - pitch * 0.8)
                context.fill(Path(roundedRect: track, cornerRadius: pitch / 2), with: .color(accent.ink))
            }
            let radius = pitch * 0.31
            for col in 1...columns {
                var dots = Path()
                for row in 1...rows {
                    dots.addEllipse(in: CGRect(x: x + CGFloat(col) * pitch - radius,
                                               y: y + CGFloat(row) * pitch - radius,
                                               width: radius * 2, height: radius * 2))
                }
                switch role {
                case .unload: context.stroke(dots, with: .color(accent.indicator.opacity(0.8)), lineWidth: 0.7)
                case .source:
                    let selected = accent.isDark ? accent.canvas : Color.white
                    let unused = accent.isDark ? accent.secondary.opacity(0.32) : accent.selection
                    context.fill(dots, with: .color(col == column ? selected : unused))
                case .tips: context.fill(dots, with: .color(accent.ink))
                default: context.fill(dots, with: .color(accent.indicator.opacity(0.76)))
                }
            }
        }
    }
}

/// A map of the intended coverage, separate from the lower-right rectangle
/// used for selecting the machine's anchor point in the program editor.
struct QuickWellMap: View {
    let source: Int?
    let target: Int
    let column: Int
    let completed: Int
    let active: Int?
    var extra: CGFloat = 0

    @Environment(\.studioAccent) private var accent

    private var currentFill: Color { accent.isDark ? accent.selection : .white }
    private var pendingLine: Color { (accent.isDark ? accent.secondary : accent.indicator).opacity(0.76) }

    private var progressLabel: String {
        if active == 0 && source == nil { return "整板混匀中" }
        if let active, (1...12).contains(active) { return "第 \(active) 列 · 已完成 \(completed) / 12 列" }
        if completed > 0 { return "已完成 \(completed) / 12 列" }
        return source == nil ? "整板原位混匀" : "每支管对应一行，共 12 孔"
    }

    var body: some View {
        VStack(spacing: 9) {
            HStack(spacing: 18) {
                if let source {
                    location(source, "八联排 · 第 \(column) 列")
                    Image(systemName: "arrow.right").foregroundStyle(accent.fill)
                }
                location(target, "96 孔板")
            }.frame(height: 24)
            wells.frame(height: 268 + extra).accessibilityHidden(true)
            HStack(spacing: 16) {
                Text(progressLabel).monospacedDigit()
                if active != nil || completed > 0 {
                    key("已完成", fill: accent.ink, line: accent.ink)
                    if active != nil { key("当前", fill: currentFill, line: accent.indicator) }
                    if completed < 12 && active != 0 { key("待处理", fill: accent.canvas, line: pendingLine) }
                }
            }.font(StudioTypography.metadata).foregroundStyle(accent.secondary).frame(height: 20)
        }.frame(maxWidth: .infinity).accessibilityElement(children: .combine)
    }

    private func location(_ number: Int, _ label: String) -> some View {
        HStack(spacing: 7) {
            Text("T\(number)").monospacedDigit().foregroundStyle(accent.ink)
                .padding(.horizontal, 8).padding(.vertical, 3).background(accent.selection, in: RoundedRectangle(cornerRadius: 6))
            Text(label)
        }.font(StudioTypography.section)
    }

    private func key(_ label: String, fill: Color, line: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(fill).overlay(Circle().strokeBorder(line, lineWidth: 1.5)).frame(width: 11, height: 11)
            Text(label)
        }
    }

    private var wells: some View {
        Canvas { context, size in
            let pitch = min(size.height / 9.5, size.width / (source == nil ? 13.5 : 16.5))
            let width = 13.5 * pitch, height = 9.5 * pitch
            let left = (size.width - width + (source == nil ? 0 : 3 * pitch)) / 2
            let top = (size.height - height) / 2
            let right = left + width
            let stripX = left - 2.15 * pitch
            let firstY = top + pitch * 1.6
            let board = Path(roundedRect: CGRect(x: left, y: top, width: width, height: height).insetBy(dx: 0.75, dy: 0.75), cornerRadius: 10)
            context.fill(board, with: .color(accent.canvas))
            context.stroke(board, with: .color(accent.fill.opacity(0.55)), lineWidth: 1)
            var axes = Path()
            axes.move(to: CGPoint(x: left + pitch, y: top + pitch * 0.25))
            axes.addLine(to: CGPoint(x: left + pitch, y: top + height - pitch * 0.25))
            axes.move(to: CGPoint(x: left + pitch * 0.25, y: top + pitch))
            axes.addLine(to: CGPoint(x: right - pitch * 0.25, y: top + pitch))
            context.stroke(axes, with: .color(accent.fill.opacity(0.23)), lineWidth: 1)
            let axisFont = Font.system(size: 12, weight: .medium, design: .monospaced)
            if source != nil {
                let track = CGRect(x: stripX - pitch * 0.31, y: firstY, width: pitch * 0.62, height: 7 * pitch)
                context.fill(Path(track), with: .color(accent.selection))
            }
            for row in 0..<8 {
                let y = firstY + CGFloat(row) * pitch
                let name = Text(WellAddress.rowLabel(row)).font(axisFont).foregroundColor(accent.secondary)
                context.draw(name, at: CGPoint(x: left + pitch / 2, y: y))
                if source != nil {
                    let tube = CGRect(x: stripX - pitch * 0.45, y: y - pitch * 0.45, width: pitch * 0.9, height: pitch * 0.9)
                    context.fill(Path(ellipseIn: tube), with: .color(accent.isDark ? accent.canvas : .white))
                    context.stroke(Path(ellipseIn: tube), with: .color(accent.fill), lineWidth: 1)
                    context.fill(Path(ellipseIn: tube.insetBy(dx: 3, dy: 3)), with: .color(accent.fill))
                    let end = CGPoint(x: left - pitch * 0.35, y: y)
                    var arrow = Path()
                    arrow.move(to: CGPoint(x: stripX + pitch * 0.72, y: y))
                    arrow.addLine(to: end)
                    arrow.move(to: CGPoint(x: end.x - 4, y: y - 3))
                    arrow.addLine(to: end)
                    arrow.addLine(to: CGPoint(x: end.x - 4, y: y + 3))
                    context.stroke(arrow, with: .color(accent.fill), lineWidth: 1.2)
                }
            }
            for col in 1...12 {
                let x = left + (CGFloat(col) + 0.72) * pitch
                let current = col == active || (source == nil && active == 0)
                let done = col <= completed
                let pending = active != nil || completed > 0
                let number = Text(String(col)).font(axisFont).foregroundColor(current ? accent.ink : accent.secondary)
                context.draw(number, at: CGPoint(x: x, y: top + pitch * 0.5))
                var dots = Path()
                let r = pitch * 0.34
                for row in 0..<8 {
                    let y = firstY + CGFloat(row) * pitch
                    dots.addEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
                }
                let fill = current ? currentFill : done ? accent.ink : pending ? accent.canvas : accent.selection
                let outline = current ? accent.indicator : done ? accent.ink : pending ? pendingLine : accent.indicator.opacity(0.89)
                context.fill(dots, with: .color(fill))
                context.stroke(dots, with: .color(outline), lineWidth: current ? 2.8 : 1)
            }
        }
    }
}
