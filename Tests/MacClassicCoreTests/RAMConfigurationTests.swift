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
            detected = 0
            for offset: UInt32 in 0x108..<0x10C { detected = (detected << 8) | UInt32(try machine.bus.readByte(at: offset)) }
        } while detected != UInt32(bytes) && ProcessInfo.processInfo.systemUptime < deadline
        print("Quadra RAM requested=\(megabytes) MB MemTop=\(detected) PC=\(String(machine.cpu.programCounter, radix: 16))")
        #expect(detected == UInt32(bytes))
    }
}

@Test func compactROMsDetectConfiguredRAM() throws {
    guard ProcessInfo.processInfo.environment["MACXINE_CHECK_RAM"] == "1" else { return }
    let defaults = try #require(UserDefaults(suiteName: "com.agentiloop.MacClassic"))
    for megabytes in MacintoshBus.supportedRAMMegabytes {
        let path = defaults.string(forKey: "ROM.classic") ?? "ROM/1990-10 - A49F9914 - Mac Classic.rom"
        var machine = try MacintoshClassic(rom: Array(Data(contentsOf: URL(fileURLWithPath: path))),
                                           ramSize: megabytes * 1024 * 1024)
        let deadline = ProcessInfo.processInfo.systemUptime + 35
        var detected: UInt32 = 0
        repeat {
            for _ in 0..<100_000 { try machine.step() }
            detected = 0
            for offset: UInt32 in 0x108..<0x10C { detected = (detected << 8) | UInt32(try machine.bus.readByte(at: offset)) }
        } while detected != UInt32(megabytes * 1024 * 1024) && ProcessInfo.processInfo.systemUptime < deadline
        print("Classic RAM requested=\(megabytes) MB MemTop=\(detected)")
        #expect(detected == UInt32(megabytes * 1024 * 1024))
    }
    for megabytes in ClassicIIBus.supportedRAMMegabytes {
        let path = defaults.string(forKey: "ROM.classic2") ?? "ROM/1991-10 - 3193670E - Classic II.ROM"
        var machine = try MacintoshClassicII(rom: Array(Data(contentsOf: URL(fileURLWithPath: path))),
                                             ramSize: megabytes * 1024 * 1024)
        let deadline = ProcessInfo.processInfo.systemUptime + 35
        var detected: UInt32 = 0
        repeat {
            for _ in 0..<100_000 { try machine.step() }
            detected = 0
            for offset: UInt32 in 0x108..<0x10C { detected = (detected << 8) | UInt32(try machine.bus.readByte(at: offset)) }
        } while detected != UInt32(megabytes * 1024 * 1024) && ProcessInfo.processInfo.systemUptime < deadline
        print("Classic II RAM requested=\(megabytes) MB MemTop=\(detected)")
        #expect(detected == UInt32(megabytes * 1024 * 1024))
    }
}