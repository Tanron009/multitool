import AVFoundation
import Combine
import SwiftUI
import UIKit

// The player screen. NativeEngine.swift plays the video; everything you see and touch here is our own SwiftUI.

enum OrientationLock {
    case auto, landscapeRight, landscapeLeft
}

@MainActor
final class PlayerModel: ObservableObject {
    let engine = NativeEngine()
    let episodes: [Episode]
    @Published var index: Int
    @Published var orientation: OrientationLock = .auto

    private var forward: AnyCancellable?

    init(episodes: [Episode], startIndex: Int) {
        self.episodes = episodes
        self.index = min(max(startIndex, 0), max(episodes.count - 1, 0))
        // Re-draw the screen whenever the engine's time or state changes.
        forward = engine.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    var episode: Episode { episodes[index] }
    var hasNext: Bool { index + 1 < episodes.count }
    var folderName: String { videoFolderURL(forRelativePath: episode.relativePath)?.lastPathComponent ?? "" }

    var remaining: Double { max(0, engine.duration - engine.seconds) }
    /// The "Next episode" button shows during the last 25 seconds (not for very short clips).
    static let nextWindow: Double = 25
    var showsNextButton: Bool { hasNext && engine.duration > 60 && remaining <= Self.nextWindow && engine.seconds > engine.duration * 0.5 && !engine.ended }
    var nextProgress: Double { min(1, max(0, 1 - remaining / Self.nextWindow)) }

    func startCurrent() {
        let resume = WatchStore.shared.resumeSeconds(for: episode)
        engine.load(episode.url, subtitles: VideoFS.sidecarSubtitles(for: episode.url), startAt: resume)
    }

    func saveProgress(finished: Bool = false) {
        guard engine.duration > 0 else { return }
        WatchStore.shared.record(episode, seconds: engine.seconds, duration: engine.duration, finished: finished)
    }

    func goToNext() {
        guard hasNext else { return }
        saveProgress(finished: engine.duration > 0 && remaining < 60)
        index += 1
        startCurrent()
    }

    func cycleOrientation() {
        switch orientation {
        case .auto:
            orientation = .landscapeRight
            OrientationManager.set(.landscapeRight, rotateTo: .landscapeRight)
        case .landscapeRight:
            orientation = .landscapeLeft
            OrientationManager.set(.landscapeLeft, rotateTo: .landscapeLeft)
        case .landscapeLeft:
            orientation = .auto
            OrientationManager.set(.allButUpsideDown)
        }
    }
}

private enum PanelTab: String, CaseIterable, Identifiable {
    case subtitles = "Subtitles", audio = "Audio", delay = "Delay", style = "Style"
    var id: String { rawValue }
}

struct VideoPlayerScreen: View {
    @StateObject private var model: PlayerModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var controlsVisible = true
    @State private var panel: PanelTab?
    @State private var scrubbing = false
    @State private var scrubValue: Double = 0
    @State private var hideTask: Task<Void, Never>?
    @State private var showImporter = false
    @State private var flash: (id: Int, forward: Bool)?

    private let saveTicker = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    init(episodes: [Episode], startIndex: Int) {
        _model = StateObject(wrappedValue: PlayerModel(episodes: episodes, startIndex: startIndex))
    }

    private var engine: NativeEngine { model.engine }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()
                NativeVideoView(engine: engine).ignoresSafeArea()

                gestureLayer
                seekFlashView
                subtitleOverlay(geo)

                if engine.isBuffering && !engine.failed {
                    PSpinner().allowsHitTesting(false)
                }
                if engine.failed { failedView }

                if controlsVisible || panel != nil || !engine.isPlaying && !engine.isBuffering {
                    controls(geo)
                        .transition(.opacity)
                }

                nextButton(geo)

                if panel != nil { panelView(geo) }
            }
            .animation(.easeInOut(duration: 0.22), value: controlsVisible)
            .animation(.spring(response: 0.4, dampingFraction: 0.85), value: panel)
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onAppear(perform: setUp)
        .onDisappear(perform: tearDown)
        .onReceive(saveTicker) { _ in if engine.isPlaying { model.saveProgress() } }
        .onChange(of: scenePhase) { phase in
            if phase != .active { engine.pause(); model.saveProgress() }
        }
        .onChange(of: engine.ended) { ended in
            guard ended else { return }
            model.saveProgress(finished: true)
            if model.hasNext { model.goToNext() } else { controlsVisible = true }
        }
        .onChange(of: engine.isPlaying) { _ in scheduleHide() }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.item]) { result in
            if case .success(let url) = result { addSubtitle(from: url) }
        }
    }

    // MARK: Lifecycle

    private func setUp() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        UIApplication.shared.isIdleTimerDisabled = true
        OrientationManager.set(.allButUpsideDown)
        model.startCurrent()
        scheduleHide()
    }

    private func tearDown() {
        model.saveProgress()
        engine.stop()
        UIApplication.shared.isIdleTimerDisabled = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        OrientationManager.set(.portrait, rotateTo: .portrait)
    }

    private func scheduleHide() {
        hideTask?.cancel()
        guard engine.isPlaying else { return }
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 3_800_000_000)
            if !Task.isCancelled && panel == nil && !scrubbing { controlsVisible = false }
        }
    }

    private func showControls() {
        controlsVisible = true
        scheduleHide()
    }

    // MARK: Touch

    private var gestureLayer: some View {
        HStack(spacing: 0) {
            Color.clear.contentShape(Rectangle())
                .onTapGesture(count: 2) { doubleTap(forward: false) }
                .onTapGesture { tapVideo() }
            Color.clear.contentShape(Rectangle())
                .onTapGesture(count: 2) { doubleTap(forward: true) }
                .onTapGesture { tapVideo() }
        }
        .ignoresSafeArea()
    }

    private func tapVideo() {
        if panel != nil { panel = nil; return }
        if controlsVisible { controlsVisible = false } else { showControls() }
    }

    private func doubleTap(forward: Bool) {
        Haptics.light()
        engine.skip(by: forward ? 10 : -10)
        let id = Int(Date().timeIntervalSince1970 * 1000)
        flash = (id, forward)
        Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            if flash?.id == id { flash = nil }
        }
    }

    private var seekFlashView: some View {
        HStack {
            if let flash {
                if flash.forward { Spacer() }
                HStack(spacing: 8) {
                    PIcon(kind: flash.forward ? .skipForward : .skipBack, size: 24)
                    Text("10 s").font(.system(size: 17, weight: .semibold))
                }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .background(.black.opacity(0.45), in: Capsule())
                    .padding(.horizontal, 60)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                if !flash.forward { Spacer() }
            }
        }
        .animation(.easeOut(duration: 0.18), value: flash?.id)
        .allowsHitTesting(false)
    }

    private var failedView: some View {
        VStack(spacing: 10) {
            PIcon(kind: .warning, size: 38, color: Color(hex: 0xF5C542))
            Text("This file can't be played").font(.headline).foregroundStyle(.white)
            Text(engine.failureText.isEmpty ? "It may be damaged or still copying." : engine.failureText)
                .font(.subheadline).foregroundStyle(.white.opacity(0.75)).multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: 420)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    // MARK: Subtitles on screen (drawn by us)

    private func subtitleOverlay(_ geo: GeometryProxy) -> some View {
        let base = max(15, min(geo.size.width, geo.size.height) * 0.052)
        let size = base * engine.style.sizePercent / 100
        return VStack {
            Spacer()
            if !engine.subtitleText.isEmpty {
                Text(engine.subtitleText)
                    .font(.system(size: size, weight: engine.style.bold ? .bold : .semibold))
                    .foregroundStyle(Color(hex: UInt32(engine.style.colorHex)))
                    .multilineTextAlignment(.center)
                    .shadow(color: .black, radius: 1.5)
                    .shadow(color: .black, radius: 1.5)
                    .shadow(color: .black.opacity(0.8), radius: 4)
                    .padding(.horizontal, 40)
                    .padding(.bottom, controlsVisible || panel != nil ? 110 : 26)
            }
        }
        .animation(.easeOut(duration: 0.2), value: controlsVisible)
        .allowsHitTesting(false)
    }

    // MARK: Controls

    private func controls(_ geo: GeometryProxy) -> some View {
        ZStack {
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0.75), .clear], startPoint: .top, endPoint: .bottom).frame(height: 130)
                Spacer()
                LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom).frame(height: 190)
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)

            VStack(spacing: 0) {
                topBar
                if !engine.notice.isEmpty {
                    Text(engine.notice)
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.black.opacity(0.55), in: Capsule())
                        .padding(.top, 10)
                }
                Spacer()
                bottomBar
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 10)

            centerButtons
        }
        .opacity(controlsVisible || panel != nil || !engine.isPlaying ? 1 : 0)
    }

    private var topBar: some View {
        HStack(spacing: 14) {
            roundButton(.back) { dismiss() }
            VStack(alignment: .leading, spacing: 2) {
                Text(model.episode.title).font(.system(size: 17, weight: .semibold)).lineLimit(1)
                if !model.folderName.isEmpty {
                    Text(model.folderName).font(.system(size: 13)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
            }
            .foregroundStyle(.white)
            Spacer()
            roundButton(.rotate, highlighted: model.orientation != .auto) {
                Haptics.light()
                model.cycleOrientation()
                showControls()
            }
            roundButton(.captions, highlighted: panel != nil) {
                panel = panel == nil ? .subtitles : nil
                showControls()
            }
        }
    }

    private var centerButtons: some View {
        HStack(spacing: 54) {
            Button { engine.skip(by: -10); showControls() } label: { PIcon(kind: .skipBack, size: 44).frame(width: 60, height: 60) }
                .buttonStyle(PlainPress())
            Button { engine.togglePlay(); showControls() } label: {
                PIcon(kind: engine.ended ? .replay : engine.isPlaying ? .pause : .play, size: 52).frame(width: 78, height: 78)
            }
            .buttonStyle(PlainPress())
            Button { engine.skip(by: 10); showControls() } label: { PIcon(kind: .skipForward, size: 44).frame(width: 60, height: 60) }
                .buttonStyle(PlainPress())
        }
        .foregroundStyle(.white)
        .opacity(engine.isBuffering ? 0 : 1)
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Text(timeText(scrubbing ? scrubValue : engine.seconds)).monospacedDigit()
                PSlider(
                    value: Binding(get: { scrubbing ? scrubValue : engine.seconds }, set: { scrubValue = $0 }),
                    range: 0...max(engine.duration, 1),
                    tint: VTheme.accent,
                    onEditing: { editing in
                        if editing { scrubValue = engine.seconds; hideTask?.cancel() }
                        scrubbing = editing
                        if !editing { engine.seek(toSeconds: scrubValue); scheduleHide() }
                    }
                )
                Text("-" + timeText(max(0, engine.duration - (scrubbing ? scrubValue : engine.seconds)))).monospacedDigit()
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white.opacity(0.9))

            HStack(spacing: 14) {
                PIcon(kind: .volume(volumeLevel), size: 24).frame(width: 26)
                PSlider(value: Binding(get: { engine.volume }, set: { engine.setVolume($0) }), range: 0...100, tint: .white)
                    .frame(maxWidth: 170)
                Text("\(Int(engine.volume))%").font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(.white.opacity(0.7)).frame(width: 40, alignment: .leading)
                Spacer()
                // Tap to step through the speeds.
                Button {
                    Haptics.light()
                    let speeds: [Double] = [1, 1.25, 1.5, 2, 0.5, 0.75]
                    let at = speeds.firstIndex(of: engine.rate) ?? -1
                    engine.setRate(speeds[(at + 1) % speeds.count])
                    showControls()
                } label: {
                    Text(rateText(engine.rate)).font(.system(size: 14, weight: .semibold)).padding(.horizontal, 14).padding(.vertical, 8)
                        .background(Color.white.opacity(0.16), in: Capsule())
                }
                .buttonStyle(PlainPress())
                .foregroundStyle(.white)
                if model.hasNext {
                    roundButton(.next, size: 38) { model.goToNext(); showControls() }
                }
            }
        }
    }

    private var volumeLevel: Int {
        engine.volume <= 0 ? 0 : engine.volume < 34 ? 1 : engine.volume < 67 ? 2 : 3
    }

    private func roundButton(_ kind: PIcon.Kind, size: CGFloat = 42, highlighted: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            PIcon(kind: kind, size: size * 0.52, color: highlighted ? .black : .white)
                .frame(width: size, height: size)
                .background(highlighted ? Color.white : Color.white.opacity(0.16), in: Circle())
        }
        .buttonStyle(PlainPress())
    }

    private func rateText(_ value: Double) -> String {
        value == value.rounded() ? "\(Int(value))×" : String(format: "%g×", value)
    }

    private func timeText(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    // MARK: Next episode

    private func nextButton(_ geo: GeometryProxy) -> some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                if model.showsNextButton {
                    Button {
                        Haptics.light()
                        model.goToNext()
                    } label: {
                        NextEpisodeLabel(progress: model.nextProgress)
                    }
                    .buttonStyle(PlainPress())
                    .transition(.asymmetric(
                        insertion: .move(edge: .trailing).combined(with: .opacity).combined(with: .scale(scale: 0.88, anchor: .bottomTrailing)),
                        removal: .opacity.combined(with: .scale(scale: 0.95))))
                }
            }
            .padding(.trailing, 26)
            .padding(.bottom, controlsVisible || panel != nil ? 150 : 30)
        }
        .animation(.spring(response: 0.55, dampingFraction: 0.78), value: model.showsNextButton)
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: controlsVisible)
    }

    // MARK: Subtitles, audio, delay, style panel

    @State private var tab: PanelTab = .subtitles

    private func panelView(_ geo: GeometryProxy) -> some View {
        let landscape = geo.size.width > geo.size.height
        return VStack(spacing: 14) {
            HStack(spacing: 4) {
                ForEach(PanelTab.allCases) { item in
                    Button { tab = item } label: {
                        Text(item.rawValue)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(tab == item ? Color.black : Color.white.opacity(0.75))
                            .frame(maxWidth: .infinity).padding(.vertical, 9)
                            .background(tab == item ? Color.white : Color.clear, in: Capsule())
                    }
                    .buttonStyle(PlainPress())
                }
            }
            .padding(4)
            .background(Color.white.opacity(0.1), in: Capsule())

            ScrollView {
                Group {
                    switch tab {
                    case .subtitles: subtitlesTab
                    case .audio: audioTab
                    case .delay: delayTab
                    case .style: styleTab
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
        }
        .padding(18)
        .frame(width: landscape ? min(400, geo.size.width * 0.5) : nil)
        .frame(maxHeight: landscape ? geo.size.height * 0.86 : geo.size.height * 0.62)
        .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Color(red: 0.07, green: 0.07, blue: 0.08).opacity(0.96)))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(Color.white.opacity(0.08)))
        .padding(landscape ? 18 : 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: landscape ? .trailing : .bottom)
        .transition(.move(edge: landscape ? .trailing : .bottom).combined(with: .opacity))
        .onAppear { hideTask?.cancel() }
    }

    private func trackRow(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).font(.system(size: 16, weight: selected ? .semibold : .regular)).foregroundStyle(.white).multilineTextAlignment(.leading)
                Spacer()
                if selected { PIcon(kind: .check, size: 18, color: VTheme.accent) }
            }
            .padding(.vertical, 12).padding(.horizontal, 14)
            .background(selected ? Color.white.opacity(0.12) : Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(PlainPress())
    }

    private var subtitlesTab: some View {
        VStack(spacing: 8) {
            trackRow("Off", selected: engine.selectedSubtitle == -1) { engine.selectSubtitle(-1) }
            ForEach(engine.subtitleTracks.filter { $0.id != -1 }) { track in
                trackRow(track.name, selected: engine.selectedSubtitle == track.id) { engine.selectSubtitle(track.id) }
            }
            if engine.subtitleTracks.filter({ $0.id != -1 }).isEmpty {
                Text("No subtitles in this video. You can add a subtitle file below.")
                    .font(.footnote).foregroundStyle(.white.opacity(0.6)).padding(.vertical, 4)
            }
            Button { showImporter = true } label: {
                HStack(spacing: 8) {
                    PIcon(kind: .plus, size: 18)
                    Text("Add subtitle file").font(.system(size: 16, weight: .semibold))
                }
                    .frame(maxWidth: .infinity).padding(.vertical, 13)
                    .background(VTheme.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(.white)
            }
            .buttonStyle(PlainPress())
            .padding(.top, 4)
        }
    }

    private var audioTab: some View {
        VStack(spacing: 8) {
            let tracks = engine.audioTracks.filter { $0.id != -1 }
            if tracks.isEmpty {
                Text("No other audio tracks.").font(.footnote).foregroundStyle(.white.opacity(0.6))
            }
            ForEach(tracks) { track in
                trackRow(track.name, selected: engine.selectedAudio == track.id) { engine.selectAudio(track.id) }
            }
        }
    }

    /// Same idea as the picture you sent: a slider, with "Heard audio" and "Saw caption" buttons either side of the number.
    private var delayTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Subtitle delay").font(.system(size: 22, weight: .semibold)).foregroundStyle(.white)
            PSlider(value: Binding(get: { engine.subtitleDelay }, set: { engine.setSubtitleDelay($0) }), range: -10...10, step: 0.1, tint: Color(hex: 0x6AA84F))
            HStack(spacing: 10) {
                delayTile(title: "Heard audio", symbol: .chevronLeft) { engine.setSubtitleDelay(engine.subtitleDelay - 0.1) }
                Button { engine.setSubtitleDelay(0) } label: {
                    HStack(alignment: .lastTextBaseline, spacing: 6) {
                        Text(delayText).font(.system(size: 24, weight: .semibold)).monospacedDigit()
                        Text("s").font(.system(size: 16)).foregroundStyle(.white.opacity(0.55))
                    }
                    .frame(maxWidth: .infinity, minHeight: 74)
                    .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(PlainPress()).foregroundStyle(.white)
                delayTile(title: "Saw caption", symbol: .chevronRight) { engine.setSubtitleDelay(engine.subtitleDelay + 0.1) }
            }
            Text("Tap \"Heard audio\" if you heard the line before its caption showed up. Tap \"Saw caption\" if the caption came first. Tap the number to reset.")
                .font(.footnote).foregroundStyle(.white.opacity(0.55))
        }
    }

    private var delayText: String {
        let value = engine.subtitleDelay
        if abs(value) < 0.05 { return "0" }
        return String(format: "%+.1f", value)
    }

    private func delayTile(title: String, symbol: PIcon.Kind, action: @escaping () -> Void) -> some View {
        Button { Haptics.light(); action() } label: {
            VStack(spacing: 8) {
                PIcon(kind: symbol, size: 18)
                Text(title).font(.system(size: 15, weight: .medium))
            }
            .frame(maxWidth: .infinity, minHeight: 74)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(PlainPress()).foregroundStyle(.white)
    }

    private var styleTab: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Size").font(.system(size: 16, weight: .semibold))
                    Spacer()
                    Text("\(Int(engine.style.sizePercent))%").foregroundStyle(.white.opacity(0.6)).monospacedDigit()
                }
                PSlider(value: Binding(get: { engine.style.sizePercent }, set: { engine.style.sizePercent = ($0 / 5).rounded() * 5 }), range: 50...220, tint: VTheme.accent)
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("Color").font(.system(size: 16, weight: .semibold))
                HStack(spacing: 14) {
                    ForEach(SubtitleStyle.colors, id: \.hex) { option in
                        Button { engine.style.colorHex = option.hex } label: {
                            Circle().fill(Color(hex: UInt32(option.hex))).frame(width: 36, height: 36)
                                .overlay(Circle().stroke(.white, lineWidth: engine.style.colorHex == option.hex ? 3 : 0).padding(-4))
                        }
                        .buttonStyle(PlainPress())
                        .accessibilityLabel(option.name)
                    }
                }
            }
            HStack {
                Text("Bold").font(.system(size: 16, weight: .semibold))
                Spacer()
                PSwitch(isOn: Binding(get: { engine.style.bold }, set: { engine.style.bold = $0 }), tint: VTheme.accent)
            }
            Button { engine.style = SubtitleStyle() } label: { Text("Reset to default") }
                .buttonStyle(PlainPress())
                .font(.system(size: 15, weight: .medium)).foregroundStyle(.white.opacity(0.7))
        }
        .foregroundStyle(.white)
    }

    /// Copies a picked subtitle file next to the episode (so it loads by itself next time) and switches to it.
    private func addSubtitle(from picked: URL) {
        let scoped = picked.startAccessingSecurityScopedResource()
        defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        let episodeURL = model.episode.url
        let base = episodeURL.deletingPathExtension().lastPathComponent
        let name = picked.deletingPathExtension().lastPathComponent
        let ext = picked.pathExtension
        var target = episodeURL.deletingLastPathComponent().appendingPathComponent("\(base).\(name).\(ext)")
        try? fm.removeItem(at: target)
        if (try? fm.copyItem(at: picked, to: target)) == nil {
            target = fm.temporaryDirectory.appendingPathComponent(picked.lastPathComponent)
            try? fm.removeItem(at: target)
            try? fm.copyItem(at: picked, to: target)
        }
        engine.addSubtitleFile(target, select: true)
    }
}

/// The white "Next episode" pill. A darker fill sweeps across it as the episode runs out.
private struct NextEpisodeLabel: View {
    let progress: Double

    var body: some View {
        HStack(spacing: 10) {
            Text("Next episode").font(.system(size: 16, weight: .semibold))
            PIcon(kind: .next, size: 18, color: .black)
        }
        .foregroundStyle(.black)
        .padding(.horizontal, 22).padding(.vertical, 14)
        .background(
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Color.white
                    Rectangle().fill(Color.black.opacity(0.16)).frame(width: geo.size.width * progress)
                }
            }
        )
        .clipShape(Capsule())
        .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
    }
}
