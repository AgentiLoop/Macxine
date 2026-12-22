import Foundation
import AVFoundation
import Testing
import MacClassicCore
@testable import Classic

private final class ChimeRecording: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    private var rate = 48000.0

    func clear() { lock.withLock { samples.removeAll(keepingCapacity: true) } }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard let data = buffer.floatChannelData else { return }
        lock.withLock {
            rate = buffer.format.sampleRate
            samples.append(contentsOf: UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength)))
        }
    }

    var longestGap: Double? {
        lock.withLock {
            guard let first = samples.firstIndex(where: { abs($0) > 0.00001 }),
                  let last = samples.lastIndex(where: { abs($0) > 0.00001 }) else { return nil }
            var longest = 0, current = 0
            for sample in samples[first...last] {
                current = abs(sample) < 0.000001 ? current + 1 : 0
                longest = max(longest, current)
            }
            return Double(longest) / rate
        }
    }
}

private func chimeTap(_ recording: ChimeRecording) -> AVAudioNodeTapBlock {
    { buffer, _ in recording.append(buffer) }
}

@MainActor @Test func actualQuadraStartupAudioDelivery() async throws {
    guard ProcessInfo.processInfo.environment["MACXINE_CHECK_STARTUP"] == "1" else { return }
    let defaults = try #require(UserDefaults(suiteName: "com.agentiloop.MacClassic"))
    let path = try #require(defaults.string(forKey: "ROM.quadra700"))
    let machine = try Quadra700(rom: Array(Data(contentsOf: URL(fileURLWithPath: path))),
        monitor: DAFB.Monitor(resolution: defaults.string(forKey: "Resolution.quadra700") ?? "640x480") ?? .hiRes640x480,
        processor: defaults.bool(forKey: "MC68060.quadra700") ? .mc68060 : .mc68040,
        jit: defaults.bool(forKey: "JIT.quadra700"), idleSkip: true)
    // No disks are attached, and do not persist the test machine's PRAM.
    let key = "PRAM.\(Quadra700.displayName)"
    let saved = UserDefaults.standard.object(forKey: key)
    let engine = MachineEmulator(machine: machine, limit: nil, turbo: false)
    let audio = ClassicAudio(sampleRate: engine.audioSampleRate, channels: 2, bufferStartup: true)
    let recording = ChimeRecording()
    audio.engine.mainMixerNode.outputVolume = 0.01
    audio.engine.mainMixerNode.installTap(onBus: 0, bufferSize: 256, format: nil, block: chimeTap(recording))
    defer {
        audio.stop()
        audio.engine.mainMixerNode.removeTap(onBus: 0)
        _ = engine.stopAndWait()
        if let saved { UserDefaults.standard.set(saved, forKey: key) }
        else { UserDefaults.standard.removeObject(forKey: key) }
    }
    try audio.start()
    engine.start()
    for boot in 0..<2 {
    if boot > 0 {
        recording.clear()
        engine.apply(.reset)
    }
    var resets = 0
    let start = ProcessInfo.processInfo.systemUptime
    var frames = 0, soundingFrames = 0
    var last = start, longest = 0.0
    while ProcessInfo.processInfo.systemUptime - start < 10 {
        let output = engine.collect()
        if output.resetAudio {
            resets += 1
            audio.guestDidReset()
        }
        let now = ProcessInfo.processInfo.systemUptime
        for chunk in output.audio {
            audio.enqueue(chunk)
            frames += chunk.count / 2
            if chunk.contains(where: { abs($0) > 0.001 }) {
                soundingFrames += chunk.count / 2
                longest = max(longest, now - last)
            }
            last = now
        }
        try await Task.sleep(nanoseconds: 8_333_333)
    }
    print("STARTUP produced=\(Double(frames)/engine.audioSampleRate)s over 10s, sounding=\(soundingFrames), max delivery gap=\(longest)s")
    #expect(soundingFrames > 0)
    let gap = try #require(recording.longestGap, "The actual ROM chime never reached playback")
    print("Actual ROM chime longest playback gap: \(gap * 1000) ms")
    #expect(gap < 0.010)
    #expect(resets > 0, "ROM RESET and the menu reset must reach the audio player")
    }
}

@MainActor @Test func startupChimePlaysContinuouslyWhenGuestIsFiveTimesSlower() async throws {
    let audio = ClassicAudio(sampleRate: 24000, channels: 2, bufferStartup: true)
    let recording = ChimeRecording()
    audio.engine.mainMixerNode.outputVolume = 0.01
    audio.engine.mainMixerNode.installTap(onBus: 0, bufferSize: 256, format: nil, block: chimeTap(recording))
    defer {
        audio.stop()
        audio.engine.mainMixerNode.removeTap(onBus: 0)
    }
    try audio.start()
    for boot in 0..<3 {
    if boot > 0 {
        // Leave old samples queued and callbacks in flight when rebooting.
        audio.enqueue([Float](repeating: 0.1, count: 24_000))
        audio.guestDidReset()
        #expect(audio.queuedBuffers == 0)
        try await Task.sleep(nanoseconds: 100_000_000)
        recording.clear()
    }
    for chunk in 0..<24 {
        let samples = (0..<400).flatMap { i -> [Float] in
            let sample = Float(0.1 * sin(Double(chunk * 400 + i) * 2 * .pi * 440 / 24000))
            return [sample, sample]
        }
        audio.enqueue(samples)
        try await Task.sleep(nanoseconds: 83_333_333)
    }
    #expect(recording.longestGap == nil, "Do not play an incomplete chime")
    for _ in 0..<6 { audio.enqueue([Float](repeating: 0, count: 800)) }
    try await Task.sleep(nanoseconds: 750_000_000)
    let gap = try #require(recording.longestGap)
    #expect(gap < 0.010)
    #expect(audio.queuedBuffers >= 0, "Stale callbacks must not decrement the new generation")
    }
}