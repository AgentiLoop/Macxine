import AVFoundation
import MacClassicCore

@MainActor
final class ClassicAudio {
    /// Not private, so that tests can change the device it plays through.
    let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format: AVAudioFormat
    /// Optional pitch-preserving rate change, for machines whose emulated time does not
    /// keep up with (or runs ahead of) real time.
    private let stretch: AVAudioUnitTimePitch?
    private let bufferStartup: Bool
    private var queued = 0
    private var queuedFrames = 0
    private var collectingStartup: Bool
    private var startupSamples: [Float] = []
    private var startupSilentFrames = 0
    private var generation = 0
    private var connected = false
    /// Between `start` and `stop`: the engine should be running, whatever the output does.
    private var wanted = false
    private var observer: (any NSObjectProtocol)?
    /// The earliest uptime for another attempt to start an engine that would not start.
    private var nextAttempt = 0.0
    /// Receives a line for the session log when the output changes.
    var report: (String) -> Void = { _ in }

    init(sampleRate: Double = MacintoshClassic.audioSampleRate, channels: AVAudioChannelCount = 1,
         timeStretch: Bool = false, bufferStartup: Bool = false) {
        format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channels)!
        stretch = timeStretch ? AVAudioUnitTimePitch() : nil
        self.bufferStartup = bufferStartup
        collectingStartup = bufferStartup
    }

    /// Source buffers waiting for the time stretcher, or pending playback without it.
    var queuedBuffers: Int { queued }

    /// Playback speed relative to the generated audio, pitch preserved (timeStretch only).
    func setRate(_ rate: Float) { stretch?.rate = rate }

    /// The guest reset its sound hardware. Old completion callbacks and samples
    /// belong to the previous boot, even if the host audio engine kept running.
    func guestDidReset() {
        generation += 1
        player.stop()
        queued = 0
        queuedFrames = 0
        startupSamples.removeAll(keepingCapacity: true)
        startupSilentFrames = 0
        collectingStartup = bufferStartup
    }

    /// Starts playing. If this throws, `enqueue` goes on trying while there is sound.
    func start() throws {
        wanted = true
        if observer == nil {
            // The engine stops itself when the output device or its format changes
            // (headphones, a display with speakers going to sleep, another device chosen
            // in System Settings) and says so from a thread of its own.
            observer = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.outputChanged() }
            }
        }
        try run()
    }

    private func run() throws {
        if !connected {
            engine.attach(player)
            if let stretch {
                engine.attach(stretch)
                engine.connect(player, to: stretch, format: format)
                engine.connect(stretch, to: engine.mainMixerNode, format: format)
            } else {
                engine.connect(player, to: engine.mainMixerNode, format: format)
            }
            connected = true
        }
        engine.prepare()
        try engine.start()
    }

    /// Starts an engine that has stopped. What was scheduled went with the old output.
    private func restart() throws {
        generation += 1
        player.stop()
        queued = 0
        queuedFrames = 0
        // A device change must not abandon a chime still being collected.
        try run()
    }

    private func outputChanged() {
        guard wanted, !engine.isRunning else { return }
        do {
            try restart()
            report("Sound output changed; sound restarted.")
        } catch {
            nextAttempt = ProcessInfo.processInfo.systemUptime + 2
            report("Sound output changed and sound could not restart: \(error.localizedDescription)")
        }
    }

    func enqueue(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        if !engine.isRunning {
            // It never started, or stopped without the handler above having restarted it.
            let now = ProcessInfo.processInfo.systemUptime
            guard wanted, now >= nextAttempt else { return }
            nextAttempt = now + 2
            guard (try? restart()) != nil else { return }
            report("Sound restarted.")
        }
        // A slow guest can generate the boot chime far below real time. A small
        // playback prefill cannot fix that sustained deficit. Collect the first
        // sound through its trailing silence, then play it at its native rate.
        if collectingStartup {
            let audible = samples.contains { abs($0) > 0.0005 }
            guard audible || !startupSamples.isEmpty else { return }
            startupSamples.append(contentsOf: samples)
            startupSilentFrames = audible ? 0 : startupSilentFrames + samples.count / Int(format.channelCount)
            if Double(startupSilentFrames) / format.sampleRate >= 0.1 ||
                Double(startupSamples.count / Int(format.channelCount)) / format.sampleRate >= 4 {
                flushStartup()
            }
            return
        }
        // `queued` counts buffers until they have played, so at the start it also holds the
        // output device's latency. A full queue sheds silence to keep latency down, never
        // sound: dropping a chunk of the startup chime is heard as a click.
        let duration = Double(queuedFrames) / format.sampleRate
        let full = stretch == nil ? duration >= 8.0 / 60 : queued >= 32
        let overflow = stretch == nil ? duration >= 24.0 / 60 : queued >= 96
        if full && (overflow || !samples.contains { abs($0) > 0.0005 }) {
            return
        }
        let channels = Int(format.channelCount)
        let frames = samples.count / channels
        guard frames > 0 else { return }
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = buffer.frameCapacity
        for channel in 0..<channels {
            for frame in 0..<frames {
                buffer.floatChannelData![channel][frame] = samples[frame * channels + channel]
            }
        }
        queued += 1
        queuedFrames += frames
        let current = generation
        // Downstream time stretching can delay playback callbacks long after the source
        // is consumed. Count available input instead so that latency does not drop audio.
        player.scheduleBuffer(buffer, completionCallbackType: stretch == nil ? .dataPlayedBack : .dataConsumed) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.generation == current else { return }
                self.queued -= 1
                self.queuedFrames -= frames
            }
        }
        // Startup work can delay delivery beyond three guest frames. Prime by audio
        // duration, not chunk count, so small buffers do not start a choppy prefix.
        // This buffers sound only; video presentation remains immediate.
        let primed = stretch == nil ? Double(queuedFrames) / format.sampleRate >= 0.12 : queued >= 8
        if !player.isPlaying && primed { player.play() }
    }

    private func flushStartup() {
        collectingStartup = false
        let samples = startupSamples
        startupSamples.removeAll(keepingCapacity: false)
        startupSilentFrames = 0
        enqueue(samples)
        if queued > 0 && !player.isPlaying { player.play() }
    }

    func finish() {
        if collectingStartup { flushStartup() }
        if queued > 0 && !player.isPlaying { player.play() }
    }

    func stop() {
        wanted = false
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        generation += 1
        player.stop()
        engine.stop()
        queued = 0
        queuedFrames = 0
        collectingStartup = false
        startupSamples.removeAll(keepingCapacity: false)
        startupSilentFrames = 0
    }
}
