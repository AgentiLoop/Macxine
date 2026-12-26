import Foundation
import AppKit
import Testing
import MacClassicCore
@testable import Classic

@Test func configuredRAMMappingsAndBounds() throws {
    for size in MacintoshBus.supportedRAMMegabytes {
        let count = size * 1024 * 1024
        var bus = try MacintoshBus(rom: [UInt8](repeating: 0, count: MacintoshBus.romSize), ramSize: count)
        bus.via.write(0x10, to: .ddra)
        bus.via.write(0, to: .ora)
        try bus.writeByte(0x57, at: UInt32(count - 1))
        #expect(try bus.readByte(at: UInt32(count - 1)) == 0x57)
        #expect(bus.screenBase == UInt32(count - 0x5900))
        #expect(bus.packedFramebuffer().bytes.count == 512 * 342 / 8)
    }
    for size in ClassicIIBus.supportedRAMMegabytes {
        var bus = try ClassicIIBus(rom: [UInt8](repeating: 0, count: ClassicIIBus.romSize), ramSize: size * 1024 * 1024)
        bus.overlayEnabled = false
        for address: UInt32 in stride(from: 0, to: 0xA00000, by: 0x10000) {
            try bus.writeByte(0xA5, at: address)
            _ = try bus.readByte(at: address)
        }
        #expect(bus.installedRAMSize == size * 1024 * 1024)
        #expect(bus.packedFramebuffer().bytes.count == 512 * 342 / 8)
    }
    for size in Quadra700Bus.supportedRAMMegabytes {
        let count = size * 1024 * 1024
        var bus = try Quadra700Bus(rom: [UInt8](repeating: 0, count: Quadra700Bus.romSize), ramSize: count)
        bus.mcu.write(1, to: 3)
        try bus.writeByte(0x5A, at: UInt32(count - 1))
        #expect(try bus.readByte(at: UInt32(count - 1)) == 0x5A)
        #expect(bus.installedRAMSize == count)
    }
}

@MainActor @Test func ramMenuValidatesEveryModelWithoutOpeningWindows() throws {
    _ = NSApplication.shared
    for model in MachineModel.allCases {
        let rom = URL(fileURLWithPath: "/unused-rom")
        let setup = MachineSetup(model: model, rom: rom)
        let machine = try MacintoshClassic(rom: [UInt8](repeating: 0, count: MacintoshBus.romSize))
        let display = MachineDisplay(engine: MachineEmulator(machine: machine, limit: 0, turbo: false),
                                     setup: setup, limit: 0, snapshot: nil)
        for size in [1, 2, 4, 6, 8, 10, 16, 20, 32, 36, 64, 68, 128, 256, 512, 768] {
            let entry = NSMenuItem(title: "\(size) MB", action: #selector(MachineDisplay.chooseRAM(_:)), keyEquivalent: "")
            entry.tag = size
            #expect(display.validateMenuItem(entry) == model.ramSizes.contains(size))
            #expect((entry.state == .on) == (size == setup.effectiveRAMMegabytes))
        }
    }
}

@Test func quadraROMDetectsConfiguredRAM() throws {
    guard ProcessInfo.processInfo.environment["MACXINE_CHECK_RAM"] == "1" else { return }
    let defaults = try #require(UserDefaults(suiteName: "com.agentiloop.MacClassic"))
    let path = try #require(defaults.string(forKey: "ROM.quadra700"))
    let rom = Array(try Data(contentsOf: URL(fileURLWithPath: path)))
    for megabytes in Quadra700Bus.supportedRAMMegabytes {
        let bytes = megabytes * 1024 * 1024
        var machine = try Quadra700(rom: rom, jit: true, idleSkip: true, ramSize: bytes)
        if megabytes == 512 {
            let traceDeadline = ProcessInfo.processInfo.systemUptime + 180
            var previous: UInt32 = 0
            var recent: [UInt32] = []
            for instruction in 0..<2_000_000_000 {
                let pc = machine.cpu.programCounter
                if (0x4084_A7D4..<0x4084_B078).contains(pc) {
                    print("RAM diagnostic entry previous=\(String(previous, radix: 16)) pc=\(String(pc, radix: 16)) D=\((0..<8).map { String(machine.cpu[data: $0], radix: 16) }) A=\((0..<8).map { String(machine.cpu[address: $0], radix: 16) }) recent=\(recent.map { String($0, radix: 16) })")
                    break
                }
                if instruction % 1_000_000 == 0 {
                    if ProcessInfo.processInfo.systemUptime >= traceDeadline { break }
                    print("RAM trace instructions=\(instruction) pc=\(String(pc, radix: 16))")
                }
                if recent.count == 32 { recent.removeFirst() }
                recent.append(pc)
                previous = pc
                try machine.step()
            }
        }
        let deadline = ProcessInfo.processInfo.systemUptime + max(35, Double(megabytes) / 4)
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