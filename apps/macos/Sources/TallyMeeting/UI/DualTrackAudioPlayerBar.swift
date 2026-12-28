@preconcurrency import AVFoundation
import SwiftUI
import TallyMeetingCore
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

    private var player: AVAudioPlayer?
    private var pollTask: Task<Void, Never>?

    public static let supportedRates: [Float] = [1.0, 1.25, 1.5, 2.0]

    public init() {}

    public func load(filePath: String) {
        let trimmed = filePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, FileManager.default.fileExists(atPath: trimmed) else {
            unload()
            return
        }
        let url = URL(fileURLWithPath: trimmed)
        if loadedURL == url { return }
        unload()
        loadedURL = url
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            p.enableRate = true
            p.rate = playbackRate
            p.prepareToPlay()
            player = p
            duration = p.duration
            currentTime = 0
        } catch {
            loadedURL = nil
            return
        }

        Task { @MainActor [weak self] in
            let wf = await SessionAudioRecorder.extractDualTrackWaveform(from: url, barCount: 84)
            guard let self, self.loadedURL == url else { return }
            self.waveform = wf
            if let wf, wf.durationSeconds > 0, self.duration <= 0 {
                self.duration = wf.durationSeconds
            }
        }
    }

    public func unload() {
        pollTask?.cancel()
        pollTask = nil
        player?.stop()
        player = nil
        loadedURL = nil
        isPlaying = false
        currentTime = 0
        duration = 0
        waveform = nil
    }

    public func togglePlayPause() {
        guard let player else { return }
        if player.isPlaying {
            player.pause()
            isPlaying = false
            pollTask?.cancel()
            pollTask = nil
        } else {
            player.rate = playbackRate
            if player.currentTime >= max(0, player.duration - 0.15) {
                player.currentTime = 0
                currentTime = 0
            }
            player.play()
            isPlaying = true
            startPolling()
        }
    }

    public func seek(to seconds: TimeInterval, autoPlay: Bool = true) {
        guard let player else { return }
        let clamped = max(0, min(player.duration, seconds))
        player.currentTime = clamped
        currentTime = clamped
        if autoPlay && !player.isPlaying {
            player.rate = playbackRate
            player.play()
            isPlaying = true
            startPolling()
        }
    }

    public func cyclePlaybackRate() {
        let idx = Self.supportedRates.firstIndex(of: playbackRate) ?? 0
        let next = Self.supportedRates[(idx + 1) % Self.supportedRates.count]
        playbackRate = next
        player?.rate = next
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(90))
                guard let player = self.player else { break }
                self.currentTime = player.currentTime
                if !player.isPlaying {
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
    var onDeleteAudioOnly: () -> Void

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
            .help(playback.isPlaying ? "暂停播放" : "播放本场双轨录音")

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

            Menu {
                Button {
                    onRetranscribe()
                } label: {
                    Label("使用当前语音模型重新转写…", systemImage: "waveform.badge.magnifyingglass")
                }
                Divider()
                Button(role: .destructive) {
                    onDeleteAudioOnly()
                } label: {
                    Label("仅删除本地录音（保留转写与纪要）", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(paper.secondary)
            }
            .menuStyle(.borderlessButton)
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
