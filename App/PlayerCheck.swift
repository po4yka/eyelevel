import Foundation

enum PlayerCheck {
    static func run(_ arguments: [String]) -> Never {
        Task {
            do {
                var paths = arguments[...]
                var proxies: URL?
                if paths.first == "--proxies", paths.count >= 2 {
                    paths.removeFirst()
                    proxies = URL(fileURLWithPath: paths.removeFirst())
                }
                guard !paths.isEmpty else { throw LocalFailure("Supply a movie or a stream directory.") }
                for path in paths { try await check(URL(fileURLWithPath: path), proxies: proxies) }
                exit(0)
            } catch {
                print("FAIL: \(error.localizedDescription)")
                exit(1)
            }
        }
        dispatchMain()
    }

    private static func check(_ url: URL, proxies: URL?) async throws {
        let engine = PlayerEngine()
        let timeline = try await engine.open(url)
        let count = timeline.times.count
        var positions = [0, min(1, count - 1), count / 2, count - 1, 0]
        if let gap = timeline.gaps.min(), gap > 0, gap < count { positions += [gap - 1, gap] }
        for index in positions {
            let result = try await engine.frame(index, mode: proxies == nil ? .compare : .proxy, proxies: proxies)
            guard result.index == index, result.output?.width == VirtualCamera.width,
                result.output?.height == VirtualCamera.height
            else { throw LocalFailure("Invalid player output.") }
        }
        let vision = try await engine.frame(0, mode: .vision)
        print(
            "PASS frames=\(count) labels=\(timeline.labels.count) blinks=\(timeline.blinks.count) eyes=\(vision.eyes.count)"
        )
    }
}
