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
    @Published var quitting: Set<String> = []
    @Published var message: String?
    @Published var tab: Audience { didSet { UserDefaults.standard.set(tab.rawValue, forKey: "tab"); message = nil } }
    @Published var fullAccess = false
    @Published var backups: [FoundFile] = []
    @Published var unusedApps: [FoundFile] = []
    @Published var leftovers: [FoundFile] = []

    enum FileSearch { case notStarted, looking, done }
    @Published var fileSearch = FileSearch.notStarted
    @Published var files: [FoundFile] = []
    @Published var unreadable: [String] = []
    @Published var moving = false
    let cleaner: Cleaner

    init(cleaner: Cleaner = Cleaner(), tab: Audience? = nil) {
        self.cleaner = cleaner
        self.tab = tab ?? UserDefaults.standard.string(forKey: "tab").flatMap(Audience.init) ?? .everyday
    }

    var isLow: Bool { (disk?.free ?? .max) < Self.lowSpace }
    var busy: Bool { scanning || moving || fileSearch == .looking || !clearing.isEmpty }
    func rows(_ risk: Risk) -> [Row] {
        rows.filter { $0.item.audience == tab && $0.item.risk == risk && !$0.isClean }.sorted { ($0.bytes ?? 0) > ($1.bytes ?? 0) }
    }
    var cleanNames: [String] { rows.filter { $0.isClean && $0.item.audience == tab && $0.item.risk != .viewOnly }.map(\.item.name) }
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
        let found = await inBackground { (cleaner.system.fullAccess(), cleaner.backups(), cleaner.unusedApps(), cleaner.leftovers()) }
        (fullAccess, backups, unusedApps, leftovers) = found
    }

    /// Started by the user, because macOS may ask for permission to look in these folders.
    func findFiles() async {
        guard !busy else { return }
        fileSearch = .looking
        let cleaner = cleaner
        let found = await inBackground { cleaner.userFiles() }
        (files, unreadable) = (found.files, found.unreadable)
        fileSearch = .done
    }

    func moveToTrash(_ chosen: [FoundFile]) async {
        guard !busy else { return }
        moving = true
        defer { moving = false }
        let cleaner = cleaner
        let results = await inBackground {
            chosen.map { file -> (FoundFile, String?) in
                do { try cleaner.moveToTrash(file); return (file, nil) } catch { return (file, error.localizedDescription) }
            }
        }
        let moved = results.filter { $0.1 == nil }.map(\.0), ids = Set(moved.map(\.id))
        files.removeAll { ids.contains($0.id) }
        backups.removeAll { ids.contains($0.id) }
        var parts: [String] = []
        if !moved.isEmpty {
            parts.append("Moved \(formatBytes(moved.map(\.bytes).reduce(0, +))) to the Trash. Empty the Trash to free the space.")
        }
        if let error = results.compactMap(\.1).first { parts.append("\(results.count - moved.count) not moved: \(error)") }
        message = parts.joined(separator: " ")
        if let trash = Catalog.items.first(where: { $0.id == "trash" }), let i = rows.firstIndex(where: { $0.id == "trash" }) {
            rows[i] = await Self.load(trash, cleaner)
        }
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
        // Permission was just given in System Settings, so look again.
        if !rows.isEmpty, await inBackground({ cleaner.system.fullAccess() }) != fullAccess { return await scan() }
        let found = await inBackground { items.map { ($0.id, cleaner.blockers($0)) } }
        for (id, blockers) in found {
            if let i = rows.firstIndex(where: { $0.id == id }) { rows[i].blockers = blockers }
        }
    }

    /// Same as choosing Quit in the app's own menu. Never forced.
    func quit(_ blocker: Blocker, for row: String) async {
        guard let id = blocker.bundleID else { return }
        quitting.insert(row)
        defer { quitting.remove(row) }
        NSRunningApplication.runningApplications(withBundleIdentifier: id).forEach { $0.terminate() }
        for _ in 0..<10 {
            try? await Task.sleep(for: .seconds(1))
            if NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty { break }
        }
        await refreshBlockers()
    }
}
