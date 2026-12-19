import CoreMedia
import CoreVideo
import Foundation

struct LocalFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// One producer owns the pool. The scheduler can retain the active and pending buffers.
final class LocalBuffers {
    private let pool: CVPixelBufferPool
    private let limit = [kCVPixelBufferPoolAllocationThresholdKey: 4] as CFDictionary

    init(size: CaptureSize) throws {
        var attributes = VirtualCamera.pixelBufferAttributes
        attributes[kCVPixelBufferWidthKey] = size.width
        attributes[kCVPixelBufferHeightKey] = size.height
        var result: CVPixelBufferPool?
        guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &result) == kCVReturnSuccess,
            let result
        else { throw LocalFailure("Cannot create the local input pool.") }
        pool = result
    }

    func take() throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, limit, &buffer) == kCVReturnSuccess,
            let buffer
        else { throw LocalFailure("Local input pool full.") }
        CVBufferRemoveAllAttachments(buffer)
        return buffer
    }

    static func sample(_ buffer: CVPixelBuffer, at time: CMTime, duration: CMTime) throws -> CMSampleBuffer {
        try CMSampleBuffer(
            imageBuffer: buffer, formatDescription: CMVideoFormatDescription(imageBuffer: buffer),
            sampleTiming: CMSampleTimingInfo(duration: duration, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        )
    }
}

struct SyntheticSource: LocalFrameSource {
    let size: CaptureSize
    let seconds: Double
    var fps = 30
    var skipEvery = 0
    var delay = 0.0
    var missingColorEvery = 0

    func deliver(to receive: FrameReceiver, beforeFrame: (Int) throws -> Void) throws -> Int {
        let pool = try LocalBuffers(size: size)
        let start = hostSeconds()
        var count = 0
        var index = 0
        while Double(index) / Double(fps) < seconds {
            let deadline = start + Double(index) / Double(fps)
            Thread.sleep(forTimeInterval: max(0, deadline + delay - hostSeconds()))
            if skipEvery == 0 || !(index + 1).isMultiple(of: skipEvery) {
                try beforeFrame(count)
                try autoreleasepool {
                    let buffer = try pool.take()
                    let time = CMTime(seconds: deadline, preferredTimescale: 60_000)
                    try Self.paint(buffer, token: UInt32(truncatingIfNeeded: time.value))
                    if missingColorEvery > 0 && (index + 1).isMultiple(of: missingColorEvery) {
                        CVBufferRemoveAllAttachments(buffer)
                    }
                    receive(
                        try LocalBuffers.sample(buffer, at: time, duration: CMTime(value: 1, timescale: Int32(fps))))
                }
                count += 1
            }
            index += 1
        }
        Thread.sleep(forTimeInterval: max(0, start + seconds - hostSeconds()))
        return count
    }

    /// Moving luma block, chroma bands and a repeatable noise stripe. No image file is needed.
    static func paint(_ buffer: CVPixelBuffer, token: UInt32, flash: Bool = false) throws {
        guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else {
            throw LocalFailure("Input lock failed.")
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let y = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
            let uv = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)
        else { throw LocalFailure("Missing planes.") }
        guard CaptureSize.allCases.contains(where: { $0.accepts(buffer) }) else {
            throw LocalFailure("Invalid synthetic frame dimensions.")
        }
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let chromaStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        memset(y, flash ? 230 : 70, stride * height)
        for band in 0..<4 {
            memset(uv + band * chromaStride * (height / 8), 96 + Int32(band * 16), chromaStride * (height / 8))
        }
        let offset = Int(token / 100) % (width - 80)
        for row in 100..<164 { memset(y + row * stride + offset, 190, 80) }
        var seed = token
        for column in 0..<width {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            (y + 180 * stride + column).storeBytes(of: UInt8(16 + seed % 220), as: UInt8.self)
        }
        writeID(y, stride: stride, width: width, height: height, token: token)
        for key in [kCVImageBufferColorPrimariesKey, kCVImageBufferTransferFunctionKey, kCVImageBufferYCbCrMatrixKey] {
            CVBufferSetAttachment(buffer, key, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        }
    }

    private static func writeID(_ y: UnsafeMutableRawPointer, stride: Int, width: Int, height: Int, token: UInt32) {
        for bit in 0..<32 {
            let value: Int32 = token & (1 << bit) == 0 ? 16 : 235
            for row in 0..<24 { memset(y + row * stride + bit * 12, value, 12) }
            // The center strip goes through the identity crop and composite.
            for row in (height / 2 - 6)..<(height / 2 + 6) {
                memset(y + row * stride + width / 2 - 96 + bit * 6, value, 6)
            }
        }
    }

    static func matches(_ sample: CMSampleBuffer, input: CaptureSize, checkCrop: Bool) -> Bool {
        guard let buffer = sample.imageBuffer, CaptureSize.hd.accepts(buffer),
            CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess
        else { return false }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let y = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return false }
        let token = UInt32(truncatingIfNeeded: sample.presentationTimeStamp.value)
        let step = input == .hd ? 12 : 8
        let middle = y + CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) * (VirtualCamera.height / 2)
        func matches(_ base: UnsafeMutableRawPointer, step: Int) -> Bool {
            (0..<32).allSatisfy { bit in
                let value = base.load(fromByteOffset: bit * step + step / 2, as: UInt8.self)
                return token & (1 << bit) == 0 ? value < 32 : value > 220
            }
        }
        return matches(y, step: step)
            && (!checkCrop || matches(middle + VirtualCamera.width / 2 - 8 * step, step: step / 2))
    }
}
