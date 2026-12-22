import AppKit
import MacClassicCore

/// The Macintoshes this emulator can be. A ROM file's size tells which one it is for,
/// and between the two with 512 KiB ROMs the checksum in its first four bytes.
enum MachineModel: String, CaseIterable {
    case classic, classicII = "classic2", quadra700

    /// The Classic II ROM's checksum.
    static let classicIIChecksum: [UInt8] = [0x31, 0x93, 0x67, 0x0E]

    var name: String {
        switch self {
        case .classic: return MacintoshClassic.displayName
        case .classicII: return MacintoshClassicII.displayName
        case .quadra700: return Quadra700.displayName
        }
    }
    var romSize: Int { self == .quadra700 ? Quadra700Bus.romSize : MacintoshBus.romSize }
    var ramSizes: [Int] {
        switch self {
        case .classic: return MacintoshBus.supportedRAMMegabytes
        case .classicII: return ClassicIIBus.supportedRAMMegabytes
        case .quadra700: return Quadra700Bus.supportedRAMMegabytes
        }
    }

    var defaultRAMMegabytes: Int {
        switch self {
        case .classic: return 4
        case .classicII: return 10
        case .quadra700: return 36
        }
    }

    var rememberedRAMMegabytes: Int {
        let saved = UserDefaults.standard.integer(forKey: "RAM.\(rawValue)")
        return ramSizes.contains(saved) ? saved : defaultRAMMegabytes
    }
    /// Screen sizes, the machine's own first.
    var resolutions: [String] {
        switch self {
        case .classic: return ["512x342", "800x600", "1024x768"]
        case .classicII: return ["512x342"]
        case .quadra700: return ["640x480", "512x384", "640x870", "832x624", "800x600", "1024x768", "1152x864", "1152x870",
                                 "1600x1200", "1920x1080", "1920x1200"]
        }
    }

    /// Whether this machine can be given a screen of `size` ("WxH"): any of its listed
    /// sizes, and on the Quadra also a custom size up to 1920x1200 (the BeigeBox XHD).
    func accepts(_ size: String) -> Bool {
        switch self {
        case .classic, .classicII: return resolutions.contains(size)
        case .quadra700: return DAFB.Monitor(resolution: size) != nil
        }
    }

    /// The machine a ROM file is for, by its size and, at 512 KiB, its checksum.
    init?(rom url: URL) {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let head = (try? FileHandle(forReadingFrom: url).read(upToCount: 4)).flatMap { $0 }.map { Array($0) } ?? []
        self.init(romSize: size, head: head)
    }

    init?(romSize: Int, head: [UInt8]) {
        if romSize == MacintoshBus.romSize && head == Self.classicIIChecksum { self = .classicII } else { self.init(romSize: romSize) }
    }
    /// The processor upgrade this machine can be fitted with: its name in the Machine menu
    /// and in the window's title.
    var cpuUpgrade: (name: String, short: String)? {
        self == .quadra700 ? ("Sonnet QuadDoubler (50 MHz 68040)", "QuadDoubler") : nil
    }

    init?(romSize: Int) {
        guard let model = Self.allCases.first(where: { $0.romSize == romSize }) else { return nil }
        self = model
    }

    /// The machine used last in a window.
    static var remembered: MachineModel? { UserDefaults.standard.string(forKey: "Machine").flatMap(MachineModel.init) }

    /// The ROM this machine last ran from in a window, if the file is still there.
    var rememberedROM: URL? {
        guard let path = UserDefaults.standard.string(forKey: "ROM.\(rawValue)"),
              FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }

    /// Makes this machine and `rom` what a launch without a ROM path starts.
    func remember(rom: URL) {
        let defaults = UserDefaults.standard
        defaults.set(rawValue, forKey: "Machine")
        defaults.set(rom.path, forKey: "ROM.\(rawValue)")
        var recent = defaults.stringArray(forKey: "RecentROMs") ?? []
        recent.removeAll { $0 == rom.path }
        recent.insert(rom.path, at: 0)
        defaults.set(Array(recent.prefix(8)), forKey: "RecentROMs")
    }

    /// The startup hard disk this machine last had in a window, if the file is still there.
    var rememberedStartupDisk: StartupDisk? {
        guard let path = UserDefaults.standard.string(forKey: "StartupDisk.\(rawValue)"),
              FileManager.default.fileExists(atPath: path) else { return nil }
        return StartupDisk(url: URL(fileURLWithPath: path), writable: UserDefaults.standard.bool(forKey: "StartupDiskWritable.\(rawValue)"))
    }

    /// Makes `disk` what a window of this machine starts up from when it is given no other.
    func remember(startupDisk disk: StartupDisk) {
        UserDefaults.standard.set(disk.url.path, forKey: "StartupDisk.\(rawValue)")
        UserDefaults.standard.set(disk.writable, forKey: "StartupDiskWritable.\(rawValue)")
    }
}

/// A startup hard disk image and how it is attached: written in place, or read-only from
/// memory. A disk that was attached read-only is not written the next time either.
struct StartupDisk {
    var url: URL
    var writable: Bool

    func open() throws -> SCSIDisk {
        writable ? try SCSIDisk(writableImageAt: url) : try SCSIDisk(image: Array(try Data(contentsOf: url)))
    }

    /// An alert's title and text when the image cannot be opened and the Macintosh starts without it.
    func failure(_ error: Error) -> (String, String) {
        let reason = error as? SCSIDisk.ImageError == .imageInUse ? "It is open in another emulator or tool." : "\(error)."
        return ("The startup disk \(url.lastPathComponent) could not be opened",
                "\(reason) The Macintosh has no startup disk: choose one with Machine > Startup Hard Disk… or Machine > Recent Hard Disks.")
    }
}

/// What is fixed when a Macintosh is switched on: which machine it is, its ROM, its
/// screen and its processor. Changing any of them means building the machine again.
extension MachineModel {
    /// The 68040 JIT compiles to arm64: the Quadra 700 on Apple silicon only.
    static func supportsJIT(_ model: MachineModel) -> Bool {
        #if arch(arm64)
        model == .quadra700
        #else
        false
        #endif
    }
}

struct MachineSetup {
    var model: MachineModel
    var rom: URL
    /// Nil is the machine's own screen size.
    var resolution: String?
    var maximumColors = Quadra700.MaximumColors.millions
    /// The model's `cpuUpgrade` is fitted.
    var cpuUpgrade = false
    /// The Quadra has the emulator's 68060 upgrade, a 50 MHz MC68060, instead (`--68060`).
    var mc68060 = false
    /// Run the Quadra's 68040 with compiled blocks (`--jit`).
    var jit = false
    var ramMegabytes: Int?
    var effectiveRAMMegabytes: Int { ramMegabytes ?? model.defaultRAMMegabytes }

    private func ramBytes() throws -> Int {
        guard model.ramSizes.contains(effectiveRAMMegabytes) else {
            throw SetupError.unsupportedRAM(effectiveRAMMegabytes, model)
        }
        return effectiveRAMMegabytes * 1024 * 1024
    }

    enum SetupError: LocalizedError {
        case notAROM(URL, size: Int, MachineModel)
        case invalidChecksum(URL)
        case unsupportedRAM(Int, MachineModel)
        case screenNeedsOtherROM(URL, String, MachineModel)

        var errorDescription: String? {
            switch self {
            case .unsupportedRAM(let size, let model):
                return "\(model.name) does not support \(size) MB. Choose \(model.ramSizes.map(String.init).joined(separator: ", ")) MB."
            case .invalidChecksum(let url):
                return "\(url.lastPathComponent) failed its ROM checksum. Choose an unmodified ROM dump."
            case .notAROM(let url, let size, let model):
                if size == model.romSize {
                    return "\(url.lastPathComponent) is not a \(model.name) ROM: it is a \((MachineModel(rom: url) ?? model).name) ROM."
                }
                let other = MachineModel(rom: url).map { " It has the size of a \($0.name) ROM." } ?? ""
                return "\(url.lastPathComponent) is not a \(model.name) ROM: it holds \(size) bytes, and a \(model.name) ROM holds \(model.romSize).\(other)"
            case .screenNeedsOtherROM(_, let resolution, .classicII):
                return "The Macintosh Classic II has no \(resolution) screen: it runs at 512x342 only."
            case .screenNeedsOtherROM(let url, let resolution, let model):
                return "\(url.lastPathComponent) cannot be used at \(resolution). That screen size is a patch for one ROM, \(model == .classic ? "A49F9914" : "420DBFF3"); other ROMs run at \(model.resolutions[0]) only."
            }
        }
    }

    /// The file name and the checksum the ROM carries in its first four bytes.
    var romDescription: String {
        let head = (try? FileHandle(forReadingFrom: rom).read(upToCount: 4)) ?? Data()
        return rom.lastPathComponent + (head.count == 4 ? "  ($" + head.map { String(format: "%02X", $0) }.joined() + ")" : "")
    }

    private func romBytes() throws -> [UInt8] {
        let bytes = Array(try Data(contentsOf: rom))
        guard bytes.count == model.romSize, MachineModel(romSize: bytes.count, head: Array(bytes.prefix(4))) == model else {
            throw SetupError.notAROM(rom, size: bytes.count, model)
        }
        let stored = bytes.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        let checkedSize = model == .classic ? 256 * 1024 : bytes.count
        let checksum = stride(from: 4, to: checkedSize, by: 2).reduce(UInt32(0)) {
            $0 &+ (UInt32(bytes[$1]) << 8 | UInt32(bytes[$1 + 1]))
        }
        guard stored != 0, stored != UInt32.max, checksum == stored else { throw SetupError.invalidChecksum(rom) }
        return bytes
    }

    func classic() throws -> MacintoshClassic {
        let resolution = resolution ?? model.resolutions[0]
        guard let mode = ClassicVideoMode(rawValue: resolution) else { throw SetupError.screenNeedsOtherROM(rom, resolution, model) }
        do {
            return try MacintoshClassic(rom: romBytes(), videoMode: mode, ramSize: ramBytes())
        } catch ClassicVideoMode.PatchError.unsupportedROM {
            throw SetupError.screenNeedsOtherROM(rom, resolution, model)
        }
    }

    func classicII() throws -> MacintoshClassicII {
        guard resolution == nil || resolution == model.resolutions[0] else {
            throw SetupError.screenNeedsOtherROM(rom, resolution ?? "", model)
        }
        return try MacintoshClassicII(rom: romBytes(), ramSize: ramBytes())
    }

    func quadra() throws -> Quadra700 {
        do {
            return try Quadra700(rom: romBytes(), monitor: DAFB.Monitor(resolution: resolution ?? model.resolutions[0]) ?? .hiRes640x480,
                                 maximumColors: maximumColors, processor: mc68060 ? .mc68060 : cpuUpgrade ? .quadDoubler : .mc68040, jit: jit, idleSkip: true,
                                 ramSize: ramBytes())
        } catch Quadra700BusError.unsupportedVideoROM {
            throw SetupError.screenNeedsOtherROM(rom, resolution ?? model.resolutions[0], model)
        }
    }

    /// A machine built from this setup, with no disks, ready for a window to run.
    func engine(limit: UInt64?, turbo: Bool) throws -> any MachineEngine {
        switch model {
        case .classic: return MachineEmulator(machine: try classic(), limit: limit, turbo: turbo)
        case .classicII: return MachineEmulator(machine: try classicII(), limit: limit, turbo: turbo)
        case .quadra700: return MachineEmulator(machine: try quadra(), limit: limit, turbo: turbo)
        }
    }
}

/// Asks for one file. Works before the application's own event loop runs, for a launch
/// that has no ROM to start from.
@MainActor func chooseFile(_ title: String, _ message: String) -> URL? {
    let app = NSApplication.shared
    if app.activationPolicy() != .regular {
        app.setActivationPolicy(.regular)
        app.activate(ignoringOtherApps: true)
    }
    let panel = NSOpenPanel()
    panel.title = title
    panel.message = message
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = false
    return panel.runModal() == .OK ? panel.url : nil
}

/// Asks which screen size to start `model` at, before it is switched on: every size it
/// has, the BeigeBox XHD's marked, `current` chosen. Nil if the user quits instead.
@MainActor func chooseScreenSize(for model: MachineModel, current: String) -> String? {
    let app = NSApplication.shared
    if app.activationPolicy() != .regular {
        app.setActivationPolicy(.regular)
        app.activate(ignoringOtherApps: true)
    }
    let sizes = model.resolutions.sorted {
        let a = $0.split(separator: "x").compactMap { Int($0) }, b = $1.split(separator: "x").compactMap { Int($0) }
        return a[0] * a[1] < b[0] * b[1]
    }
    let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 240, height: 26), pullsDown: false)
    for size in sizes {
        let xhd = model == .quadra700 && DAFB.Monitor(resolution: size)?.isExtension == true
        popup.addItem(withTitle: xhd ? "\(size) (BeigeBox XHD)" : size)
        popup.lastItem?.representedObject = size
    }
    popup.selectItem(at: sizes.firstIndex(of: current) ?? 0)
    let alert = NSAlert()
    alert.messageText = "Start the \(model.name) at which screen size?"
    alert.informativeText = "The Monitors menu changes it later, with a restart."
    alert.accessoryView = popup
    alert.addButton(withTitle: "Start Up")
    alert.addButton(withTitle: "Quit")
    guard alert.runModal() == .alertFirstButtonReturn else { return nil }
    return popup.selectedItem?.representedObject as? String
}
