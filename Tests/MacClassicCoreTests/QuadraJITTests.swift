import Foundation
import Testing
@testable import MacClassicCore
@testable import M68K

/// Opt-in: MACCLASSIC_QUADRA_ROM and MACCLASSIC_QUADRA_DISK. Boots the Quadra for the same
/// number of instructions with the interpreter and with compiled blocks, through `run`, and
/// requires the same registers, PC, SR and screen, and that blocks did run.
@Test func quadraJITMatchesInterpreter() throws {
    let env = ProcessInfo.processInfo.environment
    guard let romPath = env["MACCLASSIC_QUADRA_ROM"], let diskPath = env["MACCLASSIC_QUADRA_DISK"] else { return }
    let rom = Array(try Data(contentsOf: URL(fileURLWithPath: romPath)))
    let disk = Array(try Data(contentsOf: URL(fileURLWithPath: diskPath)))
    func boot(jit: Bool) throws -> Quadra700 {
        var machine = try Quadra700(rom: rom, jit: jit)
        machine.attachHardDisk(try SCSIDisk(image: disk), id: 0)
        try machine.run(instructions: 150_000_000)
        return machine
    }
    let plain = try boot(jit: false)
    let compiled = try boot(jit: true)
    let statistics = try #require(compiled.jitStatistics)
    #expect(statistics.runs > 0 && statistics.instructions > 0, "\(statistics)")
    #expect(plain.cpu.programCounter == compiled.cpu.programCounter)
    #expect(plain.cpu.statusRegister == compiled.cpu.statusRegister)
    for index in 0..<8 {
        #expect(plain.cpu[data: index] == compiled.cpu[data: index])
        #expect(plain.cpu[address: index] == compiled.cpu[address: index])
    }
    #expect(plain.bus.video.frame().pixels == compiled.bus.video.frame().pixels)
    print("JIT statistics: \(statistics)")
}
