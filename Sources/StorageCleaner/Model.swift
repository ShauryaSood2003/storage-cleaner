import AppKit
import StorageCore

struct Row: Identifiable {
    var item: CleanItem
    var bytes: Int64?
    var note: String?
    var blockers: [Blocker] = []
    var error: String?
    var id: String { item.id }
    /// Too small to be worth showing as something to clear.
    var isClean: Bool { note == nil && error == nil && (bytes ?? 0) < 1_000_000 }
}

/// Moves slow work off the main thread.
func inBackground<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { c in DispatchQueue.global(qos: .userInitiated).async { c.resume(returning: work()) } }
}

@MainActor final class Model: ObservableObject {
    static let lowSpace: Int64 = 25_000_000_000

    @Published var rows: [Row] = []
    @Published var disk = DiskSpace.current()
    @Published var scanning = false
    @Published var clearing: Set<String> = []
    @Published var message: String?
    let cleaner = Cleaner()

    var isLow: Bool { (disk?.free ?? .max) < Self.lowSpace }
    var busy: Bool { scanning || !clearing.isEmpty }
    func rows(_ risk: Risk) -> [Row] {
        rows.filter { $0.item.risk == risk && !$0.isClean }.sorted { ($0.bytes ?? 0) > ($1.bytes ?? 0) }
    }
    var cleanNames: [String] { rows.filter { $0.isClean && $0.item.risk != .viewOnly }.map(\.item.name) }
    /// Safe items that can be cleared right now.
    var ready: [Row] { rows(.safe).filter { $0.blockers.isEmpty && ($0.bytes ?? 0) > 0 } }

    func scan() async {
        guard !busy else { return }
        scanning = true
        defer { scanning = false; disk = DiskSpace.current() }
        let cleaner = cleaner
        var waiting = await inBackground { cleaner.items() }[...]
        var fresh: [Row] = []
        await withTaskGroup(of: Row.self) { group in
            func next() {
                guard let item = waiting.popFirst() else { return }
                group.addTask { await Self.load(item, cleaner) }
            }
            for _ in 0..<4 { next() }   // a few at a time keeps the Mac responsive
            for await row in group { fresh.append(row); next() }
        }
        rows = fresh
    }

    nonisolated static func load(_ item: CleanItem, _ cleaner: Cleaner) async -> Row {
        await inBackground {
            let m = cleaner.measure(item)
            return Row(item: item, bytes: m.bytes, note: m.note, blockers: cleaner.blockers(item))
        }
    }

    func clear(_ targets: [Row]) async {
        guard !busy else { return }
        message = nil
        clearing = Set(targets.map(\.id))
        var freed: Int64 = 0, failed = 0
        for row in targets {
            let cleaner = cleaner, item = row.item
            let error: String? = await inBackground {
                do { try cleaner.clear(item); return nil } catch { return error.localizedDescription }
            }
            var updated = await Self.load(item, cleaner)
            updated.error = error
            if error == nil { freed += max(0, (row.bytes ?? 0) - (updated.bytes ?? 0)) } else { failed += 1 }
            if let i = rows.firstIndex(where: { $0.id == row.id }) { rows[i] = updated }
            clearing.remove(row.id)
            disk = DiskSpace.current()
        }
        message = "Cleared about \(formatBytes(freed))." + (failed > 0 ? " \(failed) couldn't be cleared, see below." : "")
    }

    func refreshBlockers() async {
        guard !busy else { return }
        disk = DiskSpace.current()
        let cleaner = cleaner, items = rows.map(\.item)
        let found = await inBackground { items.map { ($0.id, cleaner.blockers($0)) } }
        for (id, blockers) in found {
            if let i = rows.firstIndex(where: { $0.id == id }) { rows[i].blockers = blockers }
        }
    }

    /// Same as choosing Quit in the app's own menu. Never forced.
    func quit(_ blocker: Blocker) async {
        guard let id = blocker.bundleID else { return }
        NSRunningApplication.runningApplications(withBundleIdentifier: id).forEach { $0.terminate() }
        for _ in 0..<10 {
            try? await Task.sleep(for: .seconds(1))
            if NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty { break }
        }
        await refreshBlockers()
    }
}
