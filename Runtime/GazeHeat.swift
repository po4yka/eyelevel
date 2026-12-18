import CoreGraphics
import Foundation

/// A Gaussian with unit peak gives the time near each location in seconds.
struct GazeHeat: Sendable {
    let width, height: Int
    let values: [Double]
    let peak: Double

    init(_ trace: GazeTrace, aspect: Double, radius: Double) {
        let width = max(1, Int((192 * min(1, aspect)).rounded()))
        let height = max(1, Int((192 * min(1, 1 / aspect)).rounded()))
        self.width = width
        self.height = height
        var bins = [Double](repeating: 0, count: width * height)
        for vertex in trace.vertices where vertex.seconds > 0 {
            let x = min(width - 1, Int(vertex.point.x * Double(width)))
            let y = min(height - 1, Int(vertex.point.y * Double(height)))
            bins[y * width + x] += vertex.seconds
        }
        let sigma = max(1, min(12, radius * hypot(Double(width), Double(height))))
        let reach = Int(ceil(3 * sigma))
        let kernel = (0...reach).map { exp(-Double($0 * $0) / (2 * sigma * sigma)) }
        let horizontal = Self.blur(bins, length: width, stride: 1, kernel: kernel)
        values = Self.blur(horizontal, length: height, stride: width, kernel: kernel)
        peak = values.max() ?? 0
    }

    private static func blur(_ source: [Double], length: Int, stride: Int, kernel: [Double]) -> [Double] {
        var result = source
        for index in source.indices where source[index] > 0 {
            let coordinate = (index / stride) % length
            for offset in 1..<kernel.count {
                let contribution = source[index] * kernel[offset]
                if coordinate >= offset { result[index - offset * stride] += contribution }
                if coordinate + offset < length { result[index + offset * stride] += contribution }
            }
        }
        return result
    }

    static let palette: [SIMD3<Double>] = [
        [13, 23, 42], [35, 65, 153], [10, 175, 199], [64, 218, 157], [255, 214, 80], [255, 88, 57],
    ]

    func image(transparent: Bool = false) -> CGImage? {
        guard peak > 0 else { return nil }
        let colors = Self.palette
        var pixels = [UInt8]()
        pixels.reserveCapacity(values.count * 4)
        for value in values {
            let level = value / peak * Double(colors.count - 1)
            let i = min(Int(level), colors.count - 2)
            let color = colors[i] + (colors[i + 1] - colors[i]) * (level - Double(i))
            pixels.append(UInt8(clamping: Int(color.x)))
            pixels.append(UInt8(clamping: Int(color.y)))
            pixels.append(UInt8(clamping: Int(color.z)))
            pixels.append(transparent ? UInt8((value / peak).squareRoot() * 255) : 255)
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: (transparent ? CGImageAlphaInfo.last : .noneSkipLast).rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
