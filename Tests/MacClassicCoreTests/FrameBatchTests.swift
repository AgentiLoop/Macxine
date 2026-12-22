import Foundation
import Testing
import MacClassicCore
@testable import Classic

private final class PublicationGate: @unchecked Sendable {
    let entered = DispatchSemaphore(value: 0)
    let proceed = DispatchSemaphore(value: 0)
}

private struct PublishingMachine: EmulatedMachine {
    static let displayName = "Immediate frame test \(UUID().uuidString)"
    static let unitsPerSecond = 1000.0
    static let unitsPerFrame: UInt64 = 1
    static let unitsPerSlice: UInt64 = 1
    static let audioSampleRate = 22050.0
    static let audioChannels = 1
    let gate: PublicationGate
    var parameterRAM = [UInt8](repeating: 0, count: 256)
    var elapsedUnits: UInt64 = 0
    var executedInstructions: UInt64 { elapsedUnits }
    var programCounter: UInt32 { 0 }
    var isPoweredDown: Bool { false }
    var registerLines: [String] { [] }
    var floppyDrives = [FloppyPort]()
    var hasFloppyDrive: Bool { false }
    var cdromDrive: SCSICDROM?
    func hardDisk(id: Int) -> SCSIDisk? { nil }
    mutating func attachHardDisk(_ disk: SCSIDisk, id: Int) {}
    mutating func detachHardDisk(id: Int) -> SCSIDisk? { nil }
    mutating func reset() throws { elapsedUnits = 0 }
    mutating func advance(units: UInt64) throws {
        gate.entered.signal()
        _ = gate.proceed.wait(timeout: .now() + 5)
        elapsedUnits += units
    }
    mutating func drainAudio() -> [Float] { [] }
    func framebuffer() -> PackedFramebuffer {
        PackedFramebuffer(width: 8, height: 1, rowBytes: 1, bitsPerPixel: 1,
                          bytes: [UInt8(truncatingIfNeeded: elapsedUnits)],
                          palette: [UInt32](repeating: 0, count: 256))
    }
    mutating func key(_ code: UInt8, down: Bool) {}
    mutating func mouse(dx: Int, dy: Int, down: Bool) {}
    mutating func releaseInput() {}
    func saveScreen(to path: String) throws {}
}

@Test func framesPublishBeforeNextGuestSliceWithoutBatching() throws {
    let gate = PublicationGate()
    let engine = MachineEmulator(machine: PublishingMachine(gate: gate), limit: nil, turbo: false)
    defer {
        gate.proceed.signal()
        _ = engine.stopAndWait()
        UserDefaults.standard.removeObject(forKey: "PRAM.\(PublishingMachine.displayName)")
    }
    engine.start()
    try #require(gate.entered.wait(timeout: .now() + 5) == .success)
    var retained: PackedFramebuffer?
    for expected: UInt8 in 1...3 {
        gate.proceed.signal()
        try #require(gate.entered.wait(timeout: .now() + 5) == .success)
        // The worker is blocked in its next slice: publication must already be done,
        // without relying on host scheduling or a wall-clock latency assertion.
        let output = engine.collect()
        #expect(output.video?.bytes == [expected])
        #expect(engine.collect().video == nil)
        if retained == nil { retained = output.video }
    }
    #expect(retained?.bytes == [1])

    // With no collection between captures, only the newest frame is delivered.
    for _ in 0..<3 {
        gate.proceed.signal()
        try #require(gate.entered.wait(timeout: .now() + 5) == .success)
    }
    #expect(engine.collect().video?.bytes == [6])
}
