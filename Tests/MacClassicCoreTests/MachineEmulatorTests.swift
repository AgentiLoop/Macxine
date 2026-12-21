import Foundation
import Testing
import MacClassicCore
@testable import Classic

private final class FinalFrameGate: @unchecked Sendable {
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
}

private struct FinalizingMachine: EmulatedMachine {
    static let displayName = "Worker finalization test \(UUID().uuidString)"
    static let unitsPerSecond = 1000.0
    static let unitsPerFrame: UInt64 = 100
    static let unitsPerSlice: UInt64 = 1
    static let audioSampleRate = 22050.0
    static let audioChannels = 1
    let gate: FinalFrameGate
    var parameterRAM = [UInt8](repeating: 0x5A, count: 256)
    var elapsedUnits: UInt64 = 0
    var executedInstructions: UInt64 = 0
    var programCounter: UInt32 = 0x1234
    var isPoweredDown: Bool { false }
    var registerLines: [String] { [] }
    var floppyDrives = [FloppyPort]()
    var hasFloppyDrive: Bool { false }
    var cdromDrive: SCSICDROM?
    func hardDisk(id: Int) -> SCSIDisk? { nil }
    mutating func attachHardDisk(_ disk: SCSIDisk, id: Int) {}
    mutating func detachHardDisk(id: Int) -> SCSIDisk? { nil }
    mutating func reset() throws {
        programCounter = 0x5678
        parameterRAM[0] = 0xC3
    }
    mutating func advance(units: UInt64) throws {
        elapsedUnits += units
        executedInstructions += units
    }
    mutating func drainAudio() -> [Float] { [] }
    func framebuffer() -> PackedFramebuffer {
        gate.entered.signal()
        _ = gate.release.wait(timeout: .now() + 10)
        return PackedFramebuffer(width: 8, height: 1, rowBytes: 1, bitsPerPixel: 1,
                                 bytes: [parameterRAM[0]], palette: [UInt32](repeating: 0, count: 256))
    }
    mutating func key(_ code: UInt8, down: Bool) {}
    mutating func mouse(dx: Int, dy: Int, down: Bool) {}
    mutating func releaseInput() {}
    func saveScreen(to path: String) throws {}
}

@Test func workerRemainsActiveUntilFinalStateIsPublished() throws {
    let gate = FinalFrameGate()
    let pramKey = "PRAM.\(FinalizingMachine.displayName)"
    let engine = MachineEmulator(machine: FinalizingMachine(gate: gate), limit: 0, turbo: true)
    defer {
        gate.release.signal()
        gate.release.signal()
        _ = engine.stopAndWait()
        UserDefaults.standard.removeObject(forKey: pramKey)
    }
    engine.start()
    try #require(gate.entered.wait(timeout: .now() + 5) == .success)
    // Final scanout is still reading machine state. It must not be exposed as idle
    // to callers that apply media commands directly when isActive becomes false.
    #expect(engine.isActive)
    #expect(engine.collect().reason == nil)
    // This arrives after the first final queue drain. It must neither mutate
    // the machine concurrently nor remain stranded in the stopped input queue.
    engine.apply(.reset)
    gate.release.signal()
    try #require(gate.entered.wait(timeout: .now() + 5) == .success)
    #expect(engine.isActive)
    gate.release.signal()
    try #require(engine.stopAndWait())
    #expect(!engine.isActive)
    let output = engine.collect()
    #expect(output.reason == "instruction limit reached")
    #expect(output.pc == 0x5678)
    #expect(output.video?.bytes == [0xC3])
    var expectedPRAM = Data(repeating: 0x5A, count: 256)
    expectedPRAM[0] = 0xC3
    #expect(UserDefaults.standard.data(forKey: pramKey) == expectedPRAM)
}

private struct ClickTimingMachine: EmulatedMachine {
    static let displayName = "Turbo click timing test \(UUID().uuidString)"
    static let unitsPerSecond = 1000.0
    static let unitsPerFrame: UInt64 = 100
    static let unitsPerSlice: UInt64 = 1
    static let audioSampleRate = 22050.0
    static let audioChannels = 1
    let clicked: DispatchSemaphore
    var clicks: [UInt64] = []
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
    mutating func advance(units: UInt64) throws { elapsedUnits += units }
    mutating func drainAudio() -> [Float] { [] }
    func framebuffer() -> PackedFramebuffer {
        PackedFramebuffer(width: 8, height: 1, rowBytes: 1, bitsPerPixel: 1,
                          bytes: [0], palette: [UInt32](repeating: 0, count: 256))
    }
    mutating func key(_ code: UInt8, down: Bool) {}
    mutating func mouse(dx: Int, dy: Int, down: Bool) {
        if down {
            clicks.append(elapsedUnits)
            clicked.signal()
        }
    }
    mutating func point(x: Int, y: Int, down: Bool) { mouse(dx: 0, dy: 0, down: down) }
    mutating func releaseInput() {}
    func saveScreen(to path: String) throws {}
}

@Test(arguments: [false, true], [false, true])
func doubleClickIntervalStaysAtHostSpeed(turbo: Bool, absolute: Bool) throws {
    let clicked = DispatchSemaphore(value: 0)
    let engine = MachineEmulator(machine: ClickTimingMachine(clicked: clicked), limit: nil, turbo: turbo)
    defer {
        _ = engine.stopAndWait()
        UserDefaults.standard.removeObject(forKey: "PRAM.\(ClickTimingMachine.displayName)")
    }
    func click(_ down: Bool) {
        engine.send(absolute ? .point(100, 100, down) : .mouse(0, 0, down))
    }
    engine.start()
    click(true)
    try #require(clicked.wait(timeout: .now() + 5) == .success)
    click(false)
    Thread.sleep(forTimeInterval: 0.12)
    click(true)
    try #require(clicked.wait(timeout: .now() + 5) == .success)
    click(false)
    try #require(engine.stopAndWait())
    try #require(engine.machine.clicks.count == 2)
    let interval = engine.machine.clicks[1] - engine.machine.clicks[0]
    #expect(interval >= 60)
    #expect(interval <= 200)
    #expect(engine.isTurbo == turbo)
}

@Test func turboResumesAfterMouseInteraction() throws {
    let clicked = DispatchSemaphore(value: 0)
    let engine = MachineEmulator(machine: ClickTimingMachine(clicked: clicked), limit: nil, turbo: true)
    defer {
        _ = engine.stopAndWait()
        UserDefaults.standard.removeObject(forKey: "PRAM.\(ClickTimingMachine.displayName)")
    }
    engine.send(.mouse(0, 0, true))
    engine.start()
    try #require(clicked.wait(timeout: .now() + 5) == .success)
    // Holding longer than the grace period must still keep the guest paced.
    Thread.sleep(forTimeInterval: 1.15)
    let held = engine.collect().instructions
    #expect(held >= 900 && held <= 1400)
    engine.send(.release)
    Thread.sleep(forTimeInterval: 1.15)
    let resumed = engine.collect().instructions
    #expect(resumed > held + 10_000)
    #expect(engine.isTurbo)
    try #require(engine.stopAndWait())
}
