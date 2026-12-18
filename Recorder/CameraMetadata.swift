import CryptoKit
import Foundation
import simd

/// The selector is local to this machine. Never store its raw value in the profile.
struct CameraModeKey: Codable, Equatable, Sendable {
    let cameraKey: String
    let configuration: String
    let width: Int
    let height: Int
    let pixelFormat: UInt32
    let effects: [String: Bool]
    let zoom: String
    var activeFormat: ActiveCameraFormat?

    func matchesLens(_ other: Self) -> Bool {
        cameraKey == other.cameraKey && configuration == other.configuration
            && width == other.width && height == other.height && pixelFormat == other.pixelFormat
            && zoom == other.zoom && activeFormat == other.activeFormat
            && Self.lensEffects(effects) == Self.lensEffects(other.effects)
    }

    static func lensEffects(_ effects: [String: Bool]) -> [String: Bool] {
        effects.filter { $0.key != "edgeLight" }
    }

    static func key(_ selector: String) -> String {
        SHA256.hash(data: Data(selector.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

struct RecordingContext {
    let selector: String
    var configuration: String
    var hostClock: Bool
    let started: String
    let seconds: Double
    var plannedTargets: Int?
    var screenCornersMM: [Double]?
    var remainingSeconds: Int?
    var position: String?
    var placement: CameraPlacement?
    var collectionID: UUID?
    var lighting: String?
    var distanceMM: Double?
    var zoom = "unknown"
    var profile: String?
    var audio: [RecordingAudio]?
    var screen: ScreenTrack?
    var synthetic = false
    var activeFormat: ActiveCameraFormat?

    func checkSelection() throws {
        if let profile {
            let value = try JSONDecoder().decode(LensProfile.self, from: Data(profile.utf8))
            guard value.mode.cameraKey == CameraModeKey.key(selector), value.mode.zoom == zoom else {
                throw RecorderError.file("device or zoom mismatch")
            }
            try LensProfile.check(profile, mode: value.mode)
        }
    }

    mutating func configure(_ arguments: [String]) throws {
        func option(_ flag: String, limit: Int = 128) throws -> String? {
            guard let index = arguments.firstIndex(of: flag) else { return nil }
            guard arguments.lastIndex(of: flag) == index, let value = arguments.dropFirst(index + 1).first,
                !value.hasPrefix("--"), !value.isEmpty, value.utf8.count <= limit
            else { throw RecorderError.file("invalid \(flag)") }
            return value
        }
        position = try option("--camera-position")
        if let value = try option("--camera-placement", limit: 256) {
            guard let pose = CameraPlacement(argument: value), pose.valid(for: position) else {
                throw RecorderError.file("Invalid camera placement. Check the label, offsets and angles.")
            }
            placement = pose
        }
        if let key = try option("--collection-id") {
            guard let id = UUID(uuidString: key), plannedTargets != nil else {
                throw RecorderError.file("Invalid collection identifier.")
            }
            collectionID = id
        }
        lighting = try option("--lighting")
        zoom = try option("--zoom-setting") ?? zoom
        if let value = try option("--distance-mm") {
            guard let mm = Double(value), mm.isFinite, mm > 0 else { throw RecorderError.file("invalid distance") }
            distanceMM = mm
        }
        if let value = try option("--screen-corners-mm") {
            let parts = value.split(separator: ",", omittingEmptySubsequences: false)
            let numbers = parts.compactMap { Double($0) }
            guard plannedTargets != nil, parts.count == 9 else {
                throw RecorderError.file("expected three display corners with targets")
            }
            try CameraMetadata.validateScreen(numbers)
            screenCornersMM = numbers
        }
        profile = try LensProfile.read(arguments)
        if profile != nil {
            guard zoom != "unknown" else { throw RecorderError.file("Confirm --zoom-setting.") }
            try checkSelection()
        }
    }
}

struct CameraMetadata: Codable, Sendable {
    static let file = "camera.json"
    let version: Int
    let sessionID: UUID
    let audio: [RecordingAudio]?
    let screen: ScreenTrack?
    let synthetic: Bool
    let started: String
    let os: String
    let build: String
    let mode: CameraModeKey
    let hostClock: Bool
    let requestedSeconds: Double
    let plannedTargets: Int?
    let planVersion: Int?
    let screenCornersMM: [Double]?
    let remainingSeconds: Int?
    let position: String?
    let placement: CameraPlacement?
    let collectionID: UUID?
    let lighting: String?
    let distanceMM: Double?
    let profile: String?
    let presentationFPS: Double?
    let gaps: Int
    let changes: Int
    let longestInterval: Double

    init(_ context: RecordingContext, session: UUID, first: StoredFrame, quality: RecordingQuality, count: Int) {
        version = 1
        sessionID = session
        audio = context.audio
        screen = context.screen
        synthetic = context.synthetic
        started = context.started
        os = ProcessInfo.processInfo.operatingSystemVersionString
        build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        mode = CameraModeKey(
            cameraKey: CameraModeKey.key(context.selector), configuration: context.configuration,
            width: first.planes[0].width, height: first.planes[0].height, pixelFormat: first.pixelFormat,
            effects: first.effects, zoom: context.zoom, activeFormat: context.activeFormat)
        hostClock = context.hostClock
        requestedSeconds = context.seconds
        plannedTargets = context.plannedTargets
        planVersion = plannedTargets == nil ? nil : 1
        screenCornersMM = context.screenCornersMM
        remainingSeconds = context.remainingSeconds
        position = context.position
        placement = context.placement
        collectionID = context.collectionID
        lighting = context.lighting
        distanceMM = context.distanceMM
        profile = context.profile
        presentationFPS = quality.span > 0 ? Double(count - 1) / quality.span : nil
        gaps = quality.gaps
        changes = quality.changes
        longestInterval = quality.longest
    }

    static func validateScreen(_ values: [Double]) throws {
        guard values.count == 9, values.allSatisfy(\.isFinite) else {
            throw RecorderError.file("invalid screen coordinates")
        }
        let origin = SIMD3<Double>(values[0...2])
        let right = SIMD3<Double>(values[3...5]) - origin
        let down = SIMD3<Double>(values[6...8]) - origin
        guard abs(simd_dot(simd_normalize(right), simd_normalize(down))) < 0.01 else {
            throw RecorderError.file("screen axes must be perpendicular")
        }
    }

    static func readFile(_ url: URL, limit: Int = 65536) throws -> Data {
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink == false else {
            throw RecorderError.file("invalid camera file")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let bytes = try handle.read(upToCount: limit + 1), bytes.count <= limit else {
            throw RecorderError.file("empty or oversized camera file")
        }
        return bytes
    }

    func validate(session: UUID, first: StoredFrame?, targets: Bool) throws {
        guard placement?.valid(for: position) != false, version == 1, sessionID == session, mode.cameraKey.count == 64,
            !mode.configuration.isEmpty,
            let first, first.planes[0].width == mode.width, first.planes[0].height == mode.height,
            first.pixelFormat == mode.pixelFormat, first.effects == mode.effects,
            (0...86400).contains(remainingSeconds ?? 0), Double(remainingSeconds ?? 0) <= requestedSeconds,
            targets == (plannedTargets != nil), (distanceMM ?? 1) > 0
        else { throw RecorderError.file("inconsistent camera metadata") }
        if audio != nil && !hostClock { throw RecorderError.file("Audio requires host timestamps.") }
        if let screenCornersMM { try Self.validateScreen(screenCornersMM) }
        if let format = mode.activeFormat {
            guard format.index >= 0, format.minimumSeconds > 0, format.maximumSeconds >= format.minimumSeconds else {
                throw RecorderError.file("invalid active format")
            }
        }
        if let profile {
            guard changes == 0, !synthetic else {
                throw RecorderError.file("calibration requires one stable physical mode")
            }
            try LensProfile.check(profile, mode: mode)
        }
    }
}

struct LensProfile: Decodable {
    let version: Int
    let mode: CameraModeKey
    let source: String
    let rms: Double
    let heldOutRMS: Double
    let maxRMS: Double
    let viewRMS: [Double]
    let sessionID: UUID
    let indexSHA256: String

    static func digest(_ profile: String) -> String {
        SHA256.hash(data: Data(profile.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func read(_ arguments: [String]) throws -> String? {
        let expected = arguments.firstIndex(of: "--camera-profile-sha256")
        guard let index = arguments.firstIndex(of: "--camera-profile") else {
            guard expected == nil else { throw RecorderError.file("Missing camera profile.") }
            return nil
        }
        guard arguments.lastIndex(of: "--camera-profile") == index,
            let path = arguments.dropFirst(index + 1).first
        else { throw RecorderError.file("Give one camera profile.") }
        let bytes = try CameraMetadata.readFile(RecordingLimits.directory(path))
        guard bytes.count <= 16384, let text = String(data: bytes, encoding: .utf8) else {
            throw RecorderError.file("Invalid camera profile size or encoding.")
        }
        if let expected {
            guard expected == arguments.lastIndex(of: "--camera-profile-sha256"),
                arguments.dropFirst(expected + 1).first == digest(text)
            else { throw RecorderError.file("Camera profile changed. Start preview again.") }
        }
        return text
    }

    static func check(_ profile: String, mode: CameraModeKey) throws {
        let bytes = Data(profile.utf8)
        let value = try JSONDecoder().decode(Self.self, from: bytes)
        guard value.version == 1, value.mode.matchesLens(mode), value.source == "checkerboard",
            value.maxRMS > 0, value.indexSHA256.utf8.count == 64,
            value.indexSHA256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
            (6...24).contains(value.viewRMS.count),
            (value.viewRMS + [value.rms, value.heldOutRMS]).allSatisfy({ (0...value.maxRMS).contains($0) }),
            mode.zoom != "unknown", mode.effects["centerStage"] != true
        else { throw RecorderError.file("camera calibration does not match the active mode") }
        let camera = try JSONDecoder().decode(NormalizationCamera.self, from: bytes)
        try camera.validate(width: mode.width, height: mode.height)
        for x in 0...8 {
            for y in 0...8 {
                _ = try camera.ray(ImagePoint(Double(mode.width * x) / 8, Double(mode.height * y) / 8))
            }
        }
    }
}
