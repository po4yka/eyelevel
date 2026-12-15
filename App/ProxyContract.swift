import CoreML
import Foundation

/// Validate both outputs before the host copies any pixels or changes the state.
struct ProxyContract {
    let image: MLMultiArray
    let state: MLMultiArray

    struct InvalidOutput: LocalizedError {
        let name: String
        var errorDescription: String? { "The proxy output \(name) is missing or has an invalid tensor layout." }
    }

    init(_ output: MLFeatureProvider) throws {
        func read(_ name: String, shape: [Int]) throws -> MLMultiArray {
            guard let array = output.featureValue(for: name)?.multiArrayValue,
                array.dataType == .float16, array.shape.map(\.intValue) == shape,
                array.count == shape.reduce(1, *), array.strides.count == shape.count
            else { throw InvalidOutput(name: name) }
            var stride = 1
            for index in shape.indices.reversed() {
                guard array.strides[index].intValue == stride else { throw InvalidOutput(name: name) }
                stride *= shape[index]
            }
            return array
        }
        image = try read("generated_rgb", shape: [1, 3, FrameRenderer.cropHeight, FrameRenderer.cropWidth])
        state = try read("state_out", shape: [1, 16, 16, 32])
    }
}
