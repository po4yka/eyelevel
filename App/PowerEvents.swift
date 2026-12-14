import Foundation
import IOKit
import IOKit.pwr_mgt
import os

/// Calls the handler when the system starts to sleep and when it has power again, on a queue of this object.
/// The power messages of IOKit need no run loop, so a measurement that holds the main thread gets them too.
final class PowerEvents: @unchecked Sendable {
    // The message values of IOKit/IOMessage.h. Swift does not import those macros.
    private static let canSleep: UInt32 = 0xE000_0270
    private static let willSleep: UInt32 = 0xE000_0280
    private static let hasPoweredOn: UInt32 = 0xE000_0300

    private let handler: @Sendable () -> Void
    private let queue = DispatchQueue(label: "dev.po4yka.eyelevel.power")
    private let log = Logger(subsystem: "dev.po4yka.eyelevel", category: "power")
    private var port: IONotificationPortRef?
    private var notifier: io_object_t = 0
    private var root: io_connect_t = 0

    init(handler: @escaping @Sendable () -> Void) {
        self.handler = handler
        // The owner keeps this object alive while the registration exists: the callback has a pointer to it.
        root = IORegisterForSystemPower(
            Unmanaged.passUnretained(self).toOpaque(), &port,
            { context, _, message, argument in
                guard let context else { return }
                Unmanaged<PowerEvents>.fromOpaque(context).takeUnretainedValue().received(message, argument)
            }, &notifier)
        if let port, root != 0 {
            IONotificationPortSetDispatchQueue(port, queue)
        } else {
            log.error("The registration for the power messages failed")
        }
    }

    deinit {
        guard root != 0 else { return }
        IODeregisterForSystemPower(&notifier)
        IOServiceClose(root)
        if let port { IONotificationPortDestroy(port) }
    }

    private func received(_ message: UInt32, _ argument: UnsafeMutableRawPointer?) {
        switch message {
        case Self.willSleep:
            log.notice("The system starts to sleep")
            handler()
            // Without this answer the system waits 30 s for this process.
            IOAllowPowerChange(root, Int(bitPattern: argument))
        case Self.canSleep:
            IOAllowPowerChange(root, Int(bitPattern: argument))
        case Self.hasPoweredOn:
            log.notice("The system has power again")
            handler()
        default: break
        }
    }
}
