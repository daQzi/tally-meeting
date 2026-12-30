import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// Rendered by shared/brand/generate_brand_assets.py using BrushedReelTokens.
private let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()

/// Pure vector "Tally Meeting" (Flight Deck 声波纪要窗) sibling brand mark:
/// Shares Tally Remote's deep Flight Deck midnight-slate chassis, machined brushed-silver bezel,
/// and luminous signal-red tally lamp — paired with Meeting's dual-track acoustic waveform
/// and structured notes lines in Flight Deck silver, violet (#8E7CF8), and emerald (#1DB954).
struct TallyMeetingMark: View {
    var compact: Bool = false
    var fullBleed: Bool = false

    var body: some View {
        Canvas { ctx, size in
            let s = min(size.width, size.height) / 512.0
            ctx.scaleBy(x: s, y: s)

            let canvasRect = CGRect(x: 0, y: 0, width: 512, height: 512)
            let outerShape = fullBleed
                ? Path(canvasRect)
                : Path(roundedRect: canvasRect, cornerRadius: 114, style: .continuous)

            // 1. Deep anodized Flight Deck midnight-slate chassis (identical to Tally Remote)
            let bodyGradient = Gradient(colors: [
                Color(red: 0.176, green: 0.208, blue: 0.290),
                Color(red: 0.102, green: 0.118, blue: 0.176),
                Color(red: 0.055, green: 0.067, blue: 0.102),
            ])
            ctx.fill(
                outerShape,
                with: .linearGradient(
                    bodyGradient,
                    startPoint: CGPoint(x: 256, y: 0),
                    endPoint: CGPoint(x: 256, y: 512)
                )
            )

            // Subtle Flight Deck violet-tinted radial sheen on upper-left chassis
            ctx.fill(
                outerShape,
                with: .radialGradient(
                    Gradient(colors: [Color(red: 0.557, green: 0.486, blue: 0.973).opacity(0.18), .clear]),
                    center: CGPoint(x: 180, y: 82),
                    startRadius: 20,
                    endRadius: 340
                )
            )

            if !fullBleed {
                // Machined top-edge highlight & crisp outer border
                let rimRect = canvasRect.insetBy(dx: 2, dy: 2)
                let rimPath = Path(roundedRect: rimRect, cornerRadius: 112, style: .continuous)
                ctx.stroke(
                    rimPath,
                    with: .linearGradient(
                        Gradient(colors: [.white.opacity(0.26), .white.opacity(0.04), .black.opacity(0.48)]),
                        startPoint: CGPoint(x: 256, y: 0),
                        endPoint: CGPoint(x: 256, y: 512)
                    ),
                    lineWidth: 3.5
                )
            }

            // 2. Machined brushed-silver inner bezel (matching Tally Remote sibling geometry)
            let bezelInset: CGFloat = fullBleed ? 64 : (compact ? 48 : 54)
            let bezelRadius: CGFloat = fullBleed ? 66 : (compact ? 72 : 70)
            let bezelRect = canvasRect.insetBy(dx: bezelInset, dy: bezelInset)
            let bezelOuterPath = Path(roundedRect: bezelRect, cornerRadius: bezelRadius, style: .continuous)

            // Recessed outer groove behind silver bezel
            ctx.stroke(
                Path(roundedRect: bezelRect.insetBy(dx: -2, dy: -2), cornerRadius: bezelRadius + 2, style: .continuous),
                with: .color(.black.opacity(0.68)),
                lineWidth: compact ? 5 : 4
            )

            let silverGradient = Gradient(stops: [
                .init(color: Color(red: 0.96, green: 0.97, blue: 0.99), location: 0.00),
                .init(color: Color(red: 0.82, green: 0.85, blue: 0.89), location: 0.24),
                .init(color: Color(red: 0.62, green: 0.66, blue: 0.72), location: 0.52),
                .init(color: Color(red: 0.88, green: 0.91, blue: 0.94), location: 0.80),
                .init(color: Color(red: 0.69, green: 0.73, blue: 0.79), location: 1.00),
            ])
            ctx.fill(
                bezelOuterPath,
                with: .linearGradient(
                    silverGradient,
                    startPoint: CGPoint(x: bezelRect.minX, y: bezelRect.minY),
                    endPoint: CGPoint(x: bezelRect.maxX, y: bezelRect.maxY)
                )
            )

            // Specular catchlight along the upper-left silver bevel
            ctx.stroke(
                Path(roundedRect: bezelRect.insetBy(dx: 1.5, dy: 1.5), cornerRadius: bezelRadius - 1.5, style: .continuous),
                with: .linearGradient(
                    Gradient(colors: [.white.opacity(0.85), .white.opacity(0.10), .black.opacity(0.32)]),
                    startPoint: CGPoint(x: 256, y: bezelRect.minY),
                    endPoint: CGPoint(x: 256, y: bezelRect.maxY)
                ),
                lineWidth: compact ? 3 : 2.5
            )

            // 3. Recessed Flight Deck cockpit interior: dual-track audio header + structured notes pane
            let bezelThickness: CGFloat = compact ? 28 : 23
            let innerRect = bezelRect.insetBy(dx: bezelThickness, dy: bezelThickness)
            let innerRadius = max(24, bezelRadius - bezelThickness)
            let innerPath = Path(roundedRect: innerRect, cornerRadius: innerRadius, style: .continuous)
            let scale = innerRect.width / 358.0

            let windowGradient = Gradient(colors: [
                Color(red: 0.149, green: 0.141, blue: 0.212),
                Color(red: 0.106, green: 0.114, blue: 0.157),
                Color(red: 0.078, green: 0.086, blue: 0.122),
            ])
            ctx.fill(
                innerPath,
                with: .linearGradient(
                    windowGradient,
                    startPoint: CGPoint(x: 256, y: innerRect.minY),
                    endPoint: CGPoint(x: 256, y: innerRect.maxY)
                )
            )

            var innerCtx = ctx
            innerCtx.clip(to: innerPath)

            let topBarY = innerRect.minY + innerRect.height * (compact ? 0.36 : 0.315)
            let stripMidY = (innerRect.minY + topBarY) / 2

            // Subtle header sheen matching Tally Remote
            innerCtx.fill(
                Path(CGRect(x: innerRect.minX, y: innerRect.minY, width: innerRect.width, height: topBarY - innerRect.minY)),
                with: .linearGradient(
                    Gradient(colors: [.white.opacity(0.055), .clear]),
                    startPoint: CGPoint(x: 256, y: innerRect.minY),
                    endPoint: CGPoint(x: 256, y: topBarY)
                )
            )

            // Engraved horizontal header groove
            let grooveW: CGFloat = compact ? 7.0 : 4.0
            let hiW: CGFloat = compact ? 2.5 : 1.5
            innerCtx.fill(
                Path(CGRect(x: innerRect.minX, y: topBarY - grooveW / 2, width: innerRect.width, height: grooveW)),
                with: .color(Color(red: 0.031, green: 0.039, blue: 0.071))
            )
            innerCtx.fill(
                Path(CGRect(x: innerRect.minX, y: topBarY + grooveW / 2, width: innerRect.width, height: hiW)),
                with: .color(.white.opacity(compact ? 0.16 : 0.11))
            )

            // Dual-track live acoustic waveform pills inside top readout bar
            let waveBars: [(x: CGFloat, h: CGFloat, color: Color)] = compact
                ? [
                    (46, 30, Color(red: 0.85, green: 0.88, blue: 0.94)),
                    (78, 56, Color(red: 0.659, green: 0.608, blue: 1.000)),
                    (110, 38, BrushedReelTokens.dark.stateOk),
                ]
                : [
                    (44, 26, Color(red: 0.78, green: 0.82, blue: 0.90)),
                    (70, 52, Color(red: 0.961, green: 0.969, blue: 0.988)),
                    (96, 38, Color(red: 0.659, green: 0.608, blue: 1.000)),
                    (122, 46, BrushedReelTokens.dark.stateOk),
                    (148, 22, Color(red: 0.78, green: 0.82, blue: 0.90)),
                ]
            let barW: CGFloat = (compact ? 18 : 13.5) * scale
            for bar in waveBars {
                let bh = bar.h * scale
                let bx = innerRect.minX + bar.x * scale
                let rect = CGRect(x: bx, y: stripMidY - bh / 2, width: barW, height: bh)
                innerCtx.fill(
                    Path(roundedRect: rect.offsetBy(dx: 0, dy: 2 * scale), cornerRadius: barW / 2),
                    with: .color(.black.opacity(0.4))
                )
                innerCtx.fill(Path(roundedRect: rect, cornerRadius: barW / 2), with: .color(bar.color))
            }

            // Structured Flight Deck meeting notes bars inside main pane
            let shadowDy = 3.0 * scale
            let row1Y = topBarY + (compact ? 58 : 66) * scale
            let dotR: CGFloat = (compact ? 13 : 10.5) * scale
            let dotCenter = CGPoint(x: innerRect.minX + 56 * scale, y: row1Y)
            // Live emerald marker dot with subtle halo
            innerCtx.fill(
                Path(ellipseIn: CGRect(x: dotCenter.x - dotR * 2.0, y: dotCenter.y - dotR * 2.0, width: dotR * 4.0, height: dotR * 4.0)),
                with: .radialGradient(
                    Gradient(colors: [BrushedReelTokens.dark.stateOk.opacity(0.36), .clear]),
                    center: dotCenter,
                    startRadius: 2,
                    endRadius: dotR * 2.0
                )
            )
            innerCtx.fill(
                Path(ellipseIn: CGRect(x: dotCenter.x - dotR, y: dotCenter.y - dotR, width: dotR * 2, height: dotR * 2)),
                with: .color(BrushedReelTokens.dark.stateOk)
            )

            // Row 1: Primary brushed-silver summary bar (matches Tally Remote chevron metal gradient)
            let line1H: CGFloat = (compact ? 25 : 21) * scale
            let line1Rect = CGRect(
                x: innerRect.minX + 86 * scale,
                y: row1Y - line1H / 2,
                width: (compact ? 206 : 216) * scale,
                height: line1H
            )
            innerCtx.fill(
                Path(roundedRect: line1Rect.offsetBy(dx: 0, dy: shadowDy), cornerRadius: line1H / 2),
                with: .color(.black.opacity(0.45))
            )
            innerCtx.fill(
                Path(roundedRect: line1Rect, cornerRadius: line1H / 2),
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.961, green: 0.969, blue: 0.988),
                        Color(red: 0.714, green: 0.753, blue: 0.831),
                    ]),
                    startPoint: CGPoint(x: line1Rect.midX, y: line1Rect.minY),
                    endPoint: CGPoint(x: line1Rect.midX, y: line1Rect.maxY)
                )
            )

            // Row 2: Highlighted Flight Deck violet key-point bar (matches Tally Remote `_` cursor gradient)
            let line2H: CGFloat = (compact ? 22 : 18) * scale
            let line2Rect = CGRect(
                x: innerRect.minX + 46 * scale,
                y: topBarY + (compact ? 110 : 122) * scale,
                width: (compact ? 246 : 256) * scale,
                height: line2H
            )
            innerCtx.fill(
                Path(roundedRect: line2Rect.offsetBy(dx: 0, dy: shadowDy), cornerRadius: line2H / 2),
                with: .color(.black.opacity(0.45))
            )
            innerCtx.fill(
                Path(roundedRect: line2Rect, cornerRadius: line2H / 2),
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.659, green: 0.608, blue: 1.000),
                        Color(red: 0.522, green: 0.443, blue: 0.961),
                    ]),
                    startPoint: CGPoint(x: line2Rect.minX, y: line2Rect.midY),
                    endPoint: CGPoint(x: line2Rect.maxX, y: line2Rect.midY)
                )
            )

            // Row 3: Muted slate supporting line
            let line3Rect = CGRect(
                x: innerRect.minX + 46 * scale,
                y: topBarY + (compact ? 156 : 170) * scale,
                width: (compact ? 174 : 186) * scale,
                height: line2H
            )
            innerCtx.fill(
                Path(roundedRect: line3Rect.offsetBy(dx: 0, dy: shadowDy), cornerRadius: line2H / 2),
                with: .color(.black.opacity(0.40))
            )
            innerCtx.fill(
                Path(roundedRect: line3Rect, cornerRadius: line2H / 2),
                with: .color(Color(red: 0.506, green: 0.518, blue: 0.612))
            )

            // Inner recess border shadow
            innerCtx.stroke(
                innerPath,
                with: .color(.black.opacity(0.75)),
                lineWidth: compact ? 6 : 5
            )

            // 4. Signal-Red Tally Lamp (top-right of header bar — identical to Tally Remote)
            let lampCenter = CGPoint(
                x: innerRect.maxX - (compact ? 62 : 58) * scale,
                y: stripMidY
            )

            let spillRadius: CGFloat = (compact ? 105 : 88) * scale
            ctx.fill(
                Path(ellipseIn: CGRect(
                    x: lampCenter.x - spillRadius,
                    y: lampCenter.y - spillRadius,
                    width: spillRadius * 2,
                    height: spillRadius * 2
                )),
                with: .radialGradient(
                    Gradient(colors: [
                        BrushedReelTokens.light.signal.opacity(compact ? 0.56 : 0.44),
                        BrushedReelTokens.light.signal.opacity(0.14),
                        .clear,
                    ]),
                    center: lampCenter,
                    startRadius: 8,
                    endRadius: spillRadius
                )
            )

            // Machined metallic socket ring around LED
            let ringRadius: CGFloat = (compact ? 37 : 26) * scale
            let ringRect = CGRect(
                x: lampCenter.x - ringRadius,
                y: lampCenter.y - ringRadius,
                width: ringRadius * 2,
                height: ringRadius * 2
            )
            ctx.fill(
                Path(ellipseIn: ringRect.insetBy(dx: -2, dy: -2)),
                with: .color(.black.opacity(0.65))
            )
            ctx.fill(
                Path(ellipseIn: ringRect),
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.92, green: 0.94, blue: 0.97),
                        Color(red: 0.45, green: 0.49, blue: 0.55),
                        Color(red: 0.80, green: 0.83, blue: 0.88),
                    ]),
                    startPoint: CGPoint(x: ringRect.minX, y: ringRect.minY),
                    endPoint: CGPoint(x: ringRect.maxX, y: ringRect.maxY)
                )
            )

            // Luminous crimson glass LED dome
            let ledRadius: CGFloat = (compact ? 29.5 : 20.5) * scale
            let ledRect = CGRect(
                x: lampCenter.x - ledRadius,
                y: lampCenter.y - ledRadius,
                width: ledRadius * 2,
                height: ledRadius * 2
            )
            ctx.fill(
                Path(ellipseIn: ledRect),
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: Color(red: 1.00, green: 0.82, blue: 0.78), location: 0.00),
                        .init(color: Color(red: 1.00, green: 0.34, blue: 0.28), location: 0.34),
                        .init(color: Color(red: 0.93, green: 0.16, blue: 0.16), location: 0.76),
                        .init(color: Color(red: 0.62, green: 0.06, blue: 0.08), location: 1.00),
                    ]),
                    center: CGPoint(x: lampCenter.x - ledRadius * 0.22, y: lampCenter.y - ledRadius * 0.22),
                    startRadius: 1,
                    endRadius: ledRadius * 1.15
                )
            )

            // Crisp specular lens catchlight
            let spotW = ledRadius * 0.56
            let spotH = ledRadius * 0.38
            let spotRect = CGRect(
                x: lampCenter.x - ledRadius * 0.48,
                y: lampCenter.y - ledRadius * 0.52,
                width: spotW,
                height: spotH
            )
            ctx.fill(
                Path(ellipseIn: spotRect),
                with: .color(.white.opacity(compact ? 0.58 : 0.66))
            )
        }
    }
}

@MainActor
private func renderMark(pixels: Int, compact: Bool = false, fullBleed: Bool = false) -> CGImage {
    let view = TallyMeetingMark(compact: compact, fullBleed: fullBleed)
        .frame(width: 512, height: 512)
    let renderer = ImageRenderer(content: view)
    renderer.scale = CGFloat(pixels) / 512.0
    return renderer.cgImage!
}

private func png(_ image: CGImage, _ size: Int, scale: CGFloat = 1, shadow: Bool = false, opaque: Bool = false) -> Data {
    let bitmap = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: (opaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue
    )!
    bitmap.interpolationQuality = .high
    let frame = CGRect(x: 0, y: 0, width: size, height: size)
    if shadow {
        let unit = frame.width * scale / 512.0
        bitmap.setShadow(
            offset: CGSize(width: 0, height: -10 * unit),
            blur: 18 * unit,
            color: CGColor(gray: 0, alpha: 0.26)
        )
    }
    let inset = frame.width * (1 - scale) / 2
    bitmap.draw(image, in: frame.insetBy(dx: inset, dy: inset))
    let bytes = NSMutableData()
    let dest = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, bitmap.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(dest))
    return bytes as Data
}

private func write(_ data: Data, _ name: String) throws {
    let url = root.appendingPathComponent(name)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url, options: .atomic)
}

private func windowsIcon(_ full: CGImage, _ small: CGImage) -> Data {
    let icons = [16, 24, 32, 48, 64, 128, 256].map { ($0, png($0 <= 48 ? small : full, $0, scale: $0 <= 48 ? 0.96 : 0.92)) }
    var ico = Data([0, 0, 1, 0, UInt8(icons.count), 0])
    var offset = 6 + 16 * icons.count
    for (size, bytes) in icons {
        let edge = UInt8(truncatingIfNeeded: size)
        ico.append(contentsOf: [edge, edge, 0, 0, 1, 0, 32, 0])
        for value in [bytes.count, offset] { withUnsafeBytes(of: UInt32(value).littleEndian) { ico.append(contentsOf: $0) } }
        offset += bytes.count
    }
    for (_, bytes) in icons { ico.append(bytes) }
    return ico
}

private func icnsData(_ entries: [(String, Data)]) -> Data {
    var body = Data()
    for (fourCC, payload) in entries {
        body.append(contentsOf: fourCC.utf8)
        let chunkLen = UInt32(8 + payload.count).bigEndian
        withUnsafeBytes(of: chunkLen) { body.append(contentsOf: $0) }
        body.append(payload)
    }
    var file = Data("icns".utf8)
    let totalLen = UInt32(8 + body.count).bigEndian
    withUnsafeBytes(of: totalLen) { file.append(contentsOf: $0) }
    file.append(body)
    return file
}

@main
struct MeetingBrandAssets {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        let full = renderMark(pixels: 2048, compact: false, fullBleed: false)
        let small = renderMark(pixels: 512, compact: true, fullBleed: false)

        // macOS AppIcon.icns (standard Apple squircle grid ~84% with subtle shadow)
        let folder = "apps/macos/build/AppIcon.iconset"
        let icnsMap: [(size: Int, scale: Int, fourCC: String)] = [
            (16, 1, "icp4"),
            (16, 2, "ic11"),
            (32, 1, "icp5"),
            (32, 2, "ic12"),
            (128, 1, "ic07"),
            (128, 2, "ic13"),
            (256, 1, "ic08"),
            (256, 2, "ic14"),
            (512, 1, "ic09"),
            (512, 2, "ic10"),
        ]
        var icnsEntries: [(String, Data)] = []
        for item in icnsMap {
            let px = item.size * item.scale
            let icon = item.size <= 32
                ? png(small, px, scale: 0.92)
                : png(full, px, scale: 0.84, shadow: true)
            let suffix = item.scale == 2 ? "@2x" : ""
            try write(icon, "\(folder)/icon_\(item.size)x\(item.size)\(suffix).png")
            icnsEntries.append((item.fourCC, icon))
        }
        let icns = icnsData(icnsEntries)
        try write(icns, "apps/macos/Resources/AppIcon.icns")
        guard CommandLine.arguments.contains("--all") else { return }

        // Master transparent Meeting mark & Windows native assets (kept outside shared.lock.json)
        try write(png(full, 2048, scale: 0.92), "shared/brand/TallyMeeting.png")
        try write(png(full, 512, scale: 0.94), "apps/windows/Resources/TallyMeeting.png")
        try write(windowsIcon(full, small), "apps/windows/Resources/TallyMeeting.ico")
    }
}
