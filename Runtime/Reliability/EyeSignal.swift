import Foundation

/// Measurements in an eye-centered rectangle in the normalized binocular crop.
struct EyeSignal: Encodable, Sendable {
    let mean: Double
    let contrast: Double
    let detail: Double
    let dark: Double
    let bright: Double

    init?(_ plane: EyePlane, at point: ImagePoint) {
        let w = EyePlane.width
        guard (29...Double(w - 29)).contains(point.x),
            (16...Double(EyePlane.height - 16)).contains(point.y)
        else { return nil }
        let center = Int(point.y) * w + Int(point.x)
        self.init(plane.pixels, center: center, stride: w)
    }

    init?(_ patch: IrisPatch) {
        guard patch.pixels.count == 96 * 64 else { return nil }
        self.init(patch.pixels.map(Int16.init), center: 32 * 96 + 48, stride: 96)
    }

    private init?(_ pixels: [Int16], center: Int, stride w: Int) {
        var sum = 0
        var squares = 0
        var edges = 0
        var shadows = 0
        var highlights = 0
        for y in -15..<15 {
            for x in -28..<28 {
                let i = center + y * w + x
                let luma = Int(pixels[i])
                let neighbors = [pixels[i - 1], pixels[i + 1], pixels[i - w], pixels[i + w]]
                guard luma >= 0, neighbors.allSatisfy({ $0 >= 0 }) else { return nil }
                let laplacian = 4 * luma - neighbors.reduce(0) { $0 + Int($1) }
                edges += laplacian * laplacian
                sum += luma
                squares += luma * luma
                if luma <= 8 { shadows += 1 }
                if luma >= 247 { highlights += 1 }
            }
        }
        let count = 56.0 * 30
        mean = Double(sum) / count
        contrast = sqrt(max(0, Double(squares) / count - mean * mean))
        detail = sqrt(Double(edges) / count)
        dark = Double(shadows) / count
        bright = Double(highlights) / count
    }
}

struct EyeReliability: Encodable, Sendable {
    enum Issue: String, Encodable {
        case outside, dark, bright, flat, blur, exposureChange, weakIris, narrow, missing, lowSupport, irisConflict,
            clippedIris, settlingIris
    }

    let signal: EyeSignal?
    let iris: IrisReading.State?
    let quality: Double?
    var faults = [Issue]()
    var warnings = [Issue]()
    private(set) var irisValid = false

    init(signal: EyeSignal?, reading: IrisReading?, previous: EyeSignal?) {
        self.signal = signal
        iris = reading?.state
        quality = reading?.raw?.quality
        guard let signal else {
            faults.append(.outside)
            return
        }
        if signal.dark > 0.45 || signal.mean < 16 { faults.append(.dark) }
        if signal.bright > 0.45 || signal.mean > 239 { faults.append(.bright) }
        if signal.contrast < 5 { faults.append(.flat) }
        if signal.detail < 1.4 || signal.detail < 0.055 * signal.contrast { warnings.append(.blur) }
        if let previous, abs(signal.mean - previous.mean) > 42 { warnings.append(.exposureChange) }
        if let reading, [reading.raw, reading.fit].contains(where: { $0?.crossesCorner == true }) {
            warnings.append(.clippedIris)
        }
        inspectIris()
        irisValid = faults.isEmpty && warnings.isEmpty && iris == .visible
    }

    mutating func flagSettling() {
        guard iris == .visible else { return }
        warnings.append(.settlingIris)
        irisValid = false
    }

    mutating func flagConflict() {
        guard iris == .visible else { return }
        warnings.append(.irisConflict)
        irisValid = false
    }

    private mutating func inspectIris() {
        switch iris {
        case .visible:
            if (quality ?? 0) < 0.18 { warnings.append(.lowSupport) }
        case .missing: warnings.append(.missing)
        case .weak: warnings.append(.weakIris)
        case .narrow: warnings.append(.narrow)
        case .blink, nil: break
        }
    }
}

extension IrisFit {
    /// The outer contrast samples need three pixels beyond both lateral arcs.
    fileprivate var crossesCorner: Bool {
        abs(x - 47.5) + radius + 3 > 32
    }
}
