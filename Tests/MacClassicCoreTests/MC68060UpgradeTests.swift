import AppKit
import Testing
@testable import MacClassicCore
@testable import Classic

/// The 68060 upgrade: a 50 MHz MC68060 at 1.5 times a 68040's work per clock runs 75
/// instructions to each VIA tick, 3 times the stock 25, in the same emulated time.
@Test func mc68060RunsItsInstructionsInTheStockProcessorsTime() throws {
    let processor = Quadra700.Processor.mc68060
    #expect(processor.clockHz == 50_000_000 && processor.efficiency == 1.5)
    #expect(processor.instructionsPerVIATick == 75 && !processor.overflowsTimeDBRA)
    let rom = [UInt8](repeating: 0, count: Quadra700Bus.romSize)
    var stock = try Quadra700(rom: rom)
    var fast = try Quadra700(rom: rom, processor: .mc68060)
    #expect(fast.cpu.isMC68060 && !stock.cpu.isMC68060)
    for register in [VIA6522.Register.t2cl, .t2ch] {
        stock.bus.via1.write(0xFF, to: register)
        fast.bus.via1.write(0xFF, to: register)
    }
    let units: UInt64 = 25 * 2_000
    try stock.advance(units: units)
    try fast.advance(units: units)
    #expect(fast.executedInstructions == 75 * 2_000)
    #expect(fast.elapsedUnits == units)
    #expect(fast.bus.via1 == stock.bus.via1 && fast.bus.easc == stock.bus.easc)
    // One instruction at a time and in batches agree, VIA ticks included.
    var stepped = try Quadra700(rom: rom, processor: .mc68060)
    var batched = stepped
    let instructions = 75 * 300 + 7
    for _ in 0..<instructions { try stepped.step() }
    for slice in [1, 74, 75, 76, instructions - 226] { try batched.run(instructions: slice) }
    #expect(stepped.bus.via1 == batched.bus.via1 && stepped.cpu == batched.cpu)
    #expect(stepped.executedInstructions == UInt64(instructions))
    // SCSI Manager's clock query reports the 68060's own clock.
    fast.attachHardDisk(try SCSIDisk(image: [UInt8](repeating: 0, count: 512)), id: 0)
    #expect(fast.hardDisk(id: 0)?.configuredCPUClockHz == 50_000_000)
}

/// Machine > 68060 Upgrade asks, then rebuilds the Quadra with the MC68060, taking the
/// QuadDoubler out; the Classic has no such item to choose.
@MainActor
@Test func mc68060MenuItemReplacesTheQuadDoubler() throws {
    let app = NSApplication.shared
    let previousMenu = app.mainMenu
    defer { app.mainMenu = previousMenu }
    var rom = [UInt8](repeating: 0, count: Quadra700Bus.romSize)
    rom[3] = 1
    rom[9] = 1
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("MC68060Tests-\(UUID().uuidString).rom")
    try Data(rom).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let defaults = UserDefaults.standard
    let keys = ["Machine", "ROM.quadra700", "RecentROMs", "CPUUpgrade.quadra700", "MC68060.quadra700", "JIT.quadra700",
                "PRAM.\(Quadra700.displayName)"]
    let saved = keys.map { defaults.object(forKey: $0) }
    defer { for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) } }

    var machine = try Quadra700(rom: rom)
    machine.attachHardDisk(try SCSIDisk(image: [UInt8](repeating: 0, count: 4096)), id: 0)
    var setup = MachineSetup(model: .quadra700, rom: url)
    setup.cpuUpgrade = true
    let display = MachineDisplay(engine: MachineEmulator(machine: machine, limit: 0, turbo: false), setup: setup,
                                 limit: nil, snapshot: nil)
    defer {
        _ = display.engine.stopAndWait()
        try? FileManager.default.removeItem(at: display.log.url)
    }
    var asked = [String]()
    display.runAlert = { asked.append($0.messageText); return .alertFirstButtonReturn }
    display.buildMenu()
    let item = display.mc68060Item
    #expect(item.menu?.title == "Machine" && item.target === display)
    #expect(display.validateMenuItem(item) && item.state == .off)

    display.toggle68060()
    #expect(asked == ["Fit the 68060 upgrade (50 MHz MC68060) and restart the Macintosh?"])
    #expect(display.setup.mc68060 && !display.setup.cpuUpgrade)
    #expect(display.window.title.hasPrefix("Quadra 700 + 68060 50 MHz"))
    #expect(display.validateMenuItem(item) && item.state == .on)
    #expect(defaults.bool(forKey: "MC68060.quadra700"))
    #expect(display.engine.stopAndWait())
    let fitted = try #require(display.engine.media as? Quadra700)
    #expect(fitted.processor == .mc68060 && fitted.cpu.isMC68060)
    #expect(fitted.hardDisk(id: 0) != nil)

    display.toggleCPUUpgrade()
    #expect(display.setup.cpuUpgrade && !display.setup.mc68060)
    #expect(display.engine.stopAndWait())
    #expect((display.engine.media as? Quadra700)?.processor == .quadDoubler)

    let classic = MachineDisplay(engine: MachineEmulator(machine: machine, limit: 0, turbo: false),
                                 setup: MachineSetup(model: .classic, rom: url), limit: nil, snapshot: nil)
    defer { try? FileManager.default.removeItem(at: classic.log.url) }
    #expect(!classic.validateMenuItem(classic.mc68060Item))
}

/// Opt-in: MACCLASSIC_QUADRA_ROM and MACCLASSIC_QUADRA_DISK. At 50 MHz the 68060's DBRA
/// calibration fits the ROM's 16-bit count: three times the stock 68040's, with `run` and `step`.
@Test func mc68060TimeDBRAFitsTheROMsCount() throws {
    let env = ProcessInfo.processInfo.environment
    guard let romPath = env["MACCLASSIC_QUADRA_ROM"], let diskPath = env["MACCLASSIC_QUADRA_DISK"] else { return }
    let rom = Array(try Data(contentsOf: URL(fileURLWithPath: romPath)))
    let disk = Array(try Data(contentsOf: URL(fileURLWithPath: diskPath)))
    func timeDBRA(_ processor: Quadra700.Processor, stepping: Bool, stock instructions: Int = 40_000_000) throws -> UInt16 {
        var machine = try Quadra700(rom: rom, processor: processor)
        machine.attachHardDisk(try SCSIDisk(image: disk), id: 0)
        // On the 68060 the calibration runs about 38 million stock instructions after reset.
        let instructions = Int(processor.scaled(UInt64(instructions)))
        if stepping { for _ in 0..<instructions { try machine.step() } } else { try machine.run(instructions: instructions) }
        return try machine.bus.readWord(at: 0x0D00)
    }
    let stock = try timeDBRA(.mc68040, stepping: false, stock: 400_000_000)
    #expect(stock > 19_000 && stock < 20_000)
    for stepping in [false, true] {
        let fast = try timeDBRA(.mc68060, stepping: stepping, stock: 400_000_000)
        #expect(fast > 3 * stock - 200 && fast < 3 * stock + 200 && fast != 0xFFFF, "stepping \(stepping): \(fast)")
    }
}
