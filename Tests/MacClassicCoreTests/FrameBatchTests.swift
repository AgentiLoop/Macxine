import Testing
import MacClassicCore
@testable import Classic

private func batchFrame(_ value: UInt8, width: Int = 8, color: UInt32 = 0xFFFFFF) -> PackedFramebuffer {
    var palette = [UInt32](repeating: 0, count: 256)
    palette[0] = color
    return PackedFramebuffer(width: width, height: 1, rowBytes: width, bitsPerPixel: 8,
                             bytes: [UInt8](repeating: value, count: width), palette: palette)
}

@Test func frameBatchCoalescesProgressiveRedrawAndFlushesFinalFrame() {
    var batch = FrameBatch()
    let initial = batchFrame(0)
    batch.submit(initial, at: 0)
    #expect(batch.take(at: 0) == initial)
    batch.submit(batchFrame(1), at: 0.010)
    #expect(batch.take(at: 0.020) == nil)
    let final = batchFrame(2)
    batch.submit(final, at: 0.027)
    #expect(batch.take(at: 0.045) == nil)
    #expect(batch.take(at: 0.061) == final)
    #expect(batch.take(at: 1) == nil)
}

@Test func frameBatchContinuousUpdatesHaveBoundedDelay() {
    var batch = FrameBatch()
    batch.submit(batchFrame(0), at: 0)
    _ = batch.take(at: 0)
    for i in 1...5 {
        let time = Double(i) * 0.01
        batch.submit(batchFrame(UInt8(i)), at: time)
        #expect(batch.take(at: time) == nil)
    }
    let latest = batchFrame(6)
    batch.submit(latest, at: 0.061)
    #expect(batch.take(at: 0.061) == latest)
}

@Test func frameBatchDuplicatesDoNotPostponeQuietDeadline() {
    var batch = FrameBatch()
    batch.submit(batchFrame(0), at: 0)
    _ = batch.take(at: 0)
    let changed = batchFrame(1)
    batch.submit(changed, at: 0.01)
    batch.submit(batchFrame(1), at: 0.03)
    #expect(batch.take(at: 0.044) == changed)
}

@Test func frameBatchModePaletteBlankingAndResetAreImmediate() {
    var batch = FrameBatch()
    batch.submit(batchFrame(0), at: 0)
    _ = batch.take(at: 0)
    for frame in [batchFrame(1, width: 16), batchFrame(1, width: 16, color: 0xFF0000),
                  PackedFramebuffer(DAFB())] {
        batch.submit(frame, at: 0.001)
        #expect(batch.take(at: 0.001) == frame)
    }
    batch = FrameBatch()
    let reboot = batchFrame(2)
    batch.submit(reboot, at: 0.002)
    #expect(batch.take(at: 0.002) == reboot)
}

@Test func frameBatchPreservesSnapshotWhileGuestWritesContinue() throws {
    var video = DAFB()
    let pool = FramePool()
    let initial = try #require(pool.capture(video))
    var batch = FrameBatch()
    batch.submit(initial, at: 0)
    video.writeVRAM(123, at: 0)
    #expect(batch.take(at: 0) == initial)
    #expect(initial == PackedFramebuffer(DAFB()))
}