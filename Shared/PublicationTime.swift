import CoreMedia
import Foundation

enum PublicationTime {
    static let key = "dev.po4yka.eyelevel.publication-ns"

    static func stamp(_ sample: CMSampleBuffer, nanoseconds: UInt64) {
        CMSetAttachment(
            sample, key: key as CFString, value: NSNumber(value: nanoseconds),
            attachmentMode: kCMAttachmentMode_ShouldPropagate)
    }

    static func read(_ sample: CMSampleBuffer) -> Double? {
        guard let value = CMGetAttachment(sample, key: key as CFString, attachmentModeOut: nil) as? NSNumber
        else { return nil }
        return value.doubleValue / 1e9
    }
}

/// The extension can measure age even if a client transport removes the attachment.
struct PublicationWindow {
    private var ages: [Double] = []
    private var invalid = 0

    mutating func add(_ timestamp: CMTime, now: UInt64) -> String? {
        let age = Double(now) / 1e9 - timestamp.seconds
        if timestamp.isNumeric && age.isFinite && age >= 0 { ages.append(age * 1000) } else { invalid += 1 }
        guard ages.count + invalid == 900 else { return nil }
        defer { self = PublicationWindow() }
        guard invalid == 0 else { return "Invalid publication times: \(invalid)" }
        let sorted = ages.sorted()
        let memory = ProcessMemory.footprint.map { String($0) } ?? "unavailable"
        return String(
            format: "900 publications, age ms p50/p95/p99/max %.3f/%.3f/%.3f/%.3f, footprint bytes %@",
            sorted[449], sorted[854], sorted[890], sorted[899], memory)
    }
}
