import Foundation
import SystemExtensions

/// Asks macOS to activate or deactivate the Camera Extension and reports each state as text.
final class ExtensionActivator: NSObject, OSSystemExtensionRequestDelegate, @unchecked Sendable {
    private let onStatus: @MainActor @Sendable (String) -> Void

    init(onStatus: @escaping @MainActor @Sendable (String) -> Void) {
        self.onStatus = onStatus
    }

    func activate() {
        submit(.activationRequest(forExtensionWithIdentifier: VirtualCamera.extensionBundleID, queue: .main))
    }

    func deactivate() {
        submit(.deactivationRequest(forExtensionWithIdentifier: VirtualCamera.extensionBundleID, queue: .main))
    }

    private func submit(_ request: OSSystemExtensionRequest) {
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
        report("Request sent")
    }

    private func report(_ status: String) {
        Task { @MainActor in onStatus(status) }
    }

    func request(
        _: OSSystemExtensionRequest, actionForReplacingExtension _: OSSystemExtensionProperties,
        withExtension _: OSSystemExtensionProperties
    ) -> OSSystemExtensionRequest.ReplacementAction {
        .replace
    }

    func requestNeedsUserApproval(_: OSSystemExtensionRequest) {
        report("Approve the extension in System Settings > General > Login Items & Extensions > Camera Extensions")
    }

    func request(_: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        report(result == .completed ? "Completed" : "Restart the Mac to complete")
    }

    func request(_: OSSystemExtensionRequest, didFailWithError error: Error) {
        report("Failed: \(error.localizedDescription)")
    }
}
