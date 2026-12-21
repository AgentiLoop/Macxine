import AppKit
import Testing
@testable import MacClassicCore
@testable import Classic

/// Opt-in, hidden-window acceptance; guest writes use a disposable disk copy.
@MainActor @Test func cpuUpgradeSwitchSurvivesStartupPointerMotion() throws {
    let env = ProcessInfo.processInfo.environment
    guard env["MACCLASSIC_SWITCH_BOOT_TEST"] == "1",
          let romPath = env["MACCLASSIC_QUADRA_ROM"], let diskPath = env["MACCLASSIC_QUADRA_DISK"] else { return }
    _ = NSApplication.shared
    let defaults = UserDefaults.standard
    let saved = defaults.dictionaryRepresentation()
    let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("switch-\(UUID().uuidString).img")
    try FileManager.default.copyItem(at: URL(fileURLWithPath: diskPath), to: temporary)
    defer {
        try? FileManager.default.removeItem(at: temporary)
        for key in defaults.dictionaryRepresentation().keys where saved[key] == nil { defaults.removeObject(forKey: key) }
        for (key, value) in saved { defaults.set(value, forKey: key) }
    }
    defaults.removeObject(forKey: "PRAM.Quadra 700")
    let reverse = env["MACCLASSIC_SWITCH_START_68060"] == "1"
    let setup = MachineSetup(model: .quadra700, rom: URL(fileURLWithPath: romPath), resolution: "1920x1080", cpuUpgrade: !reverse, mc68060: reverse, jit: env["MACCLASSIC_SWITCH_JIT"] != "0")
    let engine = try setup.engine(limit: nil, turbo: false)
    engine.apply(.attachHardDisk(try SCSIDisk(writableImageAt: temporary), id: 0))
    let display = MachineDisplay(engine: engine, setup: setup, limit: nil, snapshot: nil)
    display.runAlert = { _ in
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        return .alertFirstButtonReturn
    }
    defer {
        _ = display.engine.stopAndWait()
        for disk in display.engine.media.hardDisks { try? disk.eject(force: true) }
        try? FileManager.default.removeItem(at: display.log.url)
    }
    engine.start()
    for index in 0..<4 {
        if index > 0 {
            if display.setup.mc68060 { display.toggleCPUUpgrade() }
            else { display.toggle68060() }
        }
        let deadline = Date().addingTimeInterval(150)
        var output = display.engine.collect()
        let target: UInt64 = display.setup.mc68060 ? 3_000_000_000 : 2_000_000_000
        var dismissed = false
        var last: PackedFramebuffer?
        while output.instructions < target && output.reason == nil && Date() < deadline {
            if !dismissed && output.instructions > target / 3 {
                display.engine.send(.key(0x24, true))
                display.engine.send(.key(0x24, false))
                dismissed = true
            }
            if index > 0 && output.instructions < target / 3 {
                display.engine.send(.point(900 + Int(output.instructions % 100), 400, false))
            }
            if let frame = output.video { last = frame; display.imageView.present(frame) }
            RunLoop.current.run(until: Date().addingTimeInterval(0.008))
            output = display.engine.collect()
        }
        let frame = try #require(output.video ?? last)
        print("CPU switch boot \(index): 68060=\(display.setup.mc68060), PC=$\(String(output.pc, radix: 16)), \(frame.width)x\(frame.height)x\(frame.bitsPerPixel)")
        #expect(output.reason == nil)
        #expect(output.instructions >= target)
        #expect(frame.width == 1920 && frame.height == 1080)
        #expect(Set(frame.bytes).count > 2)
    }
}
