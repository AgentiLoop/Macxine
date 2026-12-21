import Foundation
import Metal
import os

/// Page-aligned pixel memory that Metal reads in place (`makeBuffer(bytesNoCopy:)`), so a
/// frame is not copied again on its way to the GPU.
public final class FrameStorage: @unchecked Sendable {
    let pointer: UnsafeMutableRawPointer
    let capacity: Int
    /// What the contents were copied for: geometry, and the DAFB write count they include.
    fileprivate var layout: [Int] = []
    fileprivate var filledAt: UInt64 = 0
    /// Made and used on the main thread only.
    private var buffer: MTLBuffer?

    init(capacity: Int) {
        let page = Int(getpagesize())
        self.capacity = max(page, (capacity + page - 1) / page * page)
        pointer = UnsafeMutableRawPointer.allocate(byteCount: self.capacity, alignment: page)
    }

    deinit {
        buffer = nil
        pointer.deallocate()
    }

    func metalBuffer(_ device: MTLDevice) -> MTLBuffer? {
        if buffer == nil {
            buffer = device.makeBuffer(bytesNoCopy: pointer, length: capacity, options: .storageModeShared, deallocator: nil)
        }
        return buffer
    }
}

/// One immutable scanout snapshot. Pixels remain in the guest's packed, big-endian format.
public struct PackedFramebuffer: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let rowBytes: Int
    public let bitsPerPixel: Int
    public let palette: [UInt32]
    /// Number of pixel bytes.
    public let count: Int
    let storage: FrameStorage
    /// Set by `FramePool`: frames with equal versions and palettes hold the same pixels.
    let version: FrameVersion?

    struct FrameVersion: Equatable { let pool: UInt64, writes: UInt64 }

    public var bytes: [UInt8] { Array(UnsafeRawBufferPointer(start: storage.pointer, count: count)) }

    public init(width: Int, height: Int, rowBytes: Int, bitsPerPixel: Int,
                bytes: [UInt8], palette: [UInt32]) {
        let storage = FrameStorage(capacity: bytes.count)
        bytes.withUnsafeBytes { if let base = $0.baseAddress { storage.pointer.copyMemory(from: base, byteCount: $0.count) } }
        self.init(width: width, height: height, rowBytes: rowBytes, bitsPerPixel: bitsPerPixel,
                  count: bytes.count, storage: storage, palette: palette, version: nil)
    }

    init(width: Int, height: Int, rowBytes: Int, bitsPerPixel: Int, count: Int,
         storage: FrameStorage, palette: [UInt32], version: FrameVersion?) {
        precondition(width >= 0 && width <= 2048 && height >= 0 && height <= 2048)
        precondition(rowBytes >= 0 && rowBytes <= 16384)
        precondition([1, 2, 4, 8, 16, 32].contains(bitsPerPixel))
        precondition(palette.count == 256)
        precondition(count <= storage.capacity)
        self.width = width
        self.height = height
        self.rowBytes = rowBytes
        self.bitsPerPixel = bitsPerPixel
        self.count = count
        self.storage = storage
        self.palette = palette
        self.version = version
    }

    public init(_ video: DAFB) {
        let scanout = Scanout(video)
        self.init(width: scanout.width, height: scanout.height, rowBytes: video.rowBytes,
                  bitsPerPixel: video.bitsPerPixel,
                  bytes: Array(video.vram[scanout.start..<(scanout.start + scanout.count)]), palette: video.palette)
    }

    public static func == (a: PackedFramebuffer, b: PackedFramebuffer) -> Bool {
        guard a.width == b.width, a.height == b.height, a.rowBytes == b.rowBytes,
              a.bitsPerPixel == b.bitsPerPixel, a.count == b.count, a.palette == b.palette else { return false }
        if let x = a.version, let y = b.version { return x == y }
        return a.storage === b.storage || memcmp(a.storage.pointer, b.storage.pointer, a.count) == 0
    }
}

/// The part of VRAM the DAFB is showing.
struct Scanout {
    let width: Int, height: Int, start: Int, count: Int

    init(_ video: DAFB) {
        width = video.displayEnabled ? min(video.width, 2048) : 0
        height = video.displayEnabled ? min(video.height, 2048) : 0
        start = min(video.scanoutStart, video.vramCapacity)
        count = width > 0 && height > 0
            ? min((height - 1) * video.rowBytes + (width * video.bitsPerPixel + 7) / 8, video.vramCapacity - start) : 0
    }
}

/// Captures one DAFB's frames into reused memory. A buffer is reused only once nothing
/// else (the window, the GPU) still holds it, and then only the 1 KB blocks of VRAM
/// written since it was last filled are copied.
public final class FramePool: @unchecked Sendable {
    private static let ids = OSAllocatedUnfairLock(initialState: UInt64(0))
    private static let maximumBuffers = 4
    private let id = FramePool.ids.withLock { $0 += 1; return $0 }
    private var storages: [FrameStorage] = []
    private var last: (layout: [Int], palette: [UInt32], writes: UInt64)?

    public init() {}

    /// The current picture, or nil when it has not changed since the last capture or every
    /// buffer is still in use (the next capture then picks the change up).
    public func capture(_ video: DAFB) -> PackedFramebuffer? {
        let scanout = Scanout(video)
        let layout = [scanout.width, scanout.height, video.rowBytes, video.bitsPerPixel, scanout.start, scanout.count]
        if let last, last.writes == video.vramWrites, last.layout == layout, last.palette == video.palette { return nil }
        guard let index = freeStorage(capacity: scanout.count) else { return nil }
        let storage = storages[index]
        video.vram.withUnsafeBytes { vram in
            func copy(_ from: Int, _ to: Int) {
                storage.pointer.advanced(by: from - scanout.start)
                    .copyMemory(from: vram.baseAddress!.advanced(by: from), byteCount: to - from)
            }
            let end = scanout.start + scanout.count
            if storage.layout != layout {
                if scanout.count > 0 { copy(scanout.start, end) }
            } else if scanout.count > 0 {
                var block = scanout.start >> 10
                while block << 10 < end {
                    if video.blockWrites[block] > storage.filledAt {
                        copy(max(block << 10, scanout.start), min((block + 1) << 10, end))
                    }
                    block += 1
                }
            }
        }
        storage.layout = layout
        storage.filledAt = video.vramWrites
        last = (layout, video.palette, video.vramWrites)
        return PackedFramebuffer(width: scanout.width, height: scanout.height, rowBytes: video.rowBytes,
                                 bitsPerPixel: video.bitsPerPixel, count: scanout.count, storage: storage,
                                 palette: video.palette, version: .init(pool: id, writes: video.vramWrites))
    }

    private func freeStorage(capacity: Int) -> Int? {
        for index in storages.indices where isKnownUniquelyReferenced(&storages[index]) {
            if storages[index].capacity < capacity { storages[index] = FrameStorage(capacity: capacity) }
            return index
        }
        guard storages.count < Self.maximumBuffers else { return nil }
        storages.append(FrameStorage(capacity: capacity))
        return storages.count - 1
    }
}
