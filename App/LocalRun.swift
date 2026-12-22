import CoreML
import Foundation

struct LocalOptions {
    var values: [String: String] = [:]
    var bypass = false
    let verifyDelivery: Bool
    let seconds: Double
    let size: CaptureSize
    let source: String

    init(_ arguments: [String]) throws {
        var args = arguments[...]
        let keys = [
            "--source", "--output", "--measure", "--verify-delivery", "--format", "--fps", "--drop-every",
            "--stream", "--delay-ms", "--missing-color-every", "--proxies",
        ]
        while let key = args.popFirst() {
            if key == "--bypass" && !bypass {
                bypass = true
                continue
            }
            guard keys.contains(key), values[key] == nil, let value = args.popFirst(), !value.hasPrefix("--") else {
                throw LocalFailure("Unknown, duplicate or incomplete local option.")
            }
            values[key] = value
            if key == "--proxies" { values["units"] = args.popFirst() }
        }
        verifyDelivery = values["--verify-delivery"] != nil
        guard !verifyDelivery || values["--measure"] == nil,
            let duration = BenchmarkDuration.seconds(values["--verify-delivery"] ?? values["--measure"] ?? ""),
            let selected = CaptureSize(rawValue: values["--format"] ?? CaptureSize.hd.rawValue),
            let input = values["--source"], ["synthetic", "replay"].contains(input),
            (values["--output"] ?? "local") == "local"
        else { throw LocalFailure("Use --measure or --verify-delivery with seconds and a local source.") }
        seconds = duration
        size = selected
        source = input
    }

    func number(_ key: String, _ fallback: Int, _ range: ClosedRange<Int>) throws -> Int {
        guard let n = Int(values[key] ?? String(fallback)), range.contains(n) else {
            throw LocalFailure("Invalid value for \(key).")
        }
        return n
    }

    func input() throws -> any LocalFrameSource {
        if source == "replay" {
            guard let path = values["--stream"], values["--fps"] == nil, values["--drop-every"] == nil,
                values["--delay-ms"] == nil, values["--missing-color-every"] == nil
            else { throw LocalFailure("Use --stream with replay and no synthetic options.") }
            return ReplaySource(directory: try RecordingLimits.directory(path), size: size, seconds: seconds)
        }
        guard values["--stream"] == nil else { throw LocalFailure("Use --stream only with replay.") }
        return try SyntheticSource(
            size: size, seconds: seconds, fps: number("--fps", 30, 1...240),
            skipEvery: number("--drop-every", 0, 0...100000), delay: Double(number("--delay-ms", 0, 0...5000)) / 1000,
            missingColorEvery: number("--missing-color-every", 0, 0...100000))
    }
}

enum LocalRun {
    static func requested(_ arguments: [String]) -> Bool {
        arguments.contains { value in
            [
                "--source", "--output", "--verify-delivery", "--stream", "--synthetic-rig", "--verify-rig", "--fps",
                "--drop-every",
                "--delay-ms", "--missing-color-every", "--synthetic-record", "--prepare-recording-volume",
            ].contains {
                value == $0 || value.hasPrefix($0 + "=")
            }
        }
    }

    static func rig(_ arguments: [String]) throws {
        guard arguments.count == 2 else { throw LocalFailure("Supply one local session path.") }
        let directory = try RecordingLimits.directory(arguments[1])
        if arguments[0] == "--synthetic-rig" { try SyntheticRig.write(to: directory) }
        let times = try FlashDetector.analyze(directory)
        for (index, pair) in times.enumerated() {
            let result = pair.relative(to: times[0])
            print("stream \(index) offset \(result.offset) s, drift \(result.drift) s")
        }
        print("PASS stream integrity and two flash intervals")
    }

    static func run(_ arguments: [String]) -> Never {
        do {
            if arguments.first == "--prepare-recording-volume" {
                guard arguments.count == 2, arguments[1].hasPrefix("/"),
                    !arguments[1].split(separator: "/").contains("..")
                else { throw LocalFailure("Supply the absolute path of one mounted SD card.") }
                let folder = try RecordingLimits.prepareVolume(URL(fileURLWithPath: arguments[1], isDirectory: true))
                try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(folder.path) + Data([10]))
                exit(0)
            }
            if arguments.first == "--synthetic-record" {
                try SyntheticRig.record(arguments)
                exit(0)
            }
            if arguments.first == "--synthetic-rig" || arguments.first == "--verify-rig" {
                try rig(arguments)
                exit(0)
            }
            try measure(LocalOptions(arguments))
            exit(0)
        } catch {
            print("FAIL: \(error.localizedDescription)")
            exit(1)
        }
    }

    private static func measure(_ options: LocalOptions) throws {
        let source = try options.input()
        let sink = LocalSink(
            input: options.size, checkPixels: options.source == "synthetic",
            checkCrop: options.values["--proxies"] == nil || options.bypass)
        let bypass = BypassSwitch()
        bypass.set(.user, options.bypass)
        let models = try options.values["--proxies"].map { path in
            guard let unit = InferenceMeasurement.units.first(where: { $0.0 == options.values["units"] }) else {
                throw LocalFailure("Invalid proxy compute units.")
            }
            return (directory: URL(fileURLWithPath: path), units: unit.1)
        }
        let memory = MemorySampler()
        let profile = Timings()
        let pipeline = try Passthrough(
            sink: sink, bypass: bypass, size: options.size, proxies: models, profile: profile)
        print(
            "LOCAL \(options.source) input \(options.size.rawValue), units \(options.values["units"] ?? "none"), bypass \(options.bypass)"
        )
        if options.verifyDelivery { print("Delivery verification with backpressure. Not a throughput measurement.") }
        sink.start()
        let count = try pipeline.deliver(source, verifyDelivery: options.verifyDelivery)
        let result = try pipeline.drain(count)
        let output = sink.finish()
        let samples = memory.finish()
        print(
            "submitted \(count), accepted \(output.accepted), invalid \(output.invalid), gap \(output.delivery.gap) s, \(result.outcomes)"
        )
        let detail = profile.summary()
        print(TimingSummary.report(result.stages + detail.stages))
        if let minimum = output.delivery.minimum {
            print("complete 60 s windows \(output.delivery.windows), minimum deliveries \(minimum)")
        }
        try check(options, samples, output, detail)
        if let error = profile.error { throw LocalFailure(error) }
        guard output.accepted > 0, output.invalid == 0, output.accepted == count else {
            throw LocalFailure("Incomplete local delivery.")
        }
        print("PASS local delivery")
    }

    private static func check(
        _ options: LocalOptions, _ memory: MemorySampler.Samples, _ state: LocalSink.State,
        _ profile: TimingSummary
    ) throws {
        guard !options.verifyDelivery, options.source == "synthetic", options.seconds >= 60,
            try options.number("--fps", 30, 1...240) == 30, options.values["--drop-every"] == nil
        else { return }
        guard let minimum = state.delivery.minimum, minimum >= 29 * 60, state.delivery.gap <= 0.15,
            let preparation = profile.stages.first(where: { $0.name == "preparation" }), preparation.p95 <= 25,
            memory.samples > 0, memory.peak <= 2560 * 1_048_576, memory.last <= 1536 * 1_048_576
        else { throw LocalFailure("Local throughput, gap, preparation or memory limit failed.") }
        if let generator = profile.stages.first(where: { $0.name == "generator" }), generator.p95 > 12 {
            throw LocalFailure("Proxy generator exceeded the design budget.")
        }
    }
}
