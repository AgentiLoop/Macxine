import Foundation
import Testing
@testable import MacClassicCore

/// Word and long VRAM accesses must match the same bytes written one at a time, including
/// accesses that straddle a 1 KB change-tracking block or end at the last byte of VRAM.
@Test func vramWordAndLongAccessesMatchByteAccesses() throws {
    var wide = try Quadra700Bus(rom: [UInt8](repeating: 0, count: Quadra700Bus.romSize))
    var narrow = wide
    let base = DAFB.vramBase
    let offsets: [UInt32] = [0, 2, 0x3FE, 0x3FF, 0x401, 0x7FD, UInt32(DAFB.vramSize) - 4]
    for (i, offset) in offsets.enumerated() {
        let value = UInt32(0x1234_5678) &* UInt32(i + 1)
        try wide.writeLong(value, at: base + offset)
        for byte in 0..<4 {
            try narrow.writeByte(UInt8(truncatingIfNeeded: value >> (24 - 8 * UInt32(byte))), at: base + offset + UInt32(byte))
        }
        try wide.writeWord(UInt16(truncatingIfNeeded: value >> 3), at: base + offset + 1)
        try narrow.writeByte(UInt8(truncatingIfNeeded: value >> 11), at: base + offset + 1)
        try narrow.writeByte(UInt8(truncatingIfNeeded: value >> 3), at: base + offset + 2)
    }
    #expect(wide.video.vram == narrow.video.vram)
    for offset in offsets {
        #expect(try wide.longRead(at: base + offset) == narrow.longRead(at: base + offset))
        #expect(try wide.readWord(at: base + offset + 1) == narrow.readWord(at: base + offset + 1))
    }
    // Every block touched by a wide write is marked as changed.
    for offset in offsets {
        for byte in 0..<4 {
            #expect(wide.video.blockWrites[(Int(offset) + byte) >> 10] > 0)
        }
    }
}

/// Prints the cost of guest-style long accesses to VRAM (a 640x480 millions-of-colours screen).
@Test func vramLongAccessTiming() throws {
    var bus = try Quadra700Bus(rom: [UInt8](repeating: 0, count: Quadra700Bus.romSize))
    let count = 640 * 480
    var checksum: UInt32 = 0
    let start = ProcessInfo.processInfo.systemUptime
    for round in 0..<10 {
        for i in 0..<count {
            let address = DAFB.vramBase + UInt32(i * 4)
            try bus.writeLong(UInt32(i &+ round), at: address)
            checksum &+= try bus.longRead(at: address)
        }
    }
    let elapsed = ProcessInfo.processInfo.systemUptime - start
    print("VRAM long write+read: \(elapsed / Double(10 * count) * 1e9) ns per pair, checksum \(checksum)")
}
