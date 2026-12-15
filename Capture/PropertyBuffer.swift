import Foundation

/// Read a bounded array from a CoreMediaIO property. Both byte counts must describe complete elements.
enum PropertyBuffer {
    static func read<T>(
        _: T.Type, bytes: UInt32, fill: (UnsafeMutableRawPointer, inout UInt32) -> OSStatus
    ) -> [T] {
        let stride = MemoryLayout<T>.stride
        let capacity = Int(bytes)
        guard capacity > 0, capacity <= 16 * 1024 * 1024, capacity.isMultiple(of: stride) else { return [] }
        return [T](unsafeUninitializedCapacity: capacity / stride) { buffer, initialized in
            initialized = 0
            var used: UInt32 = 0
            guard let base = buffer.baseAddress, fill(UnsafeMutableRawPointer(base), &used) == 0,
                used <= bytes, Int(used).isMultiple(of: stride)
            else { return }
            initialized = Int(used) / stride
        }
    }
}
