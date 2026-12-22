import AVFoundation
import Observation
import UIKit

/// The small taps that tell a thumb something happened.
enum Haptic {
    @MainActor static func tap() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
    @MainActor static func light() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
}

/// Records a voice note to a temporary file, and plays one back.
@Observable @MainActor
final class VoiceRecorder {
    private(set) var recording = false
    private(set) var elapsed: TimeInterval = 0
    /// How loud the voice is, 0 to 1, newest last: drawn live while recording.
    private(set) var levels: [Float] = []
    /// Every level of the whole recording, boiled down to the note's wave when it ends.
    @ObservationIgnored private var allLevels: [Float] = []
    @ObservationIgnored private var meterTimer: Timer?
    /// Set when the microphone is not allowed, so the screen can say so.
    var denied = false
    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var url: URL?
    /// True while the microphone is being asked for and set up. Letting go in that moment must cancel the start,
    /// otherwise the note records on with nothing on screen to say so.
    @ObservationIgnored private var starting = false
    @ObservationIgnored private var abortStart = false
    /// A finished recording waiting to be played back, sent or thrown away.
    private(set) var draft: PickedFile?
    private(set) var previewPlaying = false
    private(set) var previewProgress: Double = 0
    @ObservationIgnored private var preview: AVAudioPlayer?
    @ObservationIgnored private var previewTimer: Timer?
    static let longest: TimeInterval = 15 * 60

    func start() async {
        guard !recording, !starting else { return }
        starting = true
        abortStart = false
        defer { starting = false }
        guard await AVAudioApplication.requestRecordPermission() else { denied = true; return }
        guard !abortStart else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
            let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).m4a")
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 24_000,
                                           AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000]
            let made = try AVAudioRecorder(url: file, settings: settings)
            made.isMeteringEnabled = true
            guard !abortStart, made.record(forDuration: Self.longest) else {
                try? session.setActive(false, options: .notifyOthersOnDeactivation)
                return
            }
            recorder = made
            url = file
            elapsed = 0
            levels = []
            allLevels = []
            recording = true
            Haptic.tap()
            meterTimer = Timer.scheduledTimer(withTimeInterval: 0.06, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let recorder = self.recorder, recorder.isRecording else { return }
                    recorder.updateMeters()
                    // Decibels (about -50 for a quiet room, -10 for a loud voice) to a 0 to 1 height.
                    let decibels = recorder.averagePower(forChannel: 0)
                    let level = max(0, min(1, (decibels + 50) / 50))
                    self.levels.append(level)
                    self.allLevels.append(level)
                    if self.levels.count > 600 { self.levels.removeFirst(self.levels.count - 600) }
                }
            }
            timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let recorder = self.recorder else { return }
                    self.elapsed = recorder.currentTime
                    if !recorder.isRecording { self.recording = false }
                }
            }
        } catch {
            AppLog.error("voice", "Recording could not start")
        }
    }

    /// Stops and returns the note, or nil when it was too short or was cancelled.
    func finish(keep: Bool) -> PickedFile? {
        guard let recorder, let url else { abortStart = starting; return nil }
        let length = recorder.currentTime
        recorder.stop()
        timer?.invalidate()
        timer = nil
        meterTimer?.invalidate()
        meterTimer = nil
        levels = []
        let wave = Self.wave(from: allLevels)
        allLevels = []
        self.recorder = nil
        recording = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        guard keep, length >= 1 else { try? FileManager.default.removeItem(at: url); return nil }
        return PickedFile(url: url, description: AttachmentDescription(kind: .voice, contentType: "audio/mp4", fileName: nil,
                                                                       width: nil, height: nil, duration: length, preview: nil,
                                                                       waveform: wave))
    }

    /// The whole recording as 40 bars, loudest bar at full height, each value 0 to 255. Nil when nothing was measured.
    static func wave(from levels: [Float], bars: Int = 40) -> Data? {
        guard !levels.isEmpty else { return nil }
        let per = Double(levels.count) / Double(bars)
        var values: [Float] = []
        for index in 0..<bars {
            let low = min(levels.count - 1, Int(Double(index) * per))
            let high = min(levels.count, max(low + 1, Int(Double(index + 1) * per)))
            values.append(levels[low..<high].max() ?? 0)
        }
        let peak = max(values.max() ?? 0, 0.15)
        return Data(values.map { UInt8(max(0, min(255, $0 / peak * 255))) })
    }

    /// Stops and keeps the note as a draft to listen to first. False when it was too short.
    func keepAsDraft() -> Bool {
        guard let note = finish(keep: true) else { return false }
        draft = note
        previewProgress = 0
        return true
    }

    func togglePreview() {
        if previewPlaying { pausePreview(); return }
        guard let draft else { return }
        if preview == nil {
            try? AVAudioSession.sharedInstance().setCategory(.playback)
            try? AVAudioSession.sharedInstance().setActive(true)
            preview = try? AVAudioPlayer(contentsOf: draft.url)
        }
        guard let preview, preview.play() else { return }
        previewPlaying = true
        previewTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let player = self.preview else { return }
                self.previewProgress = player.duration > 0 ? player.currentTime / player.duration : 0
                if !player.isPlaying { self.previewPlaying = false; self.previewTimer?.invalidate(); self.previewTimer = nil
                    if player.currentTime == 0 || self.previewProgress >= 0.98 { self.previewProgress = 0; self.preview = nil } }
            }
        }
    }

    private func pausePreview() {
        preview?.pause()
        previewTimer?.invalidate()
        previewTimer = nil
        previewPlaying = false
    }

    private func endPreview() {
        pausePreview()
        preview?.stop()
        preview = nil
        previewProgress = 0
    }

    /// The draft is thrown away.
    func discardDraft() {
        endPreview()
        if let draft { try? FileManager.default.removeItem(at: draft.url) }
        draft = nil
    }

    /// The draft is handed over to be sent.
    func takeDraft() -> PickedFile? {
        endPreview()
        defer { draft = nil }
        return draft
    }
}

/// Sound for a video being watched. The phone's default is silenced by the ring/silent switch, so a video asks to be heard.
/// A call keeps its own audio setup and is left alone.
@MainActor
enum VideoSound {
    static func begin(inCall: Bool) {
        guard !inCall else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    /// Lets music that was playing before carry on.
    static func end(inCall: Bool) {
        guard !inCall else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// Plays one voice note at a time.
@Observable @MainActor
final class VoicePlayer: NSObject, AVAudioPlayerDelegate {
    private(set) var playingID: String?
    /// How far through the playing note, 0 to 1.
    private(set) var progress: Double = 0
    @ObservationIgnored private var progressTimer: Timer?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var file: URL?

    func toggle(id: String, open: () async throws -> URL) async {
        if playingID == id { stop(); return }
        stop()
        guard let url = try? await open(), let made = try? AVAudioPlayer(contentsOf: url) else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        try? AVAudioSession.sharedInstance().setActive(true)
        made.delegate = self
        guard made.play() else { try? FileManager.default.removeItem(at: url); return }
        player = made
        file = url
        playingID = id
        progress = 0
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let player = self.player, player.duration > 0 else { return }
                self.progress = player.currentTime / player.duration
            }
        }
    }

    func stop() {
        progressTimer?.invalidate()
        progressTimer = nil
        progress = 0
        player?.stop()
        player = nil
        if let file { try? FileManager.default.removeItem(at: file) }
        file = nil
        playingID = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.stop() }
    }
}

/// "0:07", "1:05".
func clockLabel(_ seconds: TimeInterval) -> String {
    let whole = Int(max(0, seconds).rounded())
    return "\(whole / 60):" + String(format: "%02d", whole % 60)
}
