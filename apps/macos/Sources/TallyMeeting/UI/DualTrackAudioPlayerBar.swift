@preconcurrency import AVFoundation
import SwiftUI
import TallyMeetingCore
import TallySharedCore
import TallySharedUI

/// 本地双声道音频播放控制器（支持转写行点击跳转 Seek、倍速 `1x/1.25x/1.5x/2x` 与精确时间回读）。
@Observable
@MainActor
public final class SessionAudioPlaybackController {
    public private(set) var loadedURL: URL?
    public private(set) var isPlaying: Bool = false
    public private(set) var currentTime: TimeInterval = 0
    public private(set) var duration: TimeInterval = 0
    public private(set) var playbackRate: Float = 1.0
    public private(set) var waveform: SessionAudioRecorder.DualTrackWaveform?

    private var players: [AVAudioPlayer] = []
    private var index = 0
    private var player: AVAudioPlayer? { players.indices.contains(index) ? players[index] : nil }
    private var pollTask: Task<Void, Never>?
    private var waveformTask: Task<Void, Never>?
    public private(set) var failed = false
    public static let supportedRates: [Float] = [1.0, 1.25, 1.5, 2.0]

    public init() {}

    public func load(filePath: String) {
        guard !filePath.isEmpty else { unload(); return }
        let anchor = URL(fileURLWithPath: filePath)
        guard loadedURL != anchor || failed else { return }
        unload()
        do {
            let urls = try RecordingSegments.files(path: filePath, directory: SessionAudioRecorder.recordingsDirectoryURL())
            players = try urls.map { url in
                let p = try AVAudioPlayer(contentsOf: url)
                p.enableRate = true
                return p
            }
            let durations = players.map(\.duration)
            let total = durations.reduce(0, +)
            guard total.isFinite, total > 0 else { throw CocoaError(.fileReadCorruptFile) }
            duration = total
            loadedURL = anchor
            waveformTask = Task { @MainActor [weak self] in
                var left: [Float] = [], right: [Float] = []
                for (url, length) in zip(urls, durations) {
                    let count = max(1, Int((84 * length / total).rounded()))
                    let wf = await SessionAudioRecorder.extractDualTrackWaveform(from: url, barCount: count)
                    guard !Task.isCancelled else { return }
                    if let wf, wf.leftPeaks.count == count, wf.rightPeaks.count == count {
                        left += wf.leftPeaks
                        right += wf.rightPeaks
                    } else {
                        left += Array(repeating: 0, count: count)
                        right += Array(repeating: 0, count: count)
                    }
                }
                self?.waveform = .init(durationSeconds: total, leftPeaks: left, rightPeaks: right)
            }
        } catch { failed = true }
    }

    public func unload() {
        pollTask?.cancel()
        waveformTask?.cancel()
        player?.stop()
        players = []
        index = 0
        loadedURL = nil
        failed = false
        isPlaying = false
        currentTime = 0
        duration = 0
        waveform = nil
    }

    public func togglePlayPause() {
        if isPlaying {
            player?.pause()
            pollTask?.cancel()
            isPlaying = false
        } else {
            seek(to: currentTime >= duration ? 0 : currentTime)
        }
    }

    public func seek(to seconds: TimeInterval, autoPlay: Bool = true) {
        let target = max(0, min(duration, seconds))
        guard let position = RecordingSegments.position(seconds: target, durations: players.map(\.duration)) else { return }
        pollTask?.cancel()
        player?.pause()
        index = position.index
        currentTime = target
        player?.currentTime = position.time
        player?.rate = playbackRate
        isPlaying = autoPlay && target < duration && player?.play() == true
        failed = autoPlay && target < duration && !isPlaying
        if isPlaying { startPolling() }
    }

    public func cyclePlaybackRate() {
        let idx = Self.supportedRates.firstIndex(of: playbackRate) ?? 0
        playbackRate = Self.supportedRates[(idx + 1) % Self.supportedRates.count]
        player?.rate = playbackRate
    }

    private func startPolling() {
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(90))
                guard !Task.isCancelled, let self, let player = self.player else { break }
                let offset = self.players.prefix(self.index).reduce(0) { $0 + $1.duration }
                if player.isPlaying {
                    self.currentTime = offset + player.currentTime
                } else if self.index + 1 < self.players.count {
                    self.index += 1
                    self.currentTime = offset + player.duration
                    self.player?.currentTime = 0
                    self.player?.rate = self.playbackRate
                    self.isPlaying = self.player?.play() == true
                    if !self.isPlaying { self.failed = true; break }
                } else {
                    self.currentTime = self.duration
                    self.isPlaying = false
                    break
                }
            }
        }
    }
}

/// Flight Deck 风格 `24pt` 双声道柱状波形播放条（左轨系统音 `Acoustic Teal` + 右轨麦克风 `Info Blue`）
struct DualTrackAudioPlayerBar: View {
    @Bindable var playback: SessionAudioPlaybackController
    let palette: PrismPalette
    let paper: BrushedReelTokens.Palette
    var onRetranscribe: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button {
                playback.togglePlayPause()
            } label: {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(paper.meetingAccentInk)
                    .frame(width: 28, height: 28)
                    .background(paper.meetingAccent, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(playback.isPlaying ? L10n.tr("record.pausePlay", default: "暂停播放") : L10n.tr("record.play", default: "播放录音"))
            .help(playback.isPlaying ? L10n.tr("record.pausePlay", default: "暂停播放") : L10n.tr("record.play", default: "播放录音"))

            Text(formatClock(playback.currentTime))
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(paper.ink)
                .frame(width: 38, alignment: .trailing)

            GeometryReader { geo in
                let progress = playback.duration > 0 ? min(1, max(0, playback.currentTime / playback.duration)) : 0
                Canvas { ctx, size in
                    let leftPeaks = playback.waveform?.leftPeaks ?? Array(repeating: 0.22, count: 64)
                    let rightPeaks = playback.waveform?.rightPeaks ?? Array(repeating: 0.12, count: 64)
                    let barW: CGFloat = 3
                    let gap: CGFloat = 2
                    let step = barW + gap
                    let visibleBars = max(1, Int((size.width + gap) / step))
                    let midY = size.height / 2

                    for i in 0..<visibleBars {
                        let ratio = Double(i) / Double(max(1, visibleBars - 1))
                        let srcIdx = min(leftPeaks.count - 1, Int(ratio * Double(max(0, leftPeaks.count - 1))))
                        let lAmp = CGFloat(max(0.10, leftPeaks[srcIdx]))
                        let rAmp = CGFloat(srcIdx < rightPeaks.count ? max(0.06, rightPeaks[srcIdx]) : 0.08)
                        let played = ratio <= progress
                        let x = CGFloat(i) * step

                        let upperH = max(2, lAmp * (size.height * 0.46))
                        let lowerH = max(2, rAmp * (size.height * 0.42))
                        let upperRect = CGRect(x: x, y: midY - upperH - 0.5, width: barW, height: upperH)
                        let lowerRect = CGRect(x: x, y: midY + 0.5, width: barW, height: lowerH)

                        ctx.fill(
                            Path(roundedRect: upperRect, cornerRadius: 1.5),
                            with: .color(played ? paper.meetingAccent : paper.tertiary.opacity(0.32))
                        )
                        ctx.fill(
                            Path(roundedRect: lowerRect, cornerRadius: 1.5),
                            with: .color(played ? paper.stateInfo : paper.tertiary.opacity(0.22))
                        )
                    }
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { val in
                            let fraction = max(0, min(1, val.location.x / max(1, geo.size.width)))
                            playback.seek(to: Double(fraction) * playback.duration, autoPlay: playback.isPlaying)
                        }
                )
            }
            .frame(height: 24)
            .accessibilityElement()
            .accessibilityLabel(L10n.tr("record.play", default: "播放录音"))
            .accessibilityValue(formatClock(playback.currentTime) + " / " + formatClock(playback.duration))
            .accessibilityAdjustableAction { direction in
                playback.seek(to: playback.currentTime + (direction == .increment ? 5 : -5), autoPlay: playback.isPlaying)
            }
            .help("拖拽双轨波形定位（上轨：系统音 · 下轨：麦克风），也可点击任意转写行直接跳转")

            Text(formatClock(playback.duration))
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(paper.tertiary)
                .frame(width: 38, alignment: .leading)

            Button {
                playback.cyclePlaybackRate()
            } label: {
                Text(formatRate(playback.playbackRate))
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(paper.ink)
                    .padding(.horizontal, 7)
                    .frame(height: 22)
                    .background(paper.well, in: Capsule())
            }
            .buttonStyle(.plain)
            .help("切换播放倍速（1x / 1.25x / 1.5x / 2x）")

            Button(action: onRetranscribe) {
                Image(systemName: "waveform.badge.magnifyingglass")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(paper.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.tr("record.retranscribe", default: "重新转写"))
            .help(L10n.tr("record.retranscribe", default: "重新转写"))
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(paper.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(paper.engraveDark, lineWidth: 0.65)
        )
    }

    private func formatClock(_ secs: TimeInterval) -> String {
        let total = max(0, Int(secs.rounded()))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    private func formatRate(_ rate: Float) -> String {
        if rate == floor(rate) { return "\(Int(rate))x" }
        return String(format: "%.2gx", rate)
    }
}
