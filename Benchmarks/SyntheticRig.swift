import CoreMedia
import Foundation
import os

/// Exercise independent writers on one simulated clock. The offsets are known in advance.
enum SyntheticRig {
    static func write(to directory: URL) throws {
        let group = try StreamGroup(directory: directory)
        let failure = OSAllocatedUnfairLock<String?>(initialState: nil)
        DispatchQueue.concurrentPerform(iterations: StreamGroup.names.count) { stream in
            do {
                let pool = try LocalBuffers(size: .hd)
                for index in 0..<16 {
                    try autoreleasepool {
                        let buffer = try pool.take()
                        let flash = (2...4).contains(index) || (11...13).contains(index)
                        let ticks = index * (2000 + stream) + stream * 60
                        try SyntheticSource.paint(buffer, token: UInt32(ticks), flash: flash)
                        let time = CMTime(value: Int64(ticks), timescale: 60000)
                        let sample = try LocalBuffers.sample(buffer, at: time, duration: VirtualCamera.frameDuration)
                        try group.append(sample, stream: stream, at: time.seconds)
                    }
                }
            } catch {
                failure.withLock { if $0 == nil { $0 = error.localizedDescription } }
                group.abort()
            }
        }
        if let reason = failure.withLock({ $0 }) { throw RecorderError.incomplete(reason) }
        try group.close()
    }
}
