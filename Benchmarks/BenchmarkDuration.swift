import Foundation

enum BenchmarkDuration {
    struct EmptyWindow: LocalizedError {
        var errorDescription: String? { "No frames in the measurement window after warm-up" }
    }

    static func seconds(_ text: String) -> Double? {
        guard let seconds = Double(text), seconds.isFinite, seconds > 0, seconds <= 86_400 else { return nil }
        return seconds
    }

    static func requireSamples(_ count: Int) throws {
        guard count > 0 else { throw EmptyWindow() }
    }
}
