import AVFoundation
import Testing
@testable import Classic

private final class StartupRecording: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    private var rate = 48000.0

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
            for value in samples[first...last] {
                current = abs(value) < 0.000001 ? current + 1 : 0
                longest = max(longest, current)
            }
            return Double(longest) / rate
        }
    }
}

private func startupTap(_ recording: StartupRecording) -> AVAudioNodeTapBlock {
    { buffer, _ in recording.append(buffer) }
}

@MainActor @Test(arguments: [100, 400])
func startupAudioSurvivesDelayedDelivery(chunkFrames: Int) async throws {
    let audio = ClassicAudio(sampleRate: 24000)
    audio.engine.mainMixerNode.outputVolume = 0.1
    let recording = StartupRecording()
    audio.engine.mainMixerNode.installTap(onBus: 0, bufferSize: 256, format: nil,
                                         block: startupTap(recording))
    defer {
        audio.stop()
        audio.engine.mainMixerNode.removeTap(onBus: 0)
    }
    try audio.start()
    var position = 0
    func feed(_ count: Int) {
        for _ in 0..<(count * 400 / chunkFrames) {
            let samples = (0..<chunkFrames).map { i in
                Float(0.001 * sin(Double(position + i) * 2 * .pi * 440 / 24000))
            }
            position += chunkFrames
            audio.enqueue(samples)
        }
    }
    // Three frames are only 50 ms of sound. A 90 ms startup scheduling stall
    // must not turn that short prefix into a separate burst of playback.
    feed(3)
    try await Task.sleep(nanoseconds: 90_000_000)
    feed(9)
    for _ in 0..<4 {
        try await Task.sleep(nanoseconds: 100_000_000)
        feed(6)
    }
    audio.finish()
    try await Task.sleep(nanoseconds: 350_000_000)
    let gap = try #require(recording.longestGap, "No audio was rendered")
    print("Startup audio longest internal silence: \(gap * 1000) ms")
    #expect(gap < 0.010)
}