import CoreImage
import Foundation
import Testing
import Vision
@testable import MacClassicCore
@testable import M68K

/// The guest text Vision reads on the screen.
private func screenText(_ video: DAFB) throws -> [String] {
    var rgba: [UInt8] = []
    let size = video.renderRGBA(into: &rgba)
    let image = CIImage(bitmapData: Data(rgba), bytesPerRow: size.width * 4,
                        size: CGSize(width: size.width, height: size.height),
                        format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        .transformed(by: CGAffineTransform(scaleX: 3, y: 3))
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(ciImage: image).perform([request])
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
}

/// Palettes.h: SetDepth(MainDevice, depth, 1, 1), called for the guest at one of its event calls.
private func setDepth(_ depth: Int, on machine: inout Quadra700) throws {
    try runToGuestEventCall(&machine)
    let stack = machine.cpu[address: 7]
    let code = stack - 64
    let before = machine.cpu.asMC68040!
    try withUnsafeMutablePointer(to: &machine.bus) { base in
        var memory = MC68040TranslatingBus(base: base, cpu: before, supervisor: true)
        try memory.writeWord(0xFFFF, at: stack - 2)
        try memory.writeLong(try memory.longRead(at: 0x08A4), at: stack - 6)
        try memory.writeWord(UInt16(depth), at: stack - 8)
        try memory.writeWord(1, at: stack - 10)
        try memory.writeWord(1, at: stack - 12)
        for (index, word): (Int, UInt16) in [0x303C, 0x0A13, 0xAAA2].enumerated() {
            try memory.writeWord(word, at: code + UInt32(index * 2))
        }
    }
    machine.cpu[address: 7] = stack - 12
    machine.cpu.programCounter = code
    for _ in 0..<40_000_000 {
        try machine.step()
        if machine.cpu.programCounter == code + 6 { break }
    }
    machine.cpu = QuadraCPU(before)
}

private final class Failures: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = [], notes: [String] = []
    func add(_ line: String) { lock.withLock { lines.append(line) } }
    func note(_ line: String) { lock.withLock { notes.append(line) } }
    var all: [String] { lock.withLock { lines } }
    var allNotes: [String] { lock.withLock { notes.sorted() } }
}

/// Opt-in: MACCLASSIC_QUADRA_ROM and MACCLASSIC_QUADRA_DISK, a System 7.5 image that boots to
/// the Finder; the image is only read. MACCLASSIC_QUADRA_SIZES ("1920x1080,1600x1200")
/// limits the run to those sizes.
///
/// Every screen size the Quadra offers boots to a Finder whose screen is that size as the
/// guest sees it (the main device's rectangle and depth), as the DAFB draws it, and with the
/// menu bar legible, at each depth the size has. The stock monitors are told apart by their
/// sense lines alone; the others are the BeigeBox XHD, the two-page monitor's sResource
/// resized in memory.
@Test func quadraScreenSizesBootToADesktopAtEveryDepth() throws {
    let env = ProcessInfo.processInfo.environment
    guard let romPath = env["MACCLASSIC_QUADRA_ROM"], let diskPath = env["MACCLASSIC_QUADRA_DISK"] else { return }
    let rom = Array(try Data(contentsOf: URL(fileURLWithPath: romPath)))
    let disk = Array(try Data(contentsOf: URL(fileURLWithPath: diskPath)))
    // (size, maximum colors for an extension size, depths to try after the first screen)
    let cases: [(String, Quadra700.MaximumColors, [Int])] = [
        ("640x480", .millions, [8]), ("512x384", .millions, [8]), ("640x870", .millions, [8]),
        ("832x624", .millions, [8]), ("1152x870", .millions, [8]),
        ("800x600", .millions, [8, 32]), ("800x600", .thousands, [16]),
        ("1024x768", .millions, [8, 32]), ("1152x864", .millions, [8, 32]), ("1152x864", .thousands, [16]),
        ("1024x600", .millions, [32]),
        ("1600x1200", .millions, [8, 32]), ("1920x1080", .millions, [8, 32]),
        // 1920x1200 is too large for millions of colors in 8 MB: asked for, it has thousands.
        ("1920x1200", .millions, [1, 4, 8, 16]),
    ].filter { testCase in env["MACCLASSIC_QUADRA_SIZES"].map { $0.split(separator: ",").contains(Substring(testCase.0)) } ?? true }
    let failures = Failures()
    DispatchQueue.concurrentPerform(iterations: cases.count) { index in
        let (size, colors, depths) = cases[index]
        let label = "\(size)\(DAFB.Monitor(resolution: size)?.isExtension == true ? colors == .millions ? " millions" : " thousands" : "")"
        do {
            let monitor = try #require(DAFB.Monitor(resolution: size))
            let parts = size.split(separator: "x").compactMap { Int($0) }
            var machine = try Quadra700(rom: rom, monitor: monitor, maximumColors: colors)
            machine.attachHardDisk(try SCSIDisk(image: disk), id: 0)
            try machine.run(instructions: 2_500_000_000)
            // The image is read only, so Mac OS asks about the last shutdown: Return dismisses it.
            machine.bus.adb.key(0x24, down: true); try machine.run(instructions: 6_000_000)
            machine.bus.adb.key(0x24, down: false); try machine.run(instructions: 120_000_000)
            func check(_ depth: Int?) throws {
                func word(_ a: UInt32) -> Int { Int(Int16(bitPattern: (try? machine.bus.readWord(at: a)) ?? 0)) }
                func long(_ a: UInt32) -> UInt32 { (try? machine.bus.longRead(at: a)) ?? 0 }
                let device = long(long(0x08A4)), map = long(long(device + 22))
                let rect = (w: word(device + 40), h: word(device + 38)), pixelSize = word(map + 32)
                let frame = machine.bus.video.frame()
                let text = try screenText(machine.bus.video).joined(separator: " ")
                var problems: [String] = []
                if rect.w != parts[0] || rect.h != parts[1] { problems.append("guest screen \(rect.w)x\(rect.h)") }
                if frame.width != parts[0] || frame.height != parts[1] { problems.append("DAFB frame \(frame.width)x\(frame.height)") }
                if let depth, pixelSize != depth { problems.append("depth \(pixelSize), asked \(depth)") }
                if word(map + 4) & 0x3FFF < parts[0] * pixelSize / 8 { problems.append("rowBytes \(word(map + 4) & 0x3FFF)") }
                if !text.contains("Edit") || !text.contains("Special") { problems.append("menu bar unreadable: \(text.prefix(80))") }
                failures.note("\(label) @ \(pixelSize) bit: guest \(rect.w)x\(rect.h), frame \(frame.width)x\(frame.height), rowBytes \(word(map + 4) & 0x3FFF), baseAddr \(String(long(map), radix: 16))")
                if !problems.isEmpty { failures.add("\(label) @ \(depth.map(String.init) ?? "boot"): \(problems.joined(separator: "; "))") }
            }
            try check(nil)
            for depth in depths {
                try setDepth(depth, on: &machine)
                try machine.run(instructions: 60_000_000)
                try check(depth)
            }
        } catch {
            failures.add("\(label): \(error)")
        }
    }
    for line in failures.allNotes { print("SIZE", line) }
    #expect(failures.all.isEmpty, "\(failures.all)")
}
