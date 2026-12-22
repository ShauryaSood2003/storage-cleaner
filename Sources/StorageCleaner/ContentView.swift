import SwiftUI
import StorageCore

/// Kept in an object because SwiftUI's @State needs full Xcode to build, not just the command line tools.
@MainActor final class Prompt: ObservableObject {
    @Published var pending: [Row] = []
    @Published var confirming = false
}

struct ContentView: View {
    @ObservedObject var model: Model
    @StateObject private var prompt = Prompt()
    private var pending: [Row] { prompt.pending }

    var body: some View {
        VStack(spacing: 0) {
            header.padding(20)
            Picker("Show", selection: $model.tab) {
                Text("Everyday").tag(Audience.everyday)
                Text("Developer").tag(Audience.developer)
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 280).padding(.bottom, 12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if model.rows.isEmpty {
                        ProgressView("Looking for space to clear…").frame(maxWidth: .infinity).padding(.top, 80)
                    } else {
                        if model.tab == .everyday && !model.fullAccess { AccessBanner() }
                        section("Safe to clear", "These come back by themselves when needed.", .safe)
                        section("Check before clearing", "You lose something, or need to set it up again.", .careful)
                        if model.tab == .everyday { EverydayFiles(model: model) }
                        section("Only for viewing", "Your own data. This app never deletes it.", .viewOnly)
                        if model.tab == .developer && !model.cleanNames.isEmpty {
                            Text("Already clean: " + model.cleanNames.joined(separator: ", "))
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minWidth: 560, minHeight: 480)
        .alert(title, isPresented: $prompt.confirming) {
            Button("Clear", role: .destructive) { let rows = pending; Task { await model.clear(rows) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text(details) }
        .task { if model.rows.isEmpty { await model.scan() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.refreshBlockers() }
        }
    }

    private var title: String {
        pending.count == 1 ? "Clear \(pending[0].item.name)?" : "Clear \(pending.count) items?"
    }
    private var details: String {
        let size = formatBytes(pending.compactMap(\.bytes).reduce(0, +))
        if pending.count == 1 { return "Up to \(size). \(pending[0].item.effect)" }
        return "Up to \(size): \(pending.map(\.item.name).joined(separator: ", ")). These come back by themselves when needed."
    }
    private func ask(_ rows: [Row]) { prompt.pending = rows; prompt.confirming = true }

    @ViewBuilder private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                if let disk = model.disk {
                    Text("\(formatBytes(disk.free)) free").font(.largeTitle.bold())
                    Text("of \(formatBytes(disk.total))").foregroundStyle(.secondary)
                }
                Spacer()
                if model.scanning { ProgressView().controlSize(.small) }
                Button { Task { await model.scan() } } label: { Label("Scan again", systemImage: "arrow.clockwise") }
                    .disabled(model.busy)
            }
            if let disk = model.disk {
                ProgressView(value: Double(disk.total - disk.free), total: Double(disk.total))
                    .tint(model.isLow ? .red : .accentColor)
                    .accessibilityLabel("Storage used")
            }
            HStack {
                if let message = model.message {
                    Text(message)
                } else if model.isLow {
                    Label("Storage is getting low", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                }
                Spacer()
                if !model.ready.isEmpty {
                    Button("Clear all safe items (\(formatBytes(model.ready.compactMap(\.bytes).reduce(0, +))))") { ask(model.ready) }
                        .buttonStyle(.borderedProminent).disabled(model.busy)
                }
            }
        }
    }

    @ViewBuilder private func section(_ title: String, _ subtitle: String, _ risk: Risk) -> some View {
        let rows = model.rows(risk)
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                Text(subtitle).font(.callout).foregroundStyle(.secondary)
                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        if row.id != rows.first?.id { Divider() }
                        RowView(row: row, model: model) { ask([row]) }
                    }
                }
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }
}

struct RowView: View {
    let row: Row
    @ObservedObject var model: Model
    let clear: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: row.item.symbol).font(.title3).frame(width: 28).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.item.name)
                Text(row.item.what).font(.callout).foregroundStyle(.secondary)
                if let error = row.error {
                    Text(error).font(.callout).foregroundStyle(.red)
                } else if !row.blockers.isEmpty {
                    Text("In use by \(row.blockers.map(\.label).joined(separator: " and "))").font(.callout).foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 12)
            if let bytes = row.bytes {
                Text(formatBytes(bytes)).monospacedDigit()
            } else if let note = row.note {
                Text(note).font(.callout).foregroundStyle(.secondary)
            }
            action.frame(minWidth: 96, alignment: .trailing)
        }
        .padding(12)
    }

    @ViewBuilder private var action: some View {
        if model.clearing.contains(row.id) || model.quitting.contains(row.id) {
            ProgressView().controlSize(.small)
        } else if case .look(let path) = row.item.kind {
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: NSHomeDirectory() + "/" + path)])
            }
        } else if case .openApp(_, let bundleID) = row.item.kind {
            Button("Open App") {
                if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                    NSWorkspace.shared.openApplication(at: app, configuration: .init())
                }
            }
        } else if row.item.risk == .viewOnly || row.bytes == nil {
            EmptyView()
        } else if let app = row.blockers.first(where: { $0.bundleID != nil }) {
            Button("Quit \(app.label == "Google Chrome" ? "Chrome" : app.label)") {
                Task { await model.quit(app, for: row.id) }
            }
        } else {
            Button("Clear…", action: clear).disabled(model.busy || !row.blockers.isEmpty)
                .accessibilityLabel("Clear \(row.item.name)")
        }
    }
}
