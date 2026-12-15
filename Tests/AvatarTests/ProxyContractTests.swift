import CoreML
import Testing

struct ProxyContractTests {
    @Test("The proxy requires both FP16 outputs in the original shape")
    func tensors() throws {
        let state = try MLMultiArray(shape: [1, 16, 16, 32], dataType: .float16)
        let image = try MLMultiArray(shape: [1, 3, 128, 256], dataType: .float16)
        let inputs = ["generated_rgb": image, "state_out": state]
        let contract = try ProxyContract(MLDictionaryFeatureProvider(dictionary: inputs))
        #expect(contract.image === image)
        #expect(contract.state === state)
        for name in inputs.keys {
            var missing = inputs
            missing[name] = nil
            #expect(throws: ProxyContract.InvalidOutput.self) {
                try ProxyContract(MLDictionaryFeatureProvider(dictionary: missing))
            }
        }
        let invalid = [
            (
                "generated_rgb",
                MLMultiArray(shape: [1, 3, 128, 256], dataType: .float16, strides: [196608, 65536, 512, 1])
            ),
            ("state_out", MLMultiArray(shape: [1, 16, 16, 32], dataType: .float16, strides: [16384, 1024, 64, 1])),
            ("generated_rgb", try MLMultiArray(shape: [1, 3, 256, 128], dataType: .float16)),
            ("generated_rgb", try MLMultiArray(shape: image.shape, dataType: .float32)),
            ("state_out", try MLMultiArray(shape: [1, 16, 32, 16], dataType: .float16)),
            ("state_out", try MLMultiArray(shape: state.shape, dataType: .float32)),
        ]
        for (name, tensor) in invalid {
            var wrong = inputs
            wrong[name] = tensor
            #expect(throws: ProxyContract.InvalidOutput.self) {
                try ProxyContract(MLDictionaryFeatureProvider(dictionary: wrong))
            }
        }
    }
}
