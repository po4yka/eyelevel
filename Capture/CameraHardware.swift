import CoreMediaIO
import Foundation

enum CameraHardware {
    static func device(uid: String) -> CMIODeviceID? {
        objects(of: CMIOObjectID(kCMIOObjectSystemObject), kCMIOHardwarePropertyDevices)
            .first { string(of: $0, kCMIODevicePropertyDeviceUID) == uid }
    }

    static func stream(of device: CMIODeviceID, input: Bool) -> CMIOStreamID? {
        objects(of: device, kCMIODevicePropertyStreams)
            .first { number(of: $0, kCMIOStreamPropertyDirection) == (input ? 1 : 0) }
    }

    private static func address(_ selector: Int) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(selector),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
    }

    private static func objects(of object: CMIOObjectID, _ selector: Int) -> [CMIOObjectID] {
        var address = address(selector)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        return PropertyBuffer.read(CMIOObjectID.self, bytes: size) { buffer, used in
            CMIOObjectGetPropertyData(object, &address, 0, nil, size, &used, buffer)
        }
    }

    private static func number(of object: CMIOObjectID, _ selector: Int) -> UInt32? {
        var address = address(selector)
        var value: UInt32 = 0
        var used: UInt32 = 0
        guard
            CMIOObjectGetPropertyData(object, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &value)
                == noErr, used == MemoryLayout<UInt32>.size
        else { return nil }
        return value
    }

    private static func string(of object: CMIOObjectID, _ selector: Int) -> String? {
        var address = address(selector)
        var value: Unmanaged<CFString>?
        var used: UInt32 = 0
        let status = withUnsafeMutablePointer(to: &value) {
            CMIOObjectGetPropertyData(
                object, &address, 0, nil, UInt32(MemoryLayout<Unmanaged<CFString>?>.size), &used, $0)
        }
        guard status == noErr, used == MemoryLayout<Unmanaged<CFString>?>.size, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}
