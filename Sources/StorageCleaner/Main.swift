import Combine
import SwiftUI
import StorageCore

@main enum Main {
    static func main() {
        let args = CommandLine.arguments
        if args.contains("--scan") {
            printScan()
        } else if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            snapshot(to: args[i + 1])
        } else {
            StorageCleanerApp.main()
        }
    }

    /// Prints what the app would show. Deletes nothing.
    static func printScan() {
        let cleaner = Cleaner()
        for item in cleaner.items() {
            let m = cleaner.measure(item), b = cleaner.blockers(item).map(\.label)
            print("\(item.risk)\t\(m.bytes.map(formatBytes) ?? m.note ?? "?")\t\(item.name)\(b.isEmpty ? "" : "\tin use by \(b.joined(separator: ", "))")")
        }
    }

    /// Saves a picture of the window, for checking the layout. Deletes nothing.
    @MainActor static func snapshot(to path: String) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let model = Model()
        Task { @MainActor in
            await model.scan()
            let view = NSHostingView(rootView: ContentView(model: model).background(Color(nsColor: .windowBackgroundColor)))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 820), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = view
            window.layoutIfNeeded()
            try? await Task.sleep(for: .seconds(1))
            if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            exit(0)
        }
        app.run()
    }
}

struct StorageCleanerApp: App {
    @StateObject private var model = Model()

    var body: some Scene {
        Window("Storage Cleaner", id: "main") { ContentView(model: model) }
            .defaultSize(width: 680, height: 720)
        MenuBarExtra {
            MenuContent(model: model)
        } label: {
            MenuLabel(model: model)
        }
    }
}

/// Free space in the menu bar, with a warning symbol when it gets low.
struct MenuLabel: View {
    @ObservedObject var model: Model
    private let timer = Timer.publish(every: 60, on: .main, in: .common).autoconnect()
    var body: some View {
        HStack {
            Image(systemName: model.isLow ? "exclamationmark.triangle.fill" : "internaldrive")
            if let disk = model.disk { Text(formatBytes(disk.free)) }
        }
        .onReceive(timer) { _ in model.disk = DiskSpace.current() }
    }
}

struct MenuContent: View {
    @ObservedObject var model: Model
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        if model.isLow { Text("Storage is getting low") }
        Button("Open Storage Cleaner") {
            openWindow(id: "main")
            NSApplication.shared.activate()
            Task { await model.scan() }
        }
        Divider()
        Button("Quit") { NSApplication.shared.terminate(nil) }
    }
}
