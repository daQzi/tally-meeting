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

/// Pure vector "Tally Meeting" (暖瓷声波纪要窗) brand mark:
/// Warm Porcelain ceramic chassis, precision brushed-silver bezel,
/// top dark espresso audio-readout strip with live waveform & terracotta tally lamp,
/// and a warm porcelain meeting-notes sheet beneath.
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

            // 1. Warm Porcelain Deck ceramic chassis
            let bodyGradient = Gradient(stops: [
                .init(color: Color(red: 0.980, green: 0.969, blue: 0.945), location: 0.00),
                .init(color: Color(red: 0.937, green: 0.918, blue: 0.878), location: 0.52),
                .init(color: Color(red: 0.867, green: 0.839, blue: 0.780), location: 1.00),
            ])
            ctx.fill(
                outerShape,
                with: .linearGradient(
                    bodyGradient,
                    startPoint: CGPoint(x: 256, y: 0),
                    endPoint: CGPoint(x: 256, y: 512)
                )
            )

            // Soft ceramic top-left specular sheen
            ctx.fill(
                outerShape,
                with: .radialGradient(
                    Gradient(colors: [.white.opacity(0.42), .clear]),
                    center: CGPoint(x: 175, y: 80),
                    startRadius: 18,
                    endRadius: 340
                )
            )

            if !fullBleed {
                // Crisp outer hairline for pure-white backgrounds + machined porcelain inner rim
                let outerRimPath = Path(roundedRect: canvasRect.insetBy(dx: 1, dy: 1), cornerRadius: 113, style: .continuous)
                ctx.stroke(
                    outerRimPath,
                    with: .color(Color(red: 0.545, green: 0.510, blue: 0.455).opacity(0.32)),
                    lineWidth: 2.0
                )
                let rimRect = canvasRect.insetBy(dx: 2.5, dy: 2.5)
                let rimPath = Path(roundedRect: rimRect, cornerRadius: 111.5, style: .continuous)
                ctx.stroke(
                    rimPath,
                    with: .linearGradient(
                        Gradient(stops: [
                            .init(color: .white.opacity(0.92), location: 0.00),
                            .init(color: Color(red: 0.788, green: 0.757, blue: 0.706).opacity(0.48), location: 0.50),
                            .init(color: Color(red: 0.604, green: 0.569, blue: 0.514).opacity(0.68), location: 1.00),
                        ]),
                        startPoint: CGPoint(x: 256, y: 0),
                        endPoint: CGPoint(x: 256, y: 512)
                    ),
                    lineWidth: 3.0
                )
            }

            // 2. Machined brushed-silver inner bezel (matching Tally Agent sibling geometry)
            let bezelInset: CGFloat = fullBleed ? 64 : (compact ? 48 : 54)
            let bezelRadius: CGFloat = fullBleed ? 66 : (compact ? 72 : 70)
            let bezelRect = canvasRect.insetBy(dx: bezelInset, dy: bezelInset)
            let bezelOuterPath = Path(roundedRect: bezelRect, cornerRadius: bezelRadius, style: .continuous)

            // Recessed outer groove framing silver bezel against warm porcelain body
            ctx.stroke(
                Path(roundedRect: bezelRect.insetBy(dx: -2, dy: -2), cornerRadius: bezelRadius + 2, style: .continuous),
                with: .color(Color(red: 0.227, green: 0.204, blue: 0.173).opacity(0.30)),
                lineWidth: compact ? 5 : 4
            )

            let silverGradient = Gradient(stops: [
                .init(color: Color(red: 0.969, green: 0.973, blue: 0.980), location: 0.00),
                .init(color: Color(red: 0.831, green: 0.855, blue: 0.890), location: 0.24),
                .init(color: Color(red: 0.635, green: 0.667, blue: 0.718), location: 0.52),
                .init(color: Color(red: 0.894, green: 0.914, blue: 0.941), location: 0.80),
                .init(color: Color(red: 0.706, green: 0.737, blue: 0.788), location: 1.00),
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
                    Gradient(colors: [.white.opacity(0.88), .white.opacity(0.12), .black.opacity(0.28)]),
                    startPoint: CGPoint(x: 256, y: bezelRect.minY),
                    endPoint: CGPoint(x: 256, y: bezelRect.maxY)
                ),
                lineWidth: compact ? 3 : 2.5
            )

            // 3. Recessed dual-zone interior: top espresso readout strip + bottom porcelain notes sheet
            let bezelThickness: CGFloat = compact ? 28 : 23
            let innerRect = bezelRect.insetBy(dx: bezelThickness, dy: bezelThickness)
            let innerRadius = max(24, bezelRadius - bezelThickness)
            let innerPath = Path(roundedRect: innerRect, cornerRadius: innerRadius, style: .continuous)
            let scale = innerRect.width / 358.0

            // Base warm porcelain note sheet fill
            let paperGradient = Gradient(colors: [
                Color(red: 1.000, green: 1.000, blue: 1.000),
                Color(red: 0.957, green: 0.941, blue: 0.910),
            ])
            ctx.fill(
                innerPath,
                with: .linearGradient(
                    paperGradient,
                    startPoint: CGPoint(x: 256, y: innerRect.minY),
                    endPoint: CGPoint(x: 256, y: innerRect.maxY)
                )
            )

            var innerCtx = ctx
            innerCtx.clip(to: innerPath)

            let topBarY = innerRect.minY + innerRect.height * (compact ? 0.39 : 0.345)
            let stripMidY = (innerRect.minY + topBarY) / 2

            // Top dark espresso acoustic readout strip
            let stripRect = CGRect(
                x: innerRect.minX,
                y: innerRect.minY,
                width: innerRect.width,
                height: topBarY - innerRect.minY
            )
            innerCtx.fill(
                Path(stripRect),
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.153, green: 0.141, blue: 0.125),
                        Color(red: 0.086, green: 0.082, blue: 0.075),
                    ]),
                    startPoint: CGPoint(x: 256, y: stripRect.minY),
                    endPoint: CGPoint(x: 256, y: stripRect.maxY)
                )
            )
            innerCtx.fill(
                Path(CGRect(x: stripRect.minX, y: stripRect.minY, width: stripRect.width, height: stripRect.height * 0.45)),
                with: .linearGradient(
                    Gradient(colors: [.white.opacity(0.05), .clear]),
                    startPoint: CGPoint(x: 256, y: stripRect.minY),
                    endPoint: CGPoint(x: 256, y: stripRect.minY + stripRect.height * 0.45)
                )
            )

            // Compact live waveform pills inside dark readout strip
            let waveBars: [(x: CGFloat, h: CGFloat, color: Color)] = compact
                ? [
                    (46, 30, Color(red: 0.918, green: 0.894, blue: 0.851)),
                    (78, 58, Color.white),
                    (110, 40, Color(red: 0.949, green: 0.608, blue: 0.471)),
                ]
                : [
                    (46, 28, Color(red: 0.918, green: 0.894, blue: 0.851)),
                    (72, 54, Color.white),
                    (98, 38, Color(red: 0.949, green: 0.608, blue: 0.471)),
                    (124, 20, Color(red: 0.918, green: 0.894, blue: 0.851)),
                ]
            let barW: CGFloat = (compact ? 18 : 14) * scale
            for bar in waveBars {
                let bh = bar.h * scale
                let bx = innerRect.minX + bar.x * scale
                let rect = CGRect(x: bx, y: stripMidY - bh / 2, width: barW, height: bh)
                innerCtx.fill(Path(roundedRect: rect, cornerRadius: barW / 2), with: .color(bar.color))
            }

            // Crisp hairline separator below dark strip
            innerCtx.fill(
                Path(CGRect(x: innerRect.minX, y: topBarY, width: innerRect.width, height: 3.0 * scale)),
                with: .color(Color(red: 0.812, green: 0.784, blue: 0.737))
            )

            // Editorial meeting-notes summary lines on porcelain sheet
            let dotR: CGFloat = (compact ? 13 : 10) * scale
            let row1Y = topBarY + (compact ? 58 : 62) * scale
            let dotCenter = CGPoint(x: innerRect.minX + 54 * scale, y: row1Y)
            innerCtx.fill(
                Path(ellipseIn: CGRect(x: dotCenter.x - dotR, y: dotCenter.y - dotR, width: dotR * 2, height: dotR * 2)),
                with: .color(BrushedReelTokens.light.signal)
            )

            let line1H: CGFloat = (compact ? 24 : 20) * scale
            let line1Rect = CGRect(
                x: innerRect.minX + 82 * scale,
                y: row1Y - line1H / 2,
                width: (compact ? 210 : 215) * scale,
                height: line1H
            )
            innerCtx.fill(
                Path(roundedRect: line1Rect, cornerRadius: line1H / 2),
                with: .color(Color(red: 0.137, green: 0.125, blue: 0.114))
            )

            let line2H: CGFloat = (compact ? 20 : 16) * scale
            let line2Rect = CGRect(
                x: innerRect.minX + 46 * scale,
                y: topBarY + (compact ? 108 : 112) * scale,
                width: (compact ? 245 : 255) * scale,
                height: line2H
            )
            innerCtx.fill(
                Path(roundedRect: line2Rect, cornerRadius: line2H / 2),
                with: .color(Color(red: 0.549, green: 0.525, blue: 0.490))
            )

            let line3Rect = CGRect(
                x: innerRect.minX + 46 * scale,
                y: topBarY + (compact ? 154 : 158) * scale,
                width: (compact ? 175 : 185) * scale,
                height: line2H
            )
            innerCtx.fill(
                Path(roundedRect: line3Rect, cornerRadius: line2H / 2),
                with: .color(Color(red: 0.722, green: 0.694, blue: 0.651))
            )

            // Inner recess border shadow
            innerCtx.stroke(
                innerPath,
                with: .color(Color(red: 0.165, green: 0.149, blue: 0.133).opacity(0.28)),
                lineWidth: compact ? 5 : 4
            )

            // 4. Luminous Terracotta-Amber Tally Lamp (top-right of dark readout strip)
            let lampCenter = CGPoint(
                x: innerRect.maxX - (compact ? 62 : 56) * scale,
                y: stripMidY
            )

            let spillRadius: CGFloat = (compact ? 98 : 84) * scale
            ctx.fill(
                Path(ellipseIn: CGRect(
                    x: lampCenter.x - spillRadius,
                    y: lampCenter.y - spillRadius,
                    width: spillRadius * 2,
                    height: spillRadius * 2
                )),
                with: .radialGradient(
                    Gradient(colors: [
                        Color(red: 0.910, green: 0.447, blue: 0.290).opacity(compact ? 0.56 : 0.44),
                        BrushedReelTokens.light.signal.opacity(0.14),
                        .clear,
                    ]),
                    center: lampCenter,
                    startRadius: 8,
                    endRadius: spillRadius
                )
            )

            // Machined metallic socket ring around LED
            let ringRadius: CGFloat = (compact ? 35 : 25) * scale
            let ringRect = CGRect(
                x: lampCenter.x - ringRadius,
                y: lampCenter.y - ringRadius,
                width: ringRadius * 2,
                height: ringRadius * 2
            )
            ctx.fill(
                Path(ellipseIn: ringRect.insetBy(dx: -2, dy: -2)),
                with: .color(.black.opacity(0.58))
            )
            ctx.fill(
                Path(ellipseIn: ringRect),
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.953, green: 0.961, blue: 0.973),
                        Color(red: 0.463, green: 0.494, blue: 0.541),
                        Color(red: 0.812, green: 0.839, blue: 0.878),
                    ]),
                    startPoint: CGPoint(x: ringRect.minX, y: ringRect.minY),
                    endPoint: CGPoint(x: ringRect.maxX, y: ringRect.maxY)
                )
            )

            // Luminous terracotta glass LED dome
            let ledRadius: CGFloat = (compact ? 28.0 : 19.5) * scale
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
                        .init(color: Color(red: 1.000, green: 0.902, blue: 0.839), location: 0.00),
                        .init(color: Color(red: 0.961, green: 0.553, blue: 0.384), location: 0.34),
                        .init(color: Color(red: 0.851, green: 0.420, blue: 0.263), location: 0.76),
                        .init(color: Color(red: 0.549, green: 0.216, blue: 0.098), location: 1.00),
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
