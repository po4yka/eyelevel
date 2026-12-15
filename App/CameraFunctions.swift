@preconcurrency import AVFoundation
import CoreAudioTypes
import CoreMediaIO

/// Reports the camera functions that the host can read, and which of them the system reports as settable. It sets no function and stores no frame.
enum CameraFunctions {
    static func run() -> Never {
        guard CameraCapture.waitForAccess() else {
            print("FAIL: the process has no camera permission")
            exit(1)
        }
        print("MEASURED \(Date().formatted(.iso8601)), camera functions")
        print(
            "system: Center Stage control mode \(AVCaptureDevice.centerStageControlMode.rawValue) "
                + "(0 user, 1 application, 2 cooperative), Center Stage enabled \(AVCaptureDevice.isCenterStageEnabled), "
                + "portrait enabled \(AVCaptureDevice.isPortraitEffectEnabled), "
                + "studio light enabled \(AVCaptureDevice.isStudioLightEnabled), "
                + "reactions enabled \(AVCaptureDevice.reactionEffectsEnabled)")
        print("AVFoundation has no zoom factor property on macOS: the SDK marks videoZoomFactor as not available.")
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        let devices = values(of: system, kCMIOHardwarePropertyDevices, as: CMIOObjectID.self)
        for camera in CameraCapture.cameras() {
            guard let device = AVCaptureDevice(uniqueID: camera.id) else { continue }
            report(device, name: camera.name, id: camera.id, among: devices)
        }
        exit(0)
    }

    private static func report(_ device: AVCaptureDevice, name: String, id: String, among devices: [CMIOObjectID]) {
        let centerStage = device.formats.filter(\.isCenterStageSupported)
        let zoom = centerStage.map {
            "\($0.videoMinZoomFactorForCenterStage)...\($0.videoMaxZoomFactorForCenterStage)"
        }
        print(
            "camera: \(name), model \(device.modelID), maker \(device.manufacturer), "
                + "transport \(CaptureFormatMeasurement.fourCC(UInt32(bitPattern: device.transportType)))")
        print(
            "  Center Stage: \(centerStage.count) of \(device.formats.count) formats support it, "
                + "active \(device.isCenterStageActive), zoom range for it \(Set(zoom).sorted())")
        print(
            "  effects active: portrait \(device.isPortraitEffectActive), studio light \(device.isStudioLightActive), "
                + "background replacement \(device.isBackgroundReplacementActive)")
        print("  display zoom multiplier \(device.displayVideoZoomFactorMultiplier)")
        guard let object = devices.first(where: { string(of: $0, kCMIODevicePropertyDeviceUID) == id })
        else {
            print("  no CoreMediaIO device has the identifier of this camera")
            return
        }
        let owned =
            values(of: object, kCMIOObjectPropertyOwnedObjects, as: CMIOObjectID.self)
            + values(of: object, kCMIODevicePropertyStreams, as: CMIOObjectID.self)
        print("  CoreMediaIO streams and control objects of the device: \(owned.count)")
        for owned in owned {
            describe(owned, indent: "    ")
        }
    }

    private static func describe(_ object: CMIOObjectID, indent: String) {
        let classID = values(of: object, kCMIOObjectPropertyClass, as: CMIOClassID.self).first ?? 0
        let name = string(of: object, kCMIOObjectPropertyName) ?? "no name"
        let parts = state(of: object)
        let text = parts.isEmpty ? "no control value" : parts.joined(separator: ", ")
        print("\(indent)'\(CaptureFormatMeasurement.fourCC(classID))' \(name): \(text)")
        for child in values(of: object, kCMIOObjectPropertyOwnedObjects, as: CMIOObjectID.self) {
            describe(child, indent: indent + "  ")
        }
    }

    /// The values of the control properties that the object has.
    private static func state(of object: CMIOObjectID) -> [String] {
        var parts: [String] = []
        if let value = values(of: object, kCMIOFeatureControlPropertyNativeValue, as: Float32.self).first {
            parts.append("value \(value) \(access(object, kCMIOFeatureControlPropertyNativeValue))")
        }
        if let range = values(of: object, kCMIOFeatureControlPropertyNativeRange, as: AudioValueRange.self).first {
            parts.append("range \(range.mMinimum)...\(range.mMaximum)")
        }
        if let isOn = values(of: object, kCMIOFeatureControlPropertyOnOff, as: UInt32.self).first {
            parts.append("\(isOn == 0 ? "off" : "on") \(access(object, kCMIOFeatureControlPropertyOnOff))")
        }
        if let isAutomatic = values(of: object, kCMIOFeatureControlPropertyAutomaticManual, as: UInt32.self).first {
            let text = isAutomatic == 0 ? "manual" : "automatic"
            parts.append("\(text) \(access(object, kCMIOFeatureControlPropertyAutomaticManual))")
        }
        let data = values(of: object, kCMIOFeatureControlPropertyNativeData, as: UInt8.self)
        if !data.isEmpty {
            let bytes = data.map { String(format: "%02x", $0) }.joined(separator: " ")
            parts.append("data \(bytes) \(access(object, kCMIOFeatureControlPropertyNativeData))")
        }
        if let value = values(of: object, kCMIOBooleanControlPropertyValue, as: UInt32.self).first {
            parts.append("boolean \(value) \(access(object, kCMIOBooleanControlPropertyValue))")
        }
        if let item = values(of: object, kCMIOSelectorControlPropertyCurrentItem, as: UInt32.self).first {
            parts.append("item \(item) \(access(object, kCMIOSelectorControlPropertyCurrentItem))")
        }
        return parts
    }

    private static func address(_ selector: Int) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(selector),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }

    /// What the system reports. The mode sets no property, so a set is not tested.
    private static func access(_ object: CMIOObjectID, _ selector: Int) -> String {
        var address = address(selector)
        var isSettable: DarwinBoolean = false
        guard CMIOObjectIsPropertySettable(object, &address, &isSettable) == 0 else { return "(access not reported)" }
        return isSettable.boolValue ? "(reported as settable)" : "(read only)"
    }

    /// The property as values of a type with no reference. An absent property gives no value.
    private static func values<T>(of object: CMIOObjectID, _ selector: Int, as _: T.Type) -> [T] {
        var address = address(selector)
        var size: UInt32 = 0
        guard CMIOObjectHasProperty(object, &address),
            CMIOObjectGetPropertyDataSize(object, &address, 0, nil, &size) == 0
        else { return [] }
        let count = Int(size) / MemoryLayout<T>.stride
        guard count > 0 else { return [] }
        return [T](unsafeUninitializedCapacity: count) { buffer, initialized in
            var used: UInt32 = 0
            let status = CMIOObjectGetPropertyData(object, &address, 0, nil, size, &used, buffer.baseAddress)
            initialized = status == 0 ? Int(used) / MemoryLayout<T>.stride : 0
        }
    }

    private static func string(of object: CMIOObjectID, _ selector: Int) -> String? {
        values(of: object, selector, as: Unmanaged<CFString>.self).first?.takeRetainedValue() as String?
    }
}
