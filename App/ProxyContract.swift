import CoreML
import Foundation

/// Validate both outputs before the host copies any pixels or changes the state.
struct ProxyContract {
    let image: MLMultiArray
    let state: MLMultiArray

    struct InvalidOutput: LocalizedError {
        let name: String
        var errorDescription: String? { "The proxy output \(name) is missing, nonfinite or has an invalid layout." }
    }

    private static func read(_ output: MLFeatureProvider, _ name: String, shape: [Int]) throws -> MLMultiArray {
        guard let array = output.featureValue(for: name)?.multiArrayValue,
            array.dataType == .float16, array.shape.map(\.intValue) == shape,
            array.count == shape.reduce(1, *), array.strides.count == shape.count
        else { throw InvalidOutput(name: name) }
        var stride = 1
        for index in shape.indices.reversed() {
            // A singleton axis never advances. Core ML can align its unused stride.
            guard shape[index] == 1 || array.strides[index].intValue == stride else {
                throw InvalidOutput(name: name)
            }
            stride *= shape[index]
        }
        let finite = array.withUnsafeBufferPointer(ofType: Float16.self) { values in
            values.count >= array.count && values.prefix(array.count).allSatisfy { $0.isFinite }
        }
        guard finite else { throw InvalidOutput(name: name) }
        return array
    }

    static func checkEstimator(_ output: MLFeatureProvider) throws {
        _ = try read(output, "values", shape: [1, 48])
        _ = try read(output, "occlusion_mask", shape: [1, 1, FrameRenderer.cropHeight, FrameRenderer.cropWidth])
    }

    init(_ output: MLFeatureProvider) throws {
        image = try Self.read(
            output, "generated_rgb", shape: [1, 3, FrameRenderer.cropHeight, FrameRenderer.cropWidth])
        state = try Self.read(output, "state_out", shape: [1, 16, 16, 32])
    }
}

/// Fixed values in the range of the contract. The values have no meaning.
func proxyTensor(_ shape: [Int]) throws -> MLMultiArray {
    let array = try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: .float16)
    array.withUnsafeMutableBufferPointer(ofType: Float16.self) { values, _ in
        for index in values.indices { values[index] = Float16(index % 7) / 7 - 0.5 }
    }
    return array
}
