import Foundation

public struct Measurement: Sendable {
    public var bytes: Int64?
    public var note: String?
}

public enum CleanError: LocalizedError, Equatable {
    case blocked([String]), unsafePath(String), notAllowed, failed(String)
    public var errorDescription: String? {
        switch self {
        case .blocked(let names): return "Quit \(names.joined(separator: " and ")) first. Nothing was cleared."
        case .unsafePath(let p): return "Stopped: \(p) is not a cache folder this app may delete."
        case .notAllowed: return "This item can only be viewed."
        case .failed(let m): return m
        }
    }
}

public struct Cleaner: Sendable {
    public let system: System
    public init(system: System = .live) { self.system = system }

    // MARK: What to show

    public func items() -> [CleanItem] { Catalog.items + simulators() }

    func simulators() -> [CleanItem] {
        let r = system.run("/usr/bin/xcrun", ["simctl", "list", "devices", "--json"], 30)
        return r.status == 0 ? Self.parseSimulators(r.stdout).map(\.item) : []
    }

    struct Simulator { var item: CleanItem; var bytes: Int64; var state: String }

    static func parseSimulators(_ json: String) -> [Simulator] {
        struct Device: Decodable { var udid: String; var name: String; var state: String; var dataPathSize: Int64? }
        struct Reply: Decodable { var devices: [String: [Device]] }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: Data(json.utf8)) else { return [] }
        return reply.devices.flatMap { runtime, devices in
            devices.filter { ($0.dataPathSize ?? 0) > 100_000_000 && UUID(uuidString: $0.udid) != nil }.map { d in
                let os = runtime.components(separatedBy: "SimRuntime.").last?
                    .replacingOccurrences(of: "-", with: ".").replacingOccurrences(of: "iOS.", with: "iOS ") ?? ""
                return Simulator(item: CleanItem(
                    id: "sim-\(d.udid)", name: "\(d.name) simulator", symbol: "iphone",
                    what: "Apps and test data inside this \(os) simulator",
                    effect: "Apps, logins and test data inside this simulator are deleted for good. The simulator itself stays.",
                    risk: .careful, kind: .simulator(udid: d.udid)), bytes: d.dataPathSize ?? 0, state: d.state)
            }
        }.sorted { $0.item.name < $1.item.name }
    }

    // MARK: Which files

    /// The only places the app may ever delete from, relative to home.
    static let allowed = [".npm/_cacache", ".bun/install/cache", ".cache/uv", ".cache/puppeteer", ".gradle/caches",
                          "Library/Developer/Xcode/DerivedData", "Library/Caches/Google/Chrome",
                          "Library/Caches/BraveSoftware/Brave-Browser", "Library/Caches/org.swift.swiftpm",
                          "Library/Caches/Homebrew/downloads", "Library/Caches/ms-playwright", "Library/Caches/Cypress"]

    /// Second check right before deleting: inside an allowed folder, and no symlink anywhere on the way.
    func validate(_ path: String) throws {
        let prefix = system.home + "/"
        guard system.home.hasPrefix("/"), system.home.count > 1, path.hasPrefix(prefix) else { throw CleanError.unsafePath(path) }
        let relative = String(path.dropFirst(prefix.count))
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
              Self.allowed.contains(where: { relative == $0 || relative.hasPrefix($0 + "/") }) else { throw CleanError.unsafePath(path) }
        var current = system.home
        for part in parts {
            current += "/" + part
            let type = try? FileManager.default.attributesOfItem(atPath: current)[.type] as? FileAttributeType
            guard let type, type != .typeSymbolicLink else { throw CleanError.unsafePath(path) }
        }
    }

    func targets(_ item: CleanItem) -> [String] {
        let fm = FileManager.default
        switch item.kind {
        case .paths(let paths):
            return paths.map { system.home + "/" + $0 }.filter { fm.fileExists(atPath: $0) }
        case .subfolders(let root, let names):
            let base = system.home + "/" + root
            guard let walker = fm.enumerator(atPath: base) else { return [] }
            var found: [String] = []
            while let relative = walker.nextObject() as? String {
                guard walker.fileAttributes?[.type] as? FileAttributeType == .typeDirectory,
                      names.contains((relative as NSString).lastPathComponent) else { continue }
                found.append(base + "/" + relative)
                walker.skipDescendants()
            }
            return found
        case .look(let path):
            return [system.home + "/" + path].filter { fm.fileExists(atPath: $0) }
        default: return []
        }
    }

    // MARK: Size

    public func measure(_ item: CleanItem) -> Measurement {
        switch item.kind {
        case .paths, .subfolders, .look:
            let paths = targets(item)
            guard !paths.isEmpty else { return Measurement(bytes: 0) }
            let r = system.run("/usr/bin/du", ["-skxc"] + paths, 120)
            guard let last = r.stdout.split(separator: "\n").last,
                  let kb = Int64(last.split(whereSeparator: \.isWhitespace).first ?? "") else {
                return Measurement(bytes: nil, note: "Couldn't measure this")
            }
            return Measurement(bytes: kb * 1024)
        case .simulator(let udid):
            let r = system.run("/usr/bin/xcrun", ["simctl", "list", "devices", "--json"], 30)
            guard r.status == 0 else { return Measurement(bytes: nil, note: "Couldn't read simulators") }
            return Measurement(bytes: Self.parseSimulators(r.stdout).first { $0.item.kind == .simulator(udid: udid) }?.bytes ?? 0)
        case .dockerImages, .dockerVolumes:
            guard Self.dockerPath != nil else { return Measurement(bytes: 0) }
            let r = docker(["system", "df", "--format", "{{json .}}"], 60)
            guard r.status == 0 else { return Measurement(bytes: nil, note: "Open Docker Desktop to check this") }
            let sizes = Self.parseDocker(r.stdout)
            // Images and build cache share files, so adding them would count some twice.
            return Measurement(bytes: item.kind == .dockerVolumes ? sizes["Local Volumes"] ?? 0
                               : max(sizes["Images"] ?? 0, sizes["Build Cache"] ?? 0))
        }
    }

    static func parseDocker(_ output: String) -> [String: Int64] {
        struct Line: Decodable { var `Type`: String; var Size: String }
        var result: [String: Int64] = [:]
        for line in output.split(separator: "\n") {
            if let l = try? JSONDecoder().decode(Line.self, from: Data(line.utf8)) { result[l.Type] = parseSize(l.Size) }
        }
        return result
    }

    static func parseSize(_ text: String) -> Int64 {
        let units: [(String, Double)] = [("TB", 1e12), ("GB", 1e9), ("MB", 1e6), ("kB", 1e3), ("B", 1)]
        for (unit, scale) in units where text.hasSuffix(unit) {
            return Int64((Double(text.dropLast(unit.count)) ?? 0) * scale)
        }
        return 0
    }

    static let dockerPath = ["/usr/local/bin/docker", "/opt/homebrew/bin/docker", "/Applications/Docker.app/Contents/Resources/bin/docker"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }

    /// Always this Mac's Docker Desktop, never a remote server that may be selected in the terminal.
    func docker(_ args: [String], _ timeout: TimeInterval?) -> CommandResult {
        system.run(Self.dockerPath ?? "/usr/local/bin/docker", ["--context", "desktop-linux"] + args, timeout)
    }

    // MARK: Is it in use?

    public func blockers(_ item: CleanItem) -> [Blocker] {
        guard item.risk != .viewOnly else { return [] }
        if case .simulator(let udid) = item.kind {
            let r = system.run("/usr/bin/xcrun", ["simctl", "list", "devices", "--json"], 30)
            let state = Self.parseSimulators(r.stdout).first { $0.item.kind == .simulator(udid: udid) }?.state
            return state == nil || state == "Shutdown" ? [] : [Blocker("the Simulator", "", bundleID: "com.apple.iphonesimulator")]
        }
        if item.kind == .dockerImages { return [] }

        let r = system.run("/bin/ps", ["-axww", "-o", "command="], 15)
        let processes = r.stdout.split(separator: "\n").map(String.init)
            .filter { !$0.hasPrefix("/usr/bin/du ") && !$0.hasPrefix("/bin/rm ") }
        guard r.status == 0, !processes.isEmpty else { return [Blocker("other apps (couldn't check what is running)", "")] }

        var found = item.blockers.filter { b in processes.contains { $0.range(of: b.pattern, options: .regularExpression) != nil } }
        let roots: [String]
        switch item.kind {
        case .paths(let p): roots = p
        case .subfolders(let root, _): roots = [root]
        default: roots = []
        }
        if found.isEmpty, roots.contains(where: { root in processes.contains { $0.contains(system.home + "/" + root + "/") } }) {
            found.append(Blocker("the program using this folder", ""))
        }
        return found
    }

    // MARK: Clear

    public func clear(_ item: CleanItem) throws {
        guard item.risk != .viewOnly else { throw CleanError.notAllowed }
        let blocking = blockers(item)
        guard blocking.isEmpty else { throw CleanError.blocked(blocking.map(\.label)) }

        switch item.kind {
        case .paths, .subfolders:
            let paths = targets(item)
            try paths.forEach(validate)   // check all of them before touching any
            for path in paths {
                let r = system.run("/bin/rm", ["-rf", "--", path], nil)
                guard r.status == 0 else { throw CleanError.failed("Some files couldn't be deleted. \(firstLine(r.stderr))") }
            }
        case .dockerImages:
            for args in [["image", "prune", "-a", "-f"], ["builder", "prune", "-a", "-f"]] {
                let r = docker(args, nil)
                guard r.status == 0 else { throw CleanError.failed("Docker reported a problem. \(firstLine(r.stderr))") }
            }
        case .simulator(let udid):
            let r = system.run("/usr/bin/xcrun", ["simctl", "erase", udid], 120)
            guard r.status == 0 else { throw CleanError.failed("The simulator couldn't be erased. \(firstLine(r.stderr))") }
        case .dockerVolumes, .look:
            throw CleanError.notAllowed
        }
    }

    private func firstLine(_ s: String) -> String { s.split(separator: "\n").first.map(String.init) ?? "" }
}
