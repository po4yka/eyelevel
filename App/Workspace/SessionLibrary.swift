import SwiftUI

@Observable @MainActor
final class SessionLibrary {
    private let key = "sessionLibraryRoot"
    private(set) var root: URL?
    private(set) var rows = [LibrarySession]()
    private(set) var loading = false
    private(set) var problem: String?
    var selection: URL?
    var filter = LibrarySession.Filter()
    @ObservationIgnored private var task: Task<Void, Never>?

    func restore() {
        if root == nil, let path = UserDefaults.standard.string(forKey: key) {
            refresh(URL(fileURLWithPath: path))
        }
    }

    func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Choose the data folder that contains gaze. Eyelevel remembers this folder on this Mac."
        if panel.runModal() == .OK, let url = panel.url { refresh(url) }
    }

    func close() {
        task?.cancel()
        UserDefaults.standard.removeObject(forKey: key)
        root = nil
        selection = nil
        problem = nil
        loading = false
        rows = []
        filter = .init()
    }

    func recordCheck(_ item: SessionDetail, failure: String?) {
        guard let index = rows.firstIndex(where: { $0.id == item.folder }) else { return }
        rows[index] = item.row
        rows[index].verificationFailure = failure
        if failure != nil { rows[index].status = .invalid }
    }

    func refresh(_ url: URL) {
        task?.cancel()
        loading = true
        problem = nil
        task = Task {
            let work = Task.detached(priority: .utility) { try LibrarySession.scan(url) }
            let result = await withTaskCancellationHandler {
                await work.result
            } onCancel: {
                work.cancel()
            }
            guard !Task.isCancelled else { return }
            loading = false
            switch result {
            case .success(let items):
                if root != url { filter = .init() }
                selection = nil
                let failed = Dictionary(
                    uniqueKeysWithValues: rows.compactMap { row in
                        row.verificationFailure.map { (row.id, $0) }
                    })
                rows = items.map { item in
                    guard let reason = failed[item.id] else { return item }
                    var row = item
                    row.verificationFailure = reason
                    row.status = .invalid
                    return row
                }
                root = url
                UserDefaults.standard.set(url.path, forKey: key)
            case .failure(let error):
                problem = "Could not refresh \(url.path). " + error.localizedDescription
            }
        }
    }
}
