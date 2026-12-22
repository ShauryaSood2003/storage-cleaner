import AppKit
import CoreServices

/// A personal file, backup or app the user may want to look at. Nothing here is ever deleted
/// directly: files and backups can go to the Trash, apps and leftovers are only shown.
public struct FoundFile: Sendable, Identifiable, Hashable {
    public enum Group: Sendable, CaseIterable { case installer, large, backup, app, leftover }
    public let path: String
    public let name: String
    public let bytes: Int64
    public let lastOpened: Date?
    public let added: Date?
    public let modified: Date?
    public let group: Group
    public let inICloud: Bool
    public var id: String { path }
    public var canTrash: Bool { group == .installer || group == .large || group == .backup }
    public var lastActivity: Date? { [lastOpened, added, modified].compactMap { $0 }.max() }

    public init(path: String, name: String, bytes: Int64, lastOpened: Date? = nil, added: Date? = nil,
                modified: Date? = nil, group: Group, inICloud: Bool = false) {
        self.path = path; self.name = name; self.bytes = bytes; self.lastOpened = lastOpened
        self.added = added; self.modified = modified; self.group = group; self.inICloud = inICloud
    }
}

extension Cleaner {
    static let userFolders = ["Downloads", "Desktop", "Documents", "Movies", "Music", "Pictures"]
    /// Libraries that belong to an app. Removing files from them breaks the app's library.
    static let appLibraries = ["Music/Music", "Music/iTunes", "Movies/TV"]
    static let backupFolder = "Library/Application Support/MobileSync/Backup"
    static let day: TimeInterval = 86_400

    // MARK: Files

    /// Old installers in Downloads, and big files in the user's own folders.
    public func userFiles(minimum: Int64 = 100_000_000) -> (files: [FoundFile], unreadable: [String]) {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .totalFileAllocatedSizeKey, .contentModificationDateKey,
                                         .addedToDirectoryDateKey, .isUbiquitousItemKey]
        var files: [FoundFile] = [], unreadable: [String] = []
        for folder in Self.userFolders {
            let root = system.home + "/" + folder
            guard fm.fileExists(atPath: root), (try? plainPath(root)) != nil else { continue }
            guard (try? fm.contentsOfDirectory(atPath: root)) != nil,
                  let walker = fm.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: Array(keys),
                                             options: [.skipsHiddenFiles, .skipsPackageDescendants]) else {
                unreadable.append(folder); continue
            }
            for case let url as URL in walker {
                guard let v = try? url.resourceValues(forKeys: keys) else { continue }
                // Built from the starting folder, because macOS may spell the same place differently (/var, /private/var).
                let path = ([root] + url.pathComponents.suffix(walker.level)).joined(separator: "/")
                if v.isDirectory == true {
                    if url.lastPathComponent == "node_modules" || url.pathExtension == "photoslibrary"
                        || Self.appLibraries.contains(where: { path == system.home + "/" + $0 }) { walker.skipDescendants() }
                    continue
                }
                // Allocated size is zero for files that only live in iCloud, so those are left out.
                guard v.isRegularFile == true, let size = v.totalFileAllocatedSize.map(Int64.init) else { continue }
                let installer = folder == "Downloads" && ["dmg", "pkg"].contains(url.pathExtension.lowercased())
                guard size >= (installer ? 1_000_000 : minimum) else { continue }
                files.append(FoundFile(path: path, name: url.lastPathComponent, bytes: size, lastOpened: Self.lastOpened(path),
                                       added: v.addedToDirectoryDate, modified: v.contentModificationDate,
                                       group: installer ? .installer : .large, inICloud: v.isUbiquitousItem == true))
            }
        }
        return (files.sorted { $0.bytes > $1.bytes }, unreadable)
    }

    /// iPhone and iPad backups made on this Mac.
    public func backups() -> [FoundFile] {
        guard system.fullAccess() else { return [] }
        let root = system.home + "/" + Self.backupFolder
        let paths = ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []).map { root + "/" + $0 }
            .filter { FileManager.default.fileExists(atPath: $0 + "/Info.plist") }
        let sizes = sizes(paths)
        return paths.map { path in
            let info = NSDictionary(contentsOfFile: path + "/Info.plist")
            return FoundFile(path: path, name: "Backup of \(info?["Device Name"] as? String ?? "a device")", bytes: sizes[path] ?? 0,
                             modified: info?["Last Backup Date"] as? Date, group: .backup)
        }.sorted { $0.bytes > $1.bytes }
    }

    // MARK: Apps

    private func installedApps() -> [String] {
        let fm = FileManager.default
        return system.appFolders.flatMap { folder -> [String] in
            ((try? fm.contentsOfDirectory(atPath: folder)) ?? []).flatMap { name -> [String] in
                let path = folder + "/" + name
                if name.hasSuffix(".app") { return [path] }
                return ((try? fm.contentsOfDirectory(atPath: path)) ?? []).filter { $0.hasSuffix(".app") }.map { path + "/" + $0 }
            }
        }
    }

    /// Apps that are not open and have not been opened in the last six months (or were never opened and are that old).
    public func unusedApps(now: Date = Date()) -> [FoundFile] {
        let processes = system.run("/bin/ps", ["-axww", "-o", "command="], 15).stdout
        let candidates = installedApps().compactMap { path -> FoundFile? in
            guard !processes.contains(path + "/"), Bundle(path: path)?.bundleIdentifier != "com.apple.Safari",
                  (try? FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType) == .typeDirectory else { return nil }
            let added = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.addedToDirectoryDateKey]).addedToDirectoryDate
            let app = FoundFile(path: path, name: ((path as NSString).lastPathComponent as NSString).deletingPathExtension, bytes: 0,
                                lastOpened: Self.lastOpened(path), added: added, group: .app)
            guard let last = app.lastOpened ?? app.added, now.timeIntervalSince(last) > 180 * Self.day else { return nil }
            return app
        }
        return measured(candidates).filter { $0.bytes >= 10_000_000 }
    }

    /// Folders named after an app from a maker with nothing installed any more. A guess, so only shown.
    public func leftovers(now: Date = Date()) -> [FoundFile] {
        guard system.fullAccess() else { return [] }
        func maker(_ id: String) -> String { id.lowercased().split(separator: ".").prefix(2).joined(separator: ".") }
        let makers = Set(installedApps().compactMap { Bundle(path: $0)?.bundleIdentifier }.map(maker))
        var found: [FoundFile] = []
        for parent in ["Library/Application Support", "Library/Caches"] {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: system.home + "/" + parent)) ?? [] {
                let path = system.home + "/" + parent + "/" + name
                guard name.range(of: #"^[A-Za-z][A-Za-z0-9-]*(\.[A-Za-z0-9_-]+){2,}$"#, options: .regularExpression) != nil,
                      maker(name) != "com.apple", !makers.contains(maker(name)),
                      !Self.allowed.contains(where: { $0.hasPrefix(parent + "/" + name) }),
                      NSWorkspace.shared.urlForApplication(withBundleIdentifier: name) == nil,
                      let modified = newestChange(path), now.timeIntervalSince(modified) > 180 * Self.day else { continue }
                found.append(FoundFile(path: path, name: name, bytes: 0, modified: modified, group: .leftover))
            }
        }
        return measured(found).filter { $0.bytes >= 10_000_000 }
    }

    private func newestChange(_ folder: String) -> Date? {
        let children = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).map { folder + "/" + $0 }
        return ([folder] + children).compactMap { try? FileManager.default.attributesOfItem(atPath: $0)[.modificationDate] as? Date }.max()
    }

    // MARK: Move to Trash

    public func moveToTrash(_ file: FoundFile) throws {
        guard file.canTrash else { throw CleanError.notAllowed }
        let relative = try plainPath(file.path)
        if file.group == .backup {
            guard (relative as NSString).deletingLastPathComponent == Self.backupFolder else { throw CleanError.unsafePath(file.path) }
        } else {
            guard Self.userFolders.contains(where: { relative.hasPrefix($0 + "/") }) else { throw CleanError.unsafePath(file.path) }
            let now = try URL(fileURLWithPath: file.path).resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey])
            guard now.isRegularFile == true, now.contentModificationDate == file.modified else {
                throw CleanError.failed("\(file.name) changed since the scan. Scan again first.")
            }
        }
        try system.trash(URL(fileURLWithPath: file.path))
    }

    // MARK: Helpers

    private func measured(_ files: [FoundFile]) -> [FoundFile] {
        let sizes = sizes(files.map(\.path))
        return files.map {
            FoundFile(path: $0.path, name: $0.name, bytes: sizes[$0.path] ?? 0, lastOpened: $0.lastOpened,
                      added: $0.added, modified: $0.modified, group: $0.group)
        }.sorted { $0.bytes > $1.bytes }
    }

    private func sizes(_ paths: [String]) -> [String: Int64] {
        guard !paths.isEmpty else { return [:] }
        var result: [String: Int64] = [:]
        for line in system.run("/usr/bin/du", ["-skx"] + paths, 120).stdout.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1)
            if parts.count == 2, let kb = Int64(parts[0].trimmingCharacters(in: .whitespaces)) { result[String(parts[1])] = kb * 1024 }
        }
        return result
    }

    static func lastOpened(_ path: String) -> Date? {
        guard let item = MDItemCreate(nil, path as CFString) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }
}
