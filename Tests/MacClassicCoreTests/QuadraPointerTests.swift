import Foundation
import Testing
@testable import MacClassicCore
@testable import M68K

@Test func quadraPointerLeavesStartupMemoryAlone() throws {
    let rom = [UInt8](repeating: 0, count: Quadra700Bus.romSize)
    for processor in [Quadra700.Processor.quadDoubler, .mc68060] {
        var machine = try Quadra700(rom: rom, processor: processor)
        _ = try machine.bus.readByte(at: 0x40800000) // Release the ROM overlay.
        for address: UInt32 in [0x828, 0x82A, 0x82C, 0x82E, 0x8CE] {
            try machine.bus.writeWord(0x5555, at: address)
        }
        // Startup RAM patterns can look like a valid cursor rectangle.
        for (address, value): (UInt32, UInt16) in [(0x834, 0), (0x836, 0), (0x838, 480), (0x83A, 640)] {
            try machine.bus.writeWord(value, at: address)
        }
        let before = Array(machine.bus.ram[0x828..<0x8D0])
        machine.placePointer(h: 100, v: 200)
        machine.movePointer(dx: 20, dy: 30)
        #expect(Array(machine.bus.ram[0x828..<0x8D0]) == before)

        machine.bus.video.write(0, to: 0x103) // Enable DAFB scanout.
        try #require(machine.bus.video.displayEnabled)
        try machine.bus.writeWord(0, at: 0x838) // Cursor not initialized yet.
        let uninitialized = Array(machine.bus.ram[0x828..<0x8D0])
        machine.placePointer(h: 100, v: 200)
        #expect(Array(machine.bus.ram[0x828..<0x8D0]) == uninitialized)

        try machine.bus.writeWord(480, at: 0x838)
        machine.placePointer(h: 100, v: 200)
        #expect(try machine.bus.readWord(at: 0x82C) == 200)
        #expect(try machine.bus.readWord(at: 0x82E) == 100)
        machine.movePointer(dx: 1000, dy: 1000)
        #expect(try machine.bus.readWord(at: 0x82C) == 479)
        #expect(try machine.bus.readWord(at: 0x82E) == 639)

        try machine.reset()
        let reset = Array(machine.bus.ram[0x828..<0x8D0])
        machine.placePointer(h: 10, v: 20)
        #expect(Array(machine.bus.ram[0x828..<0x8D0]) == reset)
    }
}

/// Opt-in: MACCLASSIC_QUADRA_ROM and MACCLASSIC_QUADRA_DISK, a System 7.5 image booting to
/// the desktop. The guest's own mouse acceleration (up to four times a packet, and packets
/// close together change each other's factor) must not make the pointer go further than
/// the host's did: whatever the size of the moves, it ends where they add up to.
@Test func quadraPointerLandsWhereTheHostMovedIt() throws {
    let env = ProcessInfo.processInfo.environment
    guard let romPath = env["MACCLASSIC_QUADRA_ROM"], let diskPath = env["MACCLASSIC_QUADRA_DISK"] else { return }
    let rom = Array(try Data(contentsOf: URL(fileURLWithPath: romPath)))
    let disk = Array(try Data(contentsOf: URL(fileURLWithPath: diskPath)))
    var machine = try Quadra700(rom: rom)
    machine.attachHardDisk(try SCSIDisk(image: disk), id: 0)
    try machine.run(instructions: 1_500_000_000)
    func word(_ address: UInt32) throws -> Int { Int(Int16(bitPattern: try machine.bus.readWord(at: address))) }
    func mouse() throws -> (x: Int, y: Int) { (try word(0x832), try word(0x830)) }
    func settle() throws { try machine.run(instructions: 3_000_000) }
    func move(_ dx: Int, _ dy: Int) { machine.movePointer(dx: dx, dy: dy) }

    move(-1000, -1000); try settle()
    let top = try word(0x834), left = try word(0x836), bottom = try word(0x838), right = try word(0x83A)
    #expect(try mouse() == (left, top), "clamped to the top left of CrsrPin")

    move(100, 60); try settle()
    #expect(try mouse() == (left + 100, top + 60))
    move(300, 0); try settle()                                   // one fast flick
    #expect(try mouse() == (left + 400, top + 60))
    for _ in 0..<50 { move(0, 1) }                               // many one-pixel moves
    try settle()
    #expect(try mouse() == (left + 400, top + 110))
    for _ in 0..<40 { move(7, -2); try machine.run(instructions: 120_000) }   // moves faster than polls
    try settle()
    let (x, y) = try mouse()
    #expect(x == min(right - 1, left + 400 + 280) && y == top + 110 - 80)
    move(5000, 5000); try settle()
    #expect(try mouse() == (right - 1, bottom - 1), "clamped to the bottom right")

    // A click goes over ADB and the guest sees it where the pointer is.
    machine.bus.adb.mouse(dx: 0, dy: 0, down: true); try settle()
    #expect(try machine.bus.readByte(at: 0x172) & 0x80 == 0, "MBState: button down")
    machine.bus.adb.mouse(dx: 0, dy: 0, down: false); try settle()
    #expect(try machine.bus.readByte(at: 0x172) & 0x80 != 0, "MBState: button up")
}
