import SwiftUI

@Observable @MainActor
final class SessionLibrary {
    private let key = "sessionLibraryRoot"
    private let preferences: UserDefaults
    private var assignments = [String: String]()

    init(preferences: UserDefaults = .standard) {
        self.preferences = preferences
    }

    private(set) var root: URL?
    private(set) var rows = [LibrarySession]()
    private(set) var loading = false
    private(set) var problem: String?
    private(set) var dashboard = DashboardData()
    private(set) var program = CollectionProgram()
    private(set) var tasks = [CollectionTask]()
    private(set) var programError: String?
    var selection: URL?
    var filter = LibrarySession.Filter()
    @ObservationIgnored private var task: Task<Void, Never>?

    func restore() {
        if root == nil, let path = preferences.string(forKey: key) {
            refresh(URL(fileURLWithPath: path))
        }
    }

    func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = AppText.text(
            "Choose a data folder or an SD card. Eyelevel creates Eyelevel/data on the card.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            refresh(try RecordingLimits.dataFolder(url))
        } catch {
            task?.cancel()
            loading = false
            problem = error.localizedDescription
        }
    }

    func close() {
        task?.cancel()
        preferences.removeObject(forKey: key)
        root = nil
        assignments = [:]
        dashboard = DashboardData()
        program = CollectionProgram()
        tasks = []
        programError = nil
        selection = nil
        problem = nil
        loading = false
        rows = []
        filter = .init()
    }

    func recordCheck(_ item: SessionDetail, failure: String?) {
        guard let index = rows.firstIndex(where: { $0.id == item.folder }) else { return }
        rows[index] = item.row
        rows[index].verified = failure == nil
        rows[index].verificationFailure = failure
        if failure != nil { rows[index].status = .invalid }
        updateTasks()
    }

    private func updateTasks() {
        defer { dashboard = DashboardData(rows: rows, tasks: tasks) }
        do { tasks = try program.tasks(rows) } catch {
            tasks = []
            programError = error.localizedDescription
        }
    }

    func saveProgram(_ value: CollectionProgram) throws {
        guard let root, !loading, problem == nil, programError == nil else {
            throw LocalFailure("Reload the local folder before editing.")
        }
        try value.save(root, replacing: program)
        program = value
        updateTasks()
    }

    @discardableResult func refresh(_ url: URL) -> Task<Void, Never> {
        task?.cancel()
        loading = true
        problem = nil
        let refresh = Task {
            let work = Task.detached(priority: .utility) {
                let items = try LibrarySession.scan(url)
                let plan = Result { (try CollectionProgram.load(url), try GuidedCatalog.assignments(url)) }
                return (items, plan)
            }
            let result = await withTaskCancellationHandler {
                await work.result
            } onCancel: {
                work.cancel()
            }
            guard !Task.isCancelled else { return }
            loading = false
            switch result {
            case .success(let (items, plan)):
                if root != url { filter = .init() }
                apply(items, root: url, plan: plan)
            case .failure(let error):
                problem = AppText.format("Could not refresh %@.", url.path) + " " + error.localizedDescription
            }
        }
        task = refresh
        return refresh
    }

    private func apply(
        _ items: [LibrarySession], root url: URL, plan: Result<(CollectionProgram, [String: String]), Error>
    ) {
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
        self.root = url
        programError = nil
        do {
            (program, assignments) = try plan.get()
            updateTasks()
        } catch {
            assignments = [:]
            program = CollectionProgram()
            tasks = []
            dashboard = DashboardData(rows: rows)
            programError = error.localizedDescription
        }
        preferences.set(url.path, forKey: key)
    }
}

extension SessionLibrary {
    var todaySplit: String? {
        assignments[GuidedCatalog.today]
    }

    var plannedSplit: String? {
        todaySplit ?? tasks.first { $0.day == GuidedCatalog.today && !$0.remaining.isEmpty }?.profile.split
    }

    var planSummary: String {
        let dates = tasks.compactMap { $0.remaining.isEmpty ? nil : $0.day }.filter { $0 > GuidedCatalog.today }
        if let first = dates.min() { return AppText.format("Next planned date · %@", first) }
        return AppText.format(
            "Today's split is %@. Keep each day in one split.", AppText.text(plannedSplit ?? "unavailable"))
    }

    var nextTask: CollectionTask? {
        guard !loading, problem == nil, programError == nil else { return nil }
        return CollectionProgram.next(in: tasks, split: todaySplit)
    }
}
