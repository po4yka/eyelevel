import Foundation

/// The owner stops camera callbacks before finalizing the remaining sources.
struct RecordingShutdown {
    let sink: RecordingSink
    let screen: ScreenRecorder?
    let audio: AudioRecorder?

    func abort() {
        screen?.abort()
        audio?.abort()
        sink.abort()
    }

    func finish(status: CaptureMonitor.Status?, failure: String?, log: TargetLog?, context: RecordingContext) throws {
        do {
            if let failure { throw RecorderError.incomplete(failure) }
            guard let status else { throw RecorderError.incomplete("No final camera status.") }
            sink.drain()
            if let reason = sink.failure(status) { throw RecorderError.incomplete(reason) }
            var final = context
            final.screen = try screen?.finish()
            final.audio = try audio?.finish()
            let digest = try log?.close(boundary: sink.targetBoundary) ?? StreamEnd.noTargets
            try sink.finish(status: status, failure: nil, targetsSHA256: digest, context: final)
        } catch {
            abort()
            log?.abort()
            throw error
        }
    }
}
