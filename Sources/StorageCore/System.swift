import Foundation

public struct CommandResult: Sendable {
    public var status: Int32
    public var stdout: String
    public var stderr: String
    public init(status: Int32, stdout: String, stderr: String = "") {
        self.status = status; self.stdout = stdout; self.stderr = stderr
    }
}

/// Everything the cleaner needs from the outside world, so tests can replace it.
public struct System: Sendable {
    public typealias Run = @Sendable (_ tool: String, _ args: [String], _ timeout: TimeInterval?) -> CommandResult
    public var home: String
    public var run: Run
    /// True when the user has given the app Full Disk Access.
    public var fullAccess: @Sendable () -> Bool
    /// Moves one file to the Trash, where it can be put back.
    public var trash: @Sendable (URL) throws -> Void
    public var appFolders: [String]

    public init(home: String, appFolders: [String] = [], run: @escaping Run,
                fullAccess: @escaping @Sendable () -> Bool, trash: @escaping @Sendable (URL) throws -> Void) {
        self.home = home; self.appFolders = appFolders; self.run = run; self.fullAccess = fullAccess; self.trash = trash
    }

    public static let live = System(
        home: NSHomeDirectory(), appFolders: ["/Applications", NSHomeDirectory() + "/Applications"], run: runCommand,
        fullAccess: { canList(["/.Trash", "/Library/Safari", "/Library/Messages"].map { NSHomeDirectory() + $0 }) },
        trash: { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) })
}

/// macOS refuses to list these folders without Full Disk Access, and does so without showing a prompt.
private func canList(_ folders: [String]) -> Bool {
    for folder in folders {
        do { _ = try FileManager.default.contentsOfDirectory(atPath: folder); return true }
        catch let error as NSError where error.code == NSFileReadNoSuchFileError { continue }
        catch { return false }
    }
    return false
}

private final class Box: @unchecked Sendable { var data = Data() }

/// Runs a tool directly (never through a shell). A nil timeout waits until it finishes.
@Sendable public func runCommand(_ tool: String, _ args: [String], _ timeout: TimeInterval?) -> CommandResult {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = args
    process.standardInput = FileHandle.nullDevice
    let out = Pipe(), err = Pipe()
    process.standardOutput = out
    process.standardError = err
    let done = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in done.signal() }
    do { try process.run() } catch {
        return CommandResult(status: -1, stdout: "", stderr: error.localizedDescription)
    }
    let outBox = Box(), errBox = Box(), readers = DispatchGroup()
    for (pipe, box) in [(out, outBox), (err, errBox)] {
        DispatchQueue.global().async(group: readers) {
            box.data = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
        }
    }
    if let timeout, done.wait(timeout: .now() + timeout) == .timedOut {
        process.terminate()
        return CommandResult(status: -2, stdout: "", stderr: "Timed out")
    } else if timeout == nil {
        done.wait()
    }
    readers.wait()
    return CommandResult(status: process.terminationStatus,
                         stdout: String(decoding: outBox.data, as: UTF8.self),
                         stderr: String(decoding: errBox.data, as: UTF8.self))
}

public struct DiskSpace: Sendable, Equatable {
    public var free: Int64
    public var total: Int64
    public init(free: Int64, total: Int64) { self.free = free; self.total = total }

    public static func current() -> DiskSpace? {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        guard let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeTotalCapacityKey]),
              let free = v.volumeAvailableCapacity, let total = v.volumeTotalCapacity else { return nil }
        return DiskSpace(free: Int64(free), total: Int64(total))
    }
}

public func formatBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}
