import SwiftUI
import StorageCore

/// Saves a picture of the window. Deletes nothing.
/// `StorageCleaner --snapshot out.png [developer] [--sample]`, where --sample uses made-up data for the README.
@MainActor enum Snapshot {
    static func save(to path: String, tab: Audience, sample: Bool) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        if sample { app.appearance = NSAppearance(named: .aqua) }
        let model = Model(tab: tab)
        Task { @MainActor in
            if sample { fill(model) } else { await model.scan() }
            let height: CGFloat = !sample ? 820 : tab == .everyday ? 1142 : 722
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: height),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = "Storage Cleaner"
            window.contentView = NSHostingView(rootView: ContentView(model: model).background(Color(nsColor: .windowBackgroundColor)))
            window.layoutIfNeeded()
            try? await Task.sleep(for: .seconds(1))
            // The frame view includes the title bar. Drawn at double size so it stays sharp.
            if let view = window.contentView?.superview,
               let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width) * 2, pixelsHigh: Int(view.bounds.height) * 2,
                                          bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                          colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) {
                rep.size = view.bounds.size
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            exit(0)
        }
        app.run()
    }

    private static func fill(_ model: Model) {
        let sizes: [String: Double] = ["chrome": 6.8, "safari": 2.1, "spotify": 3.4, "slack": 1.2, "trash": 8.6, "photos": 41.3, "messages": 12.7,
                                       "npm": 12.4, "deriveddata": 6.1, "bun": 4.6, "gradle": 2.2, "docker": 14.8, "testbrowsers": 1.4, "volumes": 3.2]
        model.rows = Catalog.items.map { item in
            Row(item: item, bytes: Int64((sizes[item.id] ?? 0) * 1e9), blockers: item.id == "chrome" ? item.blockers : [])
        }
        model.rows.append(Row(item: CleanItem(id: "sim", name: "iPhone simulator", symbol: "iphone", what: "Apps and test data inside this simulator",
                                              effect: "", risk: .careful, kind: .simulator(udid: "")), bytes: 11_400_000_000))
        func file(_ path: String, _ gb: Double, _ days: Double, _ group: FoundFile.Group) -> FoundFile {
            FoundFile(path: NSHomeDirectory() + "/" + path, name: (path as NSString).lastPathComponent, bytes: Int64(gb * 1e9),
                      lastOpened: Date().addingTimeInterval(-days * 86_400), group: group)
        }
        model.files = [file("Downloads/Photo Editor.dmg", 1.3, 210, .installer), file("Downloads/Video Player.pkg", 0.4, 340, .installer),
                       file("Movies/Birthday party.mov", 9.2, 400, .large), file("Desktop/Screen Recording.mov", 3.7, 150, .large)]
        model.fileSearch = .done
        model.fullAccess = true
        model.disk = DiskSpace(free: 21_400_000_000, total: 494_380_000_000)
    }
}
