/// DAFB on-board video for the Quadra 700: 2 MB VRAM at $F9000000, registers at $F9800000.
/// Register semantics follow MAME src/mame/apple/dafb.cpp (dafb_base/dafb_device: dafb_r/w,
/// swatch_r/w, ramdac_r/w, clockgen_w, screen_update, read_monitor_sense), retrieved
/// November 28, 2026; not hardware-verified. Registers are 32-bit with 12 valid bits; byte
/// accesses are assembled into longs and a write takes effect on its lowest byte (offset 3).
/// 2 MB VRAM is what 24-bit "millions of colors" needs at 640×480 (1,228,800 bytes at 4 bytes
/// per pixel exceeds 1 MB). The default monitor is Hi-Res 640×480 (sense 6).
public struct DAFB: Equatable, Sendable {
    public static let vramBase: UInt32 = 0xF900_0000
    public static let vramSize = 2 * 1024 * 1024
    /// Emulator extension: the BeigeBox XHD (any extension size) gets 8 MB, four times the
    /// real DAFB maximum: all of slot $9's space below the registers at $F9800000. The
    /// System takes the frame buffer only from the sResource's minor base (slot space), so
    /// this is as much as the guest can address: 1920x1080 fits in millions of colors.
    public static let extendedVRAMSize = 8 * 1024 * 1024
    public var vramCapacity: Int { monitor.isExtension ? Self.extendedVRAMSize : Self.vramSize }
    public static let registerBase: UInt32 = 0xF980_0000
    /// The display on the cable. DAFB has no EDID: the ROM learns what is attached from
    /// three sense lines, the way Apple's monitors were told apart, and then chooses one of
    /// the video sResources in its declaration ROM (one per monitor, each with its own
    /// timings and PixMap sizes).
    public struct Monitor: Equatable, Sendable {
        public let name: String
        /// What the monitor's cable joins together: bits 0-2 are the sense lines and bit 3
        /// is ground, one entry for each set of nodes that are connected.
        public let wiring: [UInt8]
        /// The picture the guest draws, when the timing registers cannot say it exactly
        /// (some stock modes are a line off). Nil takes the size from the timing.
        public let width: Int?, height: Int?
        /// An emulator extension: the stock two-page color monitor's sResource, with its
        /// PixMaps resized to `width` x `height` in the in-memory ROM (`Quadra700.prepareROM`).
        public let isExtension: Bool

        private static let ground: UInt8 = 8
        private init(_ name: String, wiring: [UInt8], size: (Int, Int)? = nil, isExtension: Bool = false) {
            self.name = name
            self.wiring = wiring
            width = size?.0
            height = size?.1
            self.isExtension = isExtension
        }

        /// Sense lines that a standard monitor connects to ground; the code is the lines
        /// left open (Apple's table: 6 is the 13-inch RGB, 2 the 12-inch RGB, 1 portrait).
        private static func standard(_ code: UInt8) -> [UInt8] { [(~code & 7) | ground] }

        /// 13-inch RGB (sense code 6), the Quadra 700's default.
        public static let hiRes640x480 = Monitor("13-inch RGB", wiring: standard(6))
        /// 12-inch RGB (sense code 2).
        public static let rgb512x384 = Monitor("12-inch RGB", wiring: standard(2), size: (512, 384))
        /// Portrait display (sense code 1).
        public static let portrait640x870 = Monitor("Portrait", wiring: standard(1), size: (640, 870))
        /// 16-inch RGB: sense lines 0 and 2 joined, none to ground. A standard code of 7
        /// makes the ROM try the extended protocol, which reads that join.
        public static let rgb832x624 = Monitor("16-inch RGB", wiring: [0b0101], size: (832, 624))
        /// Two-page color (sense code 0), 1152x870: the stock monitor the extension modes borrow.
        public static let rgb1152x870 = Monitor("21-inch two-page color", wiring: standard(0), size: (1152, 870))
        /// The 1024x768 extension, kept under its first name.
        public static let rgb1024x768 = extended(width: 1024, height: 768)

        /// The BeigeBox XHD: an emulated display of any size up to 1920x1200, on the two-page
        /// monitor's sense wiring and timings.
        public static func extended(width: Int, height: Int) -> Monitor {
            Monitor("BeigeBox XHD", wiring: standard(0), size: (width, height), isExtension: true)
        }

        /// The stock monitors, in the order a menu lists them.
        public static let stock: [Monitor] = [.rgb512x384, .hiRes640x480, .portrait640x870, .rgb832x624, .rgb1152x870]
        /// The largest extension size, and what the raster must be a multiple of.
        public static let largestExtension = (width: 1920, height: 1200), granularity = 8

        /// The monitor for a "WxH" screen size: a stock monitor when there is one of that
        /// size, otherwise an extension size if the two-page monitor's sResource can hold it.
        public init?(resolution text: String) {
            let parts = text.split(separator: "x").compactMap { Int($0) }
            guard parts.count == 2, text.split(separator: "x").count == 2 else { return nil }
            let (w, h) = (parts[0], parts[1])
            if let stock = Self.stock.first(where: { $0.width ?? 640 == w && $0.height ?? 480 == h }) {
                self = stock
            } else if w >= 512, h >= 342, w <= Self.largestExtension.width, h <= Self.largestExtension.height,
                      w % Self.granularity == 0, h % Self.granularity == 0 {
                self = Self.extended(width: w, height: h)
            } else {
                return nil
            }
        }

        /// "WxH" as `init(resolution:)` takes it.
        public var resolution: String { "\(width ?? 640)x\(height ?? 480)" }

        /// Whether a millions-of-colors screen of this size fits in the BeigeBox XHD's VRAM,
        /// past the 4 KB the System leaves before the picture (1920x1200 does not; it gets
        /// thousands).
        public var supportsMillions: Bool { (width ?? 640) * 4 * (height ?? 480) + 0x1000 <= DAFB.extendedVRAMSize }

        /// The levels of the three sense lines (bit set: low) when the Mac drives the lines
        /// in `driven` low: a line is low if it is driven, grounded or joined to one that is.
        func senseLow(driven: UInt8) -> UInt8 {
            var low = (driven & 7) | Self.ground
            var changed = true
            while changed {
                changed = false
                for group in wiring where group & low != 0 && group | low != low {
                    low |= group
                    changed = true
                }
            }
            return low & 7
        }
    }
    public var monitor: Monitor = .hiRes640x480

    public private(set) var vram = [UInt8](repeating: 0, count: extendedVRAMSize)
    public private(set) var base: UInt32 = 0
    public private(set) var stride: UInt32 = 1024
    public private(set) var config: UInt32 = 0
    private var timingControl: UInt32 = 0
    private var blockControl: UInt32 = 0
    private var monitorID: UInt8 = 0
    private var test: UInt32 = 0
    private var scsiControl: [UInt32] = [0, 0]
    public private(set) var swatchMode: UInt32 = 1
    private var interruptEnable: UInt32 = 0
    private var interruptStatus: UInt32 = 0
    private var cursorLine: UInt32 = 0
    private var animationLine: UInt32 = 0
    private var swatchTest: UInt32 = 0
    public private(set) var horizontal = [UInt32](repeating: 0, count: 10)
    public private(set) var vertical = [UInt32](repeating: 0, count: 7)
    /// 256 RGB entries.
    public private(set) var palette = [UInt32](repeating: 0, count: 256)
    private var paletteAddress: UInt8 = 0
    private var paletteIndex = 0
    public private(set) var pixelControl: UInt32 = 0
    private var clockRegisters = [UInt8](repeating: 0, count: 16)
    private var writeLatch: UInt32 = 0
    /// 53C96 DRQ inputs, reported in bit 9 of the Turbo SCSI control registers.
    public var scsiDRQ = [false, false]

    public init() {}

    public var interruptRequested: Bool { interruptStatus != 0 }
    /// Bits per pixel from the AC842 pixel bus control (1, 2, 4, 8, AC842a 16, or 32 for 24-bit).
    public var bitsPerPixel: Int {
        // Emulator extension for the 1024x768 monitor: the ROM's 16-bit mode programs pixel
        // bus control $BE, x555 on a Quadra 950's AC842a once its PCBR1 holds $C0 (MAME
        // dafb_q950_device). The Quadra 700's AC842 has no 16-bit mode and the System's DAFB
        // driver never writes PCBR1 here, so take bits 1-4 all set as x555 directly.
        if monitor.isExtension && pixelControl & 0x1E == 0x1E { return 16 }
        switch pixelControl & 0x1C {
        case 0x08: return 2
        case 0x10: return 4
        case 0x18: return 8
        case 0x1C: return 32
        default: return 1
        }
    }
    public var displayEnabled: Bool { swatchMode & 1 == 0 }
    /// Active width/height from the Swatch timing (no convolution/interlace adjustments
    /// beyond MAME's clock divider rule).
    public var width: Int {
        let active = Int(horizontal[8]) - Int(horizontal[7])
        if let width = monitor.width, active > 0 { return width }
        let divider = 1 << Int((pixelControl & 0x60) >> 5)
        if config & 8 != 0 { return max(0, active / divider - 23) }
        return max(0, active * divider)
    }
    public var height: Int {
        let lines = (Int(vertical[5]) >> 1) - (Int(vertical[4]) >> 1)
        if let height = monitor.height, lines > 0 { return height }
        return max(0, config & 4 != 0 ? lines << 1 : lines)
    }
    public var rowBytes: Int { config & 8 != 0 ? 1024 : Int(stride) }

    /// Where the picture starts in video memory. In the 12-inch RGB monitor's 1-bit mode
    /// (configuration bit 6) the ROM programs the base register 512 bytes below the
    /// address the System draws its screen at (the main device's baseAddr; measured on a
    /// booted System 7.5.5: base $E00, baseAddr $1000), so the picture is taken from where
    /// the System drew it. At 2, 4 and 8 bits the two agree.
    var scanoutStart: Int { Int(base) + (config & 0x40 != 0 && bitsPerPixel == 1 ? 0x200 : 0) }

    /// Once per frame: raises the vertical-blank (Swatch register 4 bit 0) and cursor
    /// scanline (bit 2) interrupts when enabled. Both fire at frame granularity here.
    public mutating func verticalBlank() {
        if interruptEnable & 1 != 0 { interruptStatus |= 1 }
        if interruptEnable & 4 != 0 { interruptStatus |= 4 }
    }

    // MARK: VRAM

    /// Emulator bookkeeping, not hardware: the number of VRAM writes so far, and the count
    /// at the last write into each 1 KB block, so a copy of the screen can be brought up to
    /// date by copying only the blocks written since it was made.
    public private(set) var vramWrites: UInt64 = 0
    public private(set) var blockWrites = [UInt64](repeating: 0, count: extendedVRAMSize >> 10)

    public func readVRAM(_ offset: Int) -> UInt8 { offset >= 0 && offset < vramCapacity ? vram[offset] : 0 }
    public mutating func writeVRAM(_ value: UInt8, at offset: Int) {
        if offset >= 0 && offset < vramCapacity {
            vram[offset] = value
            vramWrites &+= 1
            blockWrites[offset >> 10] = vramWrites
        }
    }

    /// Big-endian word and long accesses in one step. The caller checks that all of the
    /// bytes lie inside VRAM (`offset >= 0 && offset + size <= vramCapacity`).
    @inline(__always) public func readVRAMWord(_ offset: Int) -> UInt16 {
        vram.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self) }.bigEndian
    }
    @inline(__always) public func readVRAMLong(_ offset: Int) -> UInt32 {
        vram.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }.bigEndian
    }
    @inline(__always) public mutating func writeVRAMWord(_ value: UInt16, at offset: Int) {
        vram.withUnsafeMutableBytes { $0.storeBytes(of: value.bigEndian, toByteOffset: offset, as: UInt16.self) }
        markWritten(offset, size: 2)
    }
    @inline(__always) public mutating func writeVRAMLong(_ value: UInt32, at offset: Int) {
        vram.withUnsafeMutableBytes { $0.storeBytes(of: value.bigEndian, toByteOffset: offset, as: UInt32.self) }
        markWritten(offset, size: 4)
    }
    /// An access can straddle two 1 KB blocks; both are marked.
    @inline(__always) private mutating func markWritten(_ offset: Int, size: Int) {
        vramWrites &+= 1
        let writes = vramWrites
        blockWrites.withUnsafeMutableBufferPointer {
            $0[offset >> 10] = writes
            $0[(offset + size - 1) >> 10] = writes
        }
    }

    // MARK: Registers (offset relative to $F9800000, 0–$3FF)

    public mutating func read(_ offset: Int) -> UInt8 {
        let register = offset & ~3
        let value: UInt32
        switch register {
        case 0x000..<0x100: value = dafbRead(register)
        case 0x100..<0x200: value = swatchRead(register - 0x100)
        case 0x200..<0x300: value = ramdacRead(register - 0x200, sideEffects: offset & 3 == 3)
        default: value = 0
        }
        return UInt8(truncatingIfNeeded: value >> UInt32(8 * (3 - offset & 3)))
    }

    public mutating func write(_ value: UInt8, to offset: Int) {
        if (0x300..<0x400).contains(offset) {
            clockgenWrite(value, offset: offset - 0x300)
            return
        }
        let shift = UInt32(8 * (3 - offset & 3))
        writeLatch = (writeLatch & ~(0xFF << shift)) | UInt32(value) << shift
        guard offset & 3 == 3 else { return }
        let register = offset & ~3
        let data = writeLatch
        writeLatch = 0
        switch register {
        case 0x000..<0x100: dafbWrite(register, data & 0xFFF)
        case 0x100..<0x200: swatchWrite(register - 0x100, data & 0xFFF)
        case 0x200..<0x300: ramdacWrite(register - 0x200, data)
        default: break
        }
    }

    private func dafbRead(_ register: Int) -> UInt32 {
        switch register {
        case 0x00: return (base >> 9) & 0xFFF
        case 0x04: return (base >> 5) & 0xF
        case 0x08: return stride >> 2
        case 0x0C: return timingControl
        case 0x10: return config
        case 0x1C: return UInt32(monitorSenseLines())
        case 0x24: return scsiControl[0] | (scsiDRQ[0] ? 0x200 : 0)
        case 0x28: return scsiControl[1] | (scsiDRQ[1] ? 0x200 : 0)
        case 0x2C: return (test & 0x1FF) | 1 << 9 // DAFB version 1
        default: return 0
        }
    }

    private mutating func dafbWrite(_ register: Int, _ data: UInt32) {
        switch register {
        case 0x00: base = (base & 0x1E0) | (data & 0xFFF) << 9
        case 0x04: base = (base & ~0x1E0) | (data & 0xF) << 5
        case 0x08: stride = data << 2
        case 0x0C: timingControl = data
        case 0x10: config = data
        case 0x14: blockControl = data
        case 0x1C: monitorID = UInt8(data & 7) ^ 7
        case 0x24: scsiControl[0] = data
        case 0x28: scsiControl[1] = data
        case 0x2C: test = data
        default: break
        }
    }

    /// An extension monitor reuses the 1152x870 color two-page timings and stride; its ROM
    /// PixMap bounds and visible raster are reduced to its own size.
    private func monitorSenseLines() -> UInt8 {
        monitor.senseLow(driven: monitorID)
    }

    private mutating func swatchRead(_ register: Int) -> UInt32 {
        switch register {
        case 0x08: return interruptStatus
        case 0x0C: interruptStatus &= ~4
        case 0x14: interruptStatus &= ~1
        case 0x20: return swatchTest
        case 0x24...0x48: return horizontal[(register - 0x24) >> 2]
        case 0x4C...0x64: return vertical[(register - 0x4C) >> 2]
        default: break
        }
        return 0
    }

    private mutating func swatchWrite(_ register: Int, _ data: UInt32) {
        switch register {
        case 0x00: swatchMode = data
        case 0x04:
            interruptEnable = data
            if data & 1 == 0 { interruptStatus &= ~1 }
            if data & 4 == 0 { interruptStatus &= ~4 }
        case 0x0C: interruptStatus &= ~4
        case 0x14: interruptStatus &= ~1
        case 0x18: cursorLine = data
        case 0x1C: animationLine = data
        case 0x20: swatchTest = data
        case 0x24...0x48: horizontal[(register - 0x24) >> 2] = data
        case 0x4C...0x64: vertical[(register - 0x4C) >> 2] = data
        default: break
        }
    }

    private mutating func ramdacRead(_ register: Int, sideEffects: Bool) -> UInt32 {
        switch register {
        case 0x00:
            if sideEffects { paletteIndex = 0 }
            return UInt32(paletteAddress)
        case 0x10:
            let entry = palette[Int(paletteAddress)]
            let index = paletteIndex
            if sideEffects { paletteIndex += 1 }
            return index < 3 ? (entry >> UInt32(16 - 8 * index)) & 0xFF : 0
        case 0x20: return pixelControl
        default: return 0
        }
    }

    private mutating func ramdacWrite(_ register: Int, _ data: UInt32) {
        switch register {
        case 0x00:
            paletteAddress = UInt8(truncatingIfNeeded: data)
            paletteIndex = 0
        case 0x10:
            let shift = UInt32(16 - 8 * paletteIndex)
            let address = Int(paletteAddress)
            palette[address] = (palette[address] & ~(0xFF << shift)) | (data & 0xFF) << shift
            paletteIndex += 1
            if paletteIndex == 3 {
                paletteIndex = 0
                paletteAddress &+= 1
            }
        // The DAFB drivers select AC842a PCBR1 by writing 1 to the address register first
        // (ROM driver for mode index 4, after programming the depth), so that write must not
        // replace the pixel bus control: it reset millions of colors to 1 bit at startup.
        case 0x20 where paletteAddress == 1: break
        case 0x20: pixelControl = data
        default: break
        }
    }

    private mutating func clockgenWrite(_ value: UInt8, offset: Int) {
        guard offset & 3 == 3 else { return }
        clockRegisters[(offset >> 4) & 15] = value & 0xF
    }

    /// The visible frame as R, G, B, 255 bytes (`width * 4` per row) written into `buffer`,
    /// which is resized only when the geometry changes. Same pixels as `frame()`, without
    /// allocating a pixel array or range-checking every VRAM access through `readVRAM`.
    public func renderRGBA(into buffer: inout [UInt8]) -> (width: Int, height: Int) {
        let width = min(width, 2048), height = min(height, 2048)
        guard displayEnabled, width > 0, height > 0 else { return (0, 0) }
        if buffer.count != width * height * 4 { buffer = [UInt8](repeating: 255, count: width * height * 4) }
        let bits = bitsPerPixel, start = scanoutStart, row = rowBytes, capacity = vramCapacity
        vram.withUnsafeBufferPointer { vram in
            palette.withUnsafeBufferPointer { palette in
                buffer.withUnsafeMutableBufferPointer { out in
                    func byte(_ offset: Int) -> UInt32 { offset < capacity ? UInt32(vram[offset]) : 0 }
                    var o = 0
                    for y in 0..<height {
                        let line = start + y * row
                        for x in 0..<width {
                            let color: UInt32
                            if bits == 32 {
                                let p = line + x * 4
                                color = byte(p + 1) << 16 | byte(p + 2) << 8 | byte(p + 3)
                            } else if bits == 16 {
                                let p = byte(line + x * 2) << 8 | byte(line + x * 2 + 1)
                                color = (p >> 10 & 0x1F) << 19 | (p >> 5 & 0x1F) << 11 | (p & 0x1F) << 3
                            } else {
                                let bit = x * bits
                                color = palette[Int(byte(line + bit / 8) >> UInt32(8 - bits - bit % 8)) & ((1 << bits) - 1)]
                            }
                            out[o] = UInt8(truncatingIfNeeded: color >> 16)
                            out[o + 1] = UInt8(truncatingIfNeeded: color >> 8)
                            out[o + 2] = UInt8(truncatingIfNeeded: color)
                            out[o + 3] = 255
                            o += 4
                        }
                    }
                }
            }
        }
        return (width, height)
    }

    /// Renders the visible frame as 0xRRGGBB pixels (MAME screen_update).
    public func frame() -> (width: Int, height: Int, pixels: [UInt32]) {
        let width = min(width, 2048), height = min(height, 2048)
        guard displayEnabled, width > 0, height > 0 else { return (0, 0, []) }
        var pixels = [UInt32](repeating: 0, count: width * height)
        let bits = bitsPerPixel
        let start = scanoutStart, row = rowBytes
        for y in 0..<height {
            let line = start + y * row
            for x in 0..<width {
                let color: UInt32
                if bits == 32 {
                    let o = line + x * 4
                    color = UInt32(readVRAM(o + 1)) << 16 | UInt32(readVRAM(o + 2)) << 8 | UInt32(readVRAM(o + 3))
                } else if bits == 16 {
                    let o = line + x * 2
                    let p = UInt32(readVRAM(o)) << 8 | UInt32(readVRAM(o + 1))
                    color = (p >> 10 & 0x1F) << 19 | (p >> 5 & 0x1F) << 11 | (p & 0x1F) << 3
                } else {
                    let bit = x * bits
                    let byte = readVRAM(line + bit / 8)
                    let index = Int(byte >> UInt8(8 - bits - bit % 8)) & ((1 << bits) - 1)
                    color = palette[index]
                }
                pixels[y * width + x] = color
            }
        }
        return (width, height, pixels)
    }
}
