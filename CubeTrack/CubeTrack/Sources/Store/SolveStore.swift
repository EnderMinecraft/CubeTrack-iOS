import Foundation

@MainActor
final class SolveStore: ObservableObject {
    @Published private(set) var solves: [SolveRecord] = []

    private let fileURL: URL

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        self.fileURL = docs.appendingPathComponent("cubetrack_solves.json")
        load()
    }

    func add(_ solve: SolveRecord) {
        solves.insert(solve, at: 0)
        save()
    }

    func delete(at offsets: IndexSet) {
        solves.remove(atOffsets: offsets)
        save()
    }

    func delete(id: UUID) {
        solves.removeAll { $0.id == id }
        save()
    }

    func clearAll() {
        solves.removeAll()
        save()
    }

    // MARK: - CubeTime-style Statistics

    var bestSingle: TimeInterval? {
        solves.map(\.duration).min()
    }

    var sessionMean: TimeInterval? {
        guard !solves.isEmpty else { return nil }
        return solves.map(\.duration).reduce(0, +) / Double(solves.count)
    }

    var averageTPS: Double? {
        guard !solves.isEmpty else { return nil }
        return solves.map(\.averageTPS).reduce(0, +) / Double(solves.count)
    }

    var averageMovesSaved: Double? {
        guard !solves.isEmpty else { return nil }
        let totalSaved = solves.map(\.movesSaved).reduce(0, +)
        return Double(totalSaved) / Double(solves.count)
    }

    func currentAo(_ n: Int) -> TimeInterval? {
        guard solves.count >= n else { return nil }
        let window = Array(solves.prefix(n)).map(\.duration)
        return wcaTrimmedMean(window)
    }

    func bestAo(_ n: Int) -> TimeInterval? {
        guard solves.count >= n else { return nil }
        var best: TimeInterval?
        for i in 0...(solves.count - n) {
            let window = Array(solves[i..<(i + n)]).map(\.duration)
            if let avg = wcaTrimmedMean(window) {
                best = min(best ?? avg, avg)
            }
        }
        return best
    }

    private func wcaTrimmedMean(_ values: [TimeInterval]) -> TimeInterval? {
        guard values.count >= 3 else { return nil }
        let sorted = values.sorted()
        let trimCount = max(1, Int(ceil(Double(values.count) * 0.05)))
        guard values.count > trimCount * 2 else { return nil }
        let trimmed = sorted.dropFirst(trimCount).dropLast(trimCount)
        return trimmed.reduce(0, +) / Double(trimmed.count)
    }

    // MARK: - Persistence

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([SolveRecord].self, from: data) else {
            return
        }
        self.solves = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(solves) else { return }
        try? data.write(to: fileURL, options: [.atomic])
    }
}
