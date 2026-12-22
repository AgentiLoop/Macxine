import Foundation
import Testing
import MacClassicCore
@testable import Classic

@Test func quadraROMDetectsConfiguredRAM() throws {
    guard ProcessInfo.processInfo.environment["MACXINE_CHECK_RAM"] == "1" else { return }
    let defaults = try #require(UserDefaults(suiteName: "com.agentiloop.MacClassic"))
    let path = try #require(defaults.string(forKey: "ROM.quadra700"))
    let rom = Array(try Data(contentsOf: URL(fileURLWithPath: path)))
    for megabytes in Quadra700Bus.supportedRAMMegabytes {
        let bytes = megabytes * 1024 * 1024
        var machine = try Quadra700(rom: rom, jit: true, idleSkip: true, ramSize: bytes)
        let deadline = ProcessInfo.processInfo.systemUptime + 35
        var detected: UInt32 = 0
        repeat {
            try machine.run(instructions: 1_000_000)
            detected = machine.bus.ram[0x108..<0x10C].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        } while detected != UInt32(bytes) && ProcessInfo.processInfo.systemUptime < deadline
        print("Quadra RAM requested=\(megabytes) MB MemTop=\(detected) PC=\(String(machine.cpu.programCounter, radix: 16))")
        #expect(detected == UInt32(bytes))
    }
}