import AppKit
import TallyMeetingCore
import TallySharedUI
import SwiftUI

@MainActor
private final class MermaidRenderCache {
    final class ParsedBox: NSObject {
        let diagram: ParsedMermaidDiagram?
        init(_ diagram: ParsedMermaidDiagram?) { self.diagram = diagram }
    }

    final class LayoutBox: NSObject {
        let frames: [String: CGRect]
        let canvasSize: CGSize
        init(frames: [String: CGRect], canvasSize: CGSize) {
            self.frames = frames
            self.canvasSize = canvasSize
        }
    }

    static let shared = MermaidRenderCache()

    private let parseCache: NSCache<NSString, ParsedBox> = {
        let c = NSCache<NSString, ParsedBox>()
        c.countLimit = 32
        return c
    }()

    private let layoutCache: NSCache<NSString, LayoutBox> = {
        let c = NSCache<NSString, LayoutBox>()
        c.countLimit = 32
        return c
    }()

    func parse(_ code: String) -> ParsedMermaidDiagram? {
        let key = code as NSString
        if let cached = parseCache.object(forKey: key) {
            return cached.diagram
        }
        let parsed = MermaidDiagramParser.parse(code)
        parseCache.setObject(ParsedBox(parsed), forKey: key)
        return parsed
    }

    func flowchartLayout(forKey keyStr: String, compute: () -> ([String: CGRect], CGSize)) -> (frames: [String: CGRect], canvasSize: CGSize) {
        let key = keyStr as NSString
        if let cached = layoutCache.object(forKey: key) {
            return (cached.frames, cached.canvasSize)
        }
        let (frames, size) = compute()
        layoutCache.setObject(LayoutBox(frames: frames, canvasSize: size), forKey: key)
        return (frames, size)
    }
}

/// 零 WebView / 零外链 CDN 的纯 SwiftUI + Canvas 离线 Mermaid 图表渲染器
struct MermaidDiagramCanvasView: View {
    let mermaidCode: String
    @Environment(\.colorScheme) private var colorScheme
    @State private var showSourceCode: Bool = false

    private var isDark: Bool {
        ThemeManager.shared.effectiveIsDark(systemScheme: colorScheme)
    }

    private var paper: BrushedReelTokens.Palette {
        isDark ? BrushedReelTokens.dark : BrushedReelTokens.light
    }

    private var palette: PrismPalette {
        ThemeManager.shared.resolvedPalette(for: colorScheme)
    }

    private var parsed: ParsedMermaidDiagram? {
        MermaidRenderCache.shared.parse(mermaidCode)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Label("架构 / 时序图", systemImage: "flowchart")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(paper.meetingAccent)

                Spacer()

                if parsed != nil {
                    Picker("", selection: $showSourceCode) {
                        Text("图形").tag(false)
                        Text("源码").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 92)
                    .controlSize(.mini)
                    .help("在离线图形渲染视图与标准 Mermaid 源码之间切换")
                }

                Button("复制 Mermaid") {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString("```mermaid\n\(mermaidCode)\n```", forType: .string)
                }
                .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
                .help("复制标准 Mermaid 代码块以便粘贴到笔记或文档中")
            }

            if showSourceCode || parsed == nil {
                ScrollView(.horizontal, showsIndicators: true) {
                    Text(mermaidCode)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(paper.ink.opacity(0.88))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if let diagram = parsed {
                diagramBody(diagram)
            }
        }
        .padding(10)
        .background(isDark ? paper.stagePanel : paper.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isDark ? paper.stageHairline : paper.engraveDark, lineWidth: 0.75)
        )
    }

    @ViewBuilder
    private func diagramBody(_ diagram: ParsedMermaidDiagram) -> some View {
        switch diagram.kind {
        case .flowchartTopDown, .flowchartLeftRight:
            FlowchartNativeCanvas(cacheKey: mermaidCode, diagram: diagram, paper: paper, isDark: isDark)
        case .sequenceDiagram:
            SequenceNativeCanvas(diagram: diagram, paper: paper, isDark: isDark)
        }
    }
}

private struct FlowchartNativeCanvas: View {
    let cacheKey: String
    let diagram: ParsedMermaidDiagram
    let paper: BrushedReelTokens.Palette
    let isDark: Bool

    private struct LayoutResult {
        let frames: [String: CGRect]
        let canvasSize: CGSize
    }

    private var layout: LayoutResult {
        let cached = MermaidRenderCache.shared.flowchartLayout(forKey: cacheKey) {
            let res = computeFlowchartLayout(diagram)
            return (res.frames, res.canvasSize)
        }
        return LayoutResult(frames: cached.frames, canvasSize: cached.canvasSize)
    }

    var body: some View {
        let computed = layout
        let viewportHeight = min(280.0, max(130.0, computed.canvasSize.height))

        ScrollView([.horizontal, .vertical], showsIndicators: true) {
            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    for edge in diagram.edges {
                        guard let fromRect = computed.frames[edge.fromID],
                              let toRect = computed.frames[edge.toID] else { continue }
                        drawArrow(
                            in: &ctx,
                            fromRect: fromRect,
                            toRect: toRect,
                            isLeftRight: diagram.kind == .flowchartLeftRight,
                            label: edge.label,
                            isDashed: edge.isDashed
                        )
                    }
                }
                .frame(width: computed.canvasSize.width, height: computed.canvasSize.height)

                ForEach(diagram.nodes) { node in
                    if let rect = computed.frames[node.id] {
                        nodeBubble(node, rect: rect)
                            .position(x: rect.midX, y: rect.midY)
                    }
                }
            }
            .frame(width: computed.canvasSize.width, height: computed.canvasSize.height)
        }
        .frame(height: viewportHeight)
    }

    private func nodeBubble(_ node: MermaidNode, rect: CGRect) -> some View {
        let strokeColor: Color = switch node.shape {
        case .diamond: paper.stateCaution.opacity(0.85)
        case .circle: paper.meetingAccent.opacity(0.9)
        default: paper.stateInfo.opacity(0.8)
        }
        let cornerRadius: CGFloat = switch node.shape {
        case .rectangle: 5
        case .rounded: 10
        case .diamond: 12
        case .circle: rect.height / 2
        }

        return Text(node.label)
            .font(.system(size: 10, weight: .medium))
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .foregroundStyle(paper.ink)
            .padding(.horizontal, 6)
            .frame(width: rect.width, height: rect.height)
            .background(isDark ? Color.black.opacity(0.45) : paper.surface, in: RoundedRectangle(cornerRadius: cornerRadius))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(strokeColor, lineWidth: 1.1)
            )
    }

    private func computeFlowchartLayout(_ diagram: ParsedMermaidDiagram) -> LayoutResult {
        var outgoing: [String: [String]] = [:]
        var indegree: [String: Int] = [:]
        for node in diagram.nodes {
            indegree[node.id] = 0
        }
        for edge in diagram.edges {
            outgoing[edge.fromID, default: []].append(edge.toID)
            indegree[edge.toID, default: 0] += 1
        }

        // BFS 分层，使用 visited 保护避免环路死循环
        var layerOf: [String: Int] = [:]
        var queue: [String] = diagram.nodes.filter { (indegree[$0.id] ?? 0) == 0 }.map(\.id)
        if queue.isEmpty, let first = diagram.nodes.first {
            queue = [first.id]
        }
        for root in queue {
            layerOf[root] = 0
        }

        var idx = 0
        while idx < queue.count {
            let cur = queue[idx]
            idx += 1
            let curLayer = layerOf[cur] ?? 0
            for nxt in outgoing[cur] ?? [] {
                if layerOf[nxt] == nil {
                    layerOf[nxt] = curLayer + 1
                    queue.append(nxt)
                }
            }
        }
        for node in diagram.nodes where layerOf[node.id] == nil {
            layerOf[node.id] = 0
        }

        var buckets: [Int: [MermaidNode]] = [:]
        for node in diagram.nodes {
            buckets[layerOf[node.id] ?? 0, default: []].append(node)
        }

        let sortedLayers = buckets.keys.sorted()
        let nodeW: CGFloat = 108
        let nodeH: CGFloat = 34
        let layerGap: CGFloat = 38
        let siblingGap: CGFloat = 16
        let padding: CGFloat = 16

        var frames: [String: CGRect] = [:]
        let maxSiblings = max(1, buckets.values.map(\.count).max() ?? 1)

        if diagram.kind == .flowchartLeftRight {
            let totalHeight = padding * 2 + CGFloat(maxSiblings) * nodeH + CGFloat(max(0, maxSiblings - 1)) * siblingGap
            let totalWidth = padding * 2 + CGFloat(sortedLayers.count) * nodeW + CGFloat(max(0, sortedLayers.count - 1)) * layerGap

            for (layerIdx, key) in sortedLayers.enumerated() {
                let nodes = buckets[key] ?? []
                let layerContentH = CGFloat(nodes.count) * nodeH + CGFloat(max(0, nodes.count - 1)) * siblingGap
                let startY = (totalHeight - layerContentH) / 2
                let x = padding + CGFloat(layerIdx) * (nodeW + layerGap)
                for (sibIdx, node) in nodes.enumerated() {
                    let y = startY + CGFloat(sibIdx) * (nodeH + siblingGap)
                    frames[node.id] = CGRect(x: x, y: y, width: nodeW, height: nodeH)
                }
            }
            return LayoutResult(frames: frames, canvasSize: CGSize(width: max(330, totalWidth), height: max(130, totalHeight)))
        } else {
            let totalWidth = padding * 2 + CGFloat(maxSiblings) * nodeW + CGFloat(max(0, maxSiblings - 1)) * siblingGap
            let totalHeight = padding * 2 + CGFloat(sortedLayers.count) * nodeH + CGFloat(max(0, sortedLayers.count - 1)) * layerGap

            for (layerIdx, key) in sortedLayers.enumerated() {
                let nodes = buckets[key] ?? []
                let layerContentW = CGFloat(nodes.count) * nodeW + CGFloat(max(0, nodes.count - 1)) * siblingGap
                let startX = (totalWidth - layerContentW) / 2
                let y = padding + CGFloat(layerIdx) * (nodeH + layerGap)
                for (sibIdx, node) in nodes.enumerated() {
                    let x = startX + CGFloat(sibIdx) * (nodeW + siblingGap)
                    frames[node.id] = CGRect(x: x, y: y, width: nodeW, height: nodeH)
                }
            }
            return LayoutResult(frames: frames, canvasSize: CGSize(width: max(330, totalWidth), height: max(130, totalHeight)))
        }
    }

    private func drawArrow(
        in ctx: inout GraphicsContext,
        fromRect: CGRect,
        toRect: CGRect,
        isLeftRight: Bool,
        label: String,
        isDashed: Bool
    ) {
        let start: CGPoint
        let end: CGPoint
        if isLeftRight {
            if fromRect.minX <= toRect.minX {
                start = CGPoint(x: fromRect.maxX, y: fromRect.midY)
                end = CGPoint(x: toRect.minX, y: toRect.midY)
            } else {
                start = CGPoint(x: fromRect.minX, y: fromRect.midY)
                end = CGPoint(x: toRect.maxX, y: toRect.midY)
            }
        } else {
            if fromRect.minY <= toRect.minY {
                start = CGPoint(x: fromRect.midX, y: fromRect.maxY)
                end = CGPoint(x: toRect.midX, y: toRect.minY)
            } else {
                start = CGPoint(x: fromRect.midX, y: fromRect.minY)
                end = CGPoint(x: toRect.midX, y: toRect.maxY)
            }
        }

        var path = Path()
        path.move(to: start)
        path.addLine(to: end)

        let style = StrokeStyle(lineWidth: 1.25, dash: isDashed ? [4, 3] : [])
        ctx.stroke(path, with: .color(paper.meetingAccent.opacity(0.85)), style: style)

        // 箭头
        let angle = atan2(end.y - start.y, end.x - start.x)
        let arrowLen: CGFloat = 6.5
        let p1 = CGPoint(
            x: end.x - arrowLen * cos(angle - .pi / 6),
            y: end.y - arrowLen * sin(angle - .pi / 6)
        )
        let p2 = CGPoint(
            x: end.x - arrowLen * cos(angle + .pi / 6),
            y: end.y - arrowLen * sin(angle + .pi / 6)
        )
        var head = Path()
        head.move(to: end)
        head.addLine(to: p1)
        head.addLine(to: p2)
        head.closeSubpath()
        ctx.fill(head, with: .color(paper.meetingAccent))

        if !label.isEmpty {
            let mid = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
            let resolved = ctx.resolve(
                Text(label)
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(paper.ink)
            )
            let size = resolved.measure(in: CGSize(width: 90, height: 18))
            let bg = CGRect(x: mid.x - size.width / 2 - 4, y: mid.y - size.height / 2 - 2, width: size.width + 8, height: size.height + 4)
            ctx.fill(Path(roundedRect: bg, cornerRadius: 4), with: .color(isDark ? .black.opacity(0.75) : paper.surface))
            ctx.draw(resolved, at: mid, anchor: .center)
        }
    }
}

private struct SequenceNativeCanvas: View {
    let diagram: ParsedMermaidDiagram
    let paper: BrushedReelTokens.Palette
    let isDark: Bool

    var body: some View {
        let count = max(1, diagram.nodes.count)
        let colW: CGFloat = 112
        let padding: CGFloat = 16
        let headerH: CGFloat = 30
        let rowH: CGFloat = 38
        let totalWidth = max(330, padding * 2 + CGFloat(count) * colW)
        let totalHeight = max(140, padding * 2 + headerH + CGFloat(max(1, diagram.edges.count)) * rowH + 14)
        let viewportHeight = min(280.0, totalHeight)

        let colCenterByID: [String: CGFloat] = Dictionary(
            uniqueKeysWithValues: diagram.nodes.enumerated().map { idx, node in
                (node.id, padding + CGFloat(idx) * colW + colW / 2)
            }
        )

        ScrollView([.horizontal, .vertical], showsIndicators: true) {
            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    // 生命线
                    for node in diagram.nodes {
                        guard let x = colCenterByID[node.id] else { continue }
                        var line = Path()
                        line.move(to: CGPoint(x: x, y: padding + headerH))
                        line.addLine(to: CGPoint(x: x, y: totalHeight - padding))
                        ctx.stroke(line, with: .color(paper.ink.opacity(0.24)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    }

                    // 时序消息箭头
                    for (idx, edge) in diagram.edges.enumerated() {
                        guard let x1 = colCenterByID[edge.fromID],
                              let x2 = colCenterByID[edge.toID] else { continue }
                        let y = padding + headerH + 22 + CGFloat(idx) * rowH

                        if abs(x1 - x2) < 1 {
                            var loop = Path()
                            loop.move(to: CGPoint(x: x1, y: y - 6))
                            loop.addLine(to: CGPoint(x: x1 + 24, y: y - 6))
                            loop.addLine(to: CGPoint(x: x1 + 24, y: y + 8))
                            loop.addLine(to: CGPoint(x: x1, y: y + 8))
                            ctx.stroke(loop, with: .color(paper.meetingAccent), lineWidth: 1.2)
                        } else {
                            var arrow = Path()
                            arrow.move(to: CGPoint(x: x1, y: y))
                            arrow.addLine(to: CGPoint(x: x2, y: y))
                            ctx.stroke(
                                arrow,
                                with: .color(paper.meetingAccent.opacity(0.88)),
                                style: StrokeStyle(lineWidth: 1.25, dash: edge.isDashed ? [4, 3] : [])
                            )
                            let dir: CGFloat = x2 > x1 ? 1 : -1
                            var head = Path()
                            head.move(to: CGPoint(x: x2, y: y))
                            head.addLine(to: CGPoint(x: x2 - 6 * dir, y: y - 3.5))
                            head.addLine(to: CGPoint(x: x2 - 6 * dir, y: y + 3.5))
                            head.closeSubpath()
                            ctx.fill(head, with: .color(paper.meetingAccent))
                        }

                        if !edge.label.isEmpty {
                            let midX = abs(x1 - x2) < 1 ? x1 + 30 : (x1 + x2) / 2
                            let text = ctx.resolve(
                                Text(edge.label)
                                    .font(.system(size: 9))
                                    .foregroundStyle(paper.ink.opacity(0.92))
                            )
                            ctx.draw(text, at: CGPoint(x: midX, y: y - 9), anchor: .center)
                        }
                    }
                }
                .frame(width: totalWidth, height: totalHeight)

                ForEach(diagram.nodes) { node in
                    if let cx = colCenterByID[node.id] {
                        Text(node.label)
                            .font(.system(size: 10, weight: .semibold))
                            .lineLimit(1)
                            .foregroundStyle(paper.ink)
                            .padding(.horizontal, 6)
                            .frame(width: colW - 14, height: headerH)
                            .background(isDark ? Color.black.opacity(0.55) : paper.surface, in: RoundedRectangle(cornerRadius: 7))
                            .overlay(
                                RoundedRectangle(cornerRadius: 7)
                                    .strokeBorder(paper.meetingAccent.opacity(0.75), lineWidth: 1)
                            )
                            .position(x: cx, y: padding + headerH / 2)
                    }
                }
            }
            .frame(width: totalWidth, height: totalHeight)
        }
        .frame(height: viewportHeight)
    }
}
