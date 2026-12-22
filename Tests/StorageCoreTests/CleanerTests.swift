import XCTest
@testable import StorageCore

final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [[String]] = []
    func add(_ c: [String]) { lock.lock(); log.append(c); lock.unlock() }
    var commands: [[String]] { lock.lock(); defer { lock.unlock() }; return log }
}

/// Every test works in a throwaway home folder. Docker, simctl and ps are always faked.
final class CleanerTests: XCTestCase {
    var home = ""
    let recorder = Recorder()

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path + "/sc-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(atPath: home) }

    func cleaner(processes: String = "/sbin/launchd\n", psStatus: Int32 = 0, simulators: String = "{}") -> Cleaner {
        let recorder = recorder
        return Cleaner(system: System(home: home) { tool, args, timeout in
            recorder.add([tool] + args)
            switch tool {
            case "/bin/ps": return CommandResult(status: psStatus, stdout: processes)
            case "/usr/bin/xcrun": return CommandResult(status: 0, stdout: simulators)
            case "/usr/bin/du", "/bin/rm": return runCommand(tool, args, timeout)
            default: return CommandResult(status: 0, stdout: "")
            }
        })
    }
    func write(_ path: String, bytes: Int = 10) throws {
        let full = home + "/" + path
        try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(repeating: 1, count: bytes).write(to: URL(fileURLWithPath: full))
    }
    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: home + "/" + path) }
    func item(_ id: String) -> CleanItem { Catalog.items.first { $0.id == id }! }
    var removed: Bool { recorder.commands.contains { $0[0] == "/bin/rm" } }

    func testClearsOnlyTheCacheFolder() throws {
        try write(".npm/_cacache/content-v2/a", bytes: 200_000); try write(".npm/_npx/keep"); try write(".npmrc")
        let c = cleaner()
        XCTAssertGreaterThanOrEqual(c.measure(item("npm")).bytes ?? 0, 200_000)
        try c.clear(item("npm"))
        XCTAssertFalse(exists(".npm/_cacache")); XCTAssertTrue(exists(".npm/_npx/keep")); XCTAssertTrue(exists(".npmrc"))
        XCTAssertEqual(c.measure(item("npm")).bytes, 0)
    }

    func testChromeKeepsPersonalData() throws {
        let cache = "Library/Caches/Google/Chrome/Profile 1/", data = "Library/Application Support/Google/Chrome/Profile 1/"
        try write(cache + "Cache/Cache_Data/f"); try write(cache + "Code Cache/js/f"); try write(cache + "Other/keep")
        for f in ["Login Data", "Bookmarks", "History", "Cookies", "Cache/f"] { try write(data + f) }
        try cleaner().clear(item("chrome"))
        XCTAssertFalse(exists(cache + "Cache")); XCTAssertFalse(exists(cache + "Code Cache")); XCTAssertTrue(exists(cache + "Other/keep"))
        for f in ["Login Data", "Bookmarks", "History", "Cookies", "Cache/f"] { XCTAssertTrue(exists(data + f), f) }
    }

    func testRefusesWhileAppIsOpen() throws {
        try write("Library/Caches/Google/Chrome/Default/Cache/f")
        let c = cleaner(processes: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome\n")
        XCTAssertThrowsError(try c.clear(item("chrome"))) { XCTAssertEqual($0 as? CleanError, .blocked(["Google Chrome"])) }
        XCTAssertTrue(exists("Library/Caches/Google/Chrome/Default/Cache/f")); XCTAssertFalse(removed)
    }

    func testRefusesWhenFolderIsInUseOrProcessesUnknown() throws {
        try write(".cache/uv/archive-v0/x/bin/tool")
        XCTAssertThrowsError(try cleaner(processes: "python \(home)/.cache/uv/archive-v0/x/bin/tool\n").clear(item("uv")))
        XCTAssertThrowsError(try cleaner(processes: "", psStatus: 1).clear(item("uv")))
        XCTAssertTrue(exists(".cache/uv/archive-v0/x/bin/tool")); XCTAssertFalse(removed)
    }

    func testBlockerPatterns() {
        func blocked(_ id: String, _ process: String) -> Bool { !cleaner(processes: process + "\n").blockers(item(id)).isEmpty }
        XCTAssertTrue(blocked("npm", "npm install")); XCTAssertTrue(blocked("npm", "node /opt/homebrew/bin/npm ci"))
        XCTAssertTrue(blocked("bun", "bun install")); XCTAssertTrue(blocked("gradle", "java org.gradle.launcher.daemon.bootstrap.GradleDaemon 8"))
        XCTAssertTrue(blocked("deriveddata", "/Applications/Xcode.app/Contents/MacOS/Xcode"))
        XCTAssertTrue(blocked("deriveddata", "/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild -scheme App"))
        XCTAssertTrue(blocked("uv", "/opt/homebrew/bin/uv sync")); XCTAssertTrue(blocked("uv", "uvx ruff"))
        // Only mentioning a name or folder is not the same as running it.
        XCTAssertFalse(blocked("uv", "/bin/zsh -c ls .cache/uv x")); XCTAssertFalse(blocked("npm", "/bin/zsh -c ls /opt/npm x"))
        XCTAssertFalse(blocked("bun", "vim /tmp/bun x"))
        XCTAssertFalse(blocked("npm", "node server.js")); XCTAssertFalse(blocked("bun", "/usr/sbin/bundled"))
        XCTAssertFalse(blocked("chrome", "/Applications/Brave Browser.app/Contents/MacOS/Brave Browser"))
    }

    func testRefusesSymlinks() throws {
        try write("Documents/important")
        try FileManager.default.createDirectory(atPath: home + "/.npm", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: home + "/.npm/_cacache", withDestinationPath: home + "/Documents")
        XCTAssertThrowsError(try cleaner().clear(item("npm")))
        try FileManager.default.createSymbolicLink(atPath: home + "/.bun", withDestinationPath: home + "/Documents")
        try write("Documents/install/cache/f")
        XCTAssertThrowsError(try cleaner().clear(item("bun")))
        XCTAssertTrue(exists("Documents/important")); XCTAssertTrue(exists("Documents/install/cache/f")); XCTAssertFalse(removed)
    }

    func testRefusesPathsOutsideTheAllowedFolders() throws {
        try write("Documents/a"); try write(".npm/_cacache/x")
        for p in ["/", "/etc", home, home + "/", home + "/Documents", home + "/Library", home + "/Library/Caches",
                  home + "/.npm", home + "/.npm/_cacache/../../Documents", home + "/.npm/_cacache/", home + "x/.npm/_cacache"] {
            XCTAssertThrowsError(try cleaner().validate(p), p)
        }
        XCTAssertNoThrow(try cleaner().validate(home + "/.npm/_cacache"))
    }

    func testEveryCatalogPathIsAllowed() {
        for item in Catalog.items where item.risk != .viewOnly {
            let paths: [String]
            switch item.kind { case .paths(let p): paths = p; case .subfolders(let r, _): paths = [r]; default: paths = [] }
            for p in paths { XCTAssertTrue(Cleaner.allowed.contains { p == $0 || p.hasPrefix($0 + "/") }, p) }
        }
        XCTAssertEqual(Set(Catalog.items.map(\.id)).count, Catalog.items.count)
    }

    func testDockerNeverTouchesVolumes() throws {
        try cleaner().clear(item("docker"))
        let docker = recorder.commands.filter { $0[0].hasSuffix("docker") }
        XCTAssertEqual(docker.map { Array($0.dropFirst()) }, [["--context", "desktop-linux", "image", "prune", "-a", "-f"],
                                                             ["--context", "desktop-linux", "builder", "prune", "-a", "-f"]])
        XCTAssertFalse(recorder.commands.joined().contains { $0.contains("volume") })
    }

    func testViewOnlyItemsCannotBeCleared() throws {
        try write("superwhisper/recordings/a")
        for i in Catalog.items where i.risk == .viewOnly {
            XCTAssertThrowsError(try cleaner().clear(i)) { XCTAssertEqual($0 as? CleanError, .notAllowed) }
        }
        XCTAssertTrue(exists("superwhisper/recordings/a")); XCTAssertTrue(recorder.commands.isEmpty)
    }

    func testDockerSizes() {
        let sizes = Cleaner.parseDocker(#"{"Size":"14.82GB","Type":"Images"}"# + "\n" + #"{"Size":"3.223GB","Type":"Local Volumes"}"#)
        XCTAssertEqual(sizes, ["Images": 14_820_000_000, "Local Volumes": 3_223_000_000])
        XCTAssertEqual(Cleaner.parseSize("1.5kB"), 1500); XCTAssertEqual(Cleaner.parseSize("0B"), 0)
    }

    func testSimulators() throws {
        let id = "7AA3AA88-8499-412C-ABD5-096F11D3C5A0"
        func json(_ state: String) -> String {
            #"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-0":[{"udid":"\#(id)","name":"iPhone 18 Pro","state":"\#(state)","dataPathSize":11373314048},{"udid":"9324C45F-52FE-4643-A31D-6A0831582FE3","name":"Small","state":"Shutdown","dataPathSize":18337792}]}}"#
        }
        let sims = Cleaner.parseSimulators(json("Shutdown"))
        XCTAssertEqual(sims.map(\.item.name), ["iPhone 18 Pro simulator"])
        XCTAssertTrue(sims[0].item.what.contains("iOS 27.0"))
        XCTAssertThrowsError(try cleaner(simulators: json("Booted")).clear(sims[0].item))
        XCTAssertFalse(recorder.commands.contains { $0.contains("erase") })
        try cleaner(simulators: json("Shutdown")).clear(sims[0].item)
        XCTAssertEqual(recorder.commands.last, ["/usr/bin/xcrun", "simctl", "erase", id])
    }
}
