import SwiftUI
import StorageCore

/// Explains the one permission the app needs, and what stays hidden without it.
struct AccessBanner: View {
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "lock").font(.title3).foregroundStyle(.secondary).frame(width: 28)
            VStack(alignment: .leading, spacing: 4) {
                Text("Some places are hidden").font(.headline)
                Text("To see the Trash, iPhone backups, Photos, Messages, Mail and the Safari, Slack and Teams caches, turn on Storage Cleaner under Full Disk Access. Then come back here.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button("Open Settings") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
    }
}

@MainActor final class FileChoice: ObservableObject {
    @Published var chosen: Set<String> = []
    @Published var confirming = false
    @Published var onlyOld = true
}

/// Personal files the user picks one by one, plus apps and leftovers that are only shown.
struct EverydayFiles: View {
    @ObservedObject var model: Model
    @StateObject private var ui = FileChoice()
    private let limit = 30

    private var installers: [FoundFile] { model.files.filter { $0.group == .installer } }
    private var large: [FoundFile] {
        model.files.filter { $0.group == .large && (!ui.onlyOld || Date().timeIntervalSince($0.lastActivity ?? .distantPast) > 90 * 86_400) }
    }
    /// Only what is visible right now, so a hidden file can never be moved by accident.
    private var selected: [FoundFile] {
        (Array(installers.prefix(limit)) + Array(large.prefix(limit)) + Array(model.backups.prefix(limit))).filter { ui.chosen.contains($0.id) }
    }
    private var hasLarge: Bool { model.files.contains { $0.group == .large } }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Your files").font(.headline)
                Text("Pick what you don't need. It goes to the Trash, so you can put it back.").font(.callout).foregroundStyle(.secondary)
                search
                if !selected.isEmpty || model.moving {
                    HStack {
                        Text("\(selected.count) selected, \(formatBytes(selected.map(\.bytes).reduce(0, +)))")
                        Spacer()
                        if model.moving { ProgressView().controlSize(.small) }
                        Button("Move to Trash…") { ui.confirming = true }.disabled(model.busy)
                    }
                }
            }
            if !installers.isEmpty { list("Installers in Downloads", "Usually not needed once the app is installed.", installers) }
            if hasLarge {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Only show large files not used in 3 months", isOn: $ui.onlyOld)
                    if large.isEmpty { Text("No large files like that.").font(.callout).foregroundStyle(.secondary) }
                    else { list("Large files", "100 MB or more, biggest first.", large) }
                }
            }
            if !model.backups.isEmpty { list("iPhone and iPad backups", "Keep the newest one unless you also back up to iCloud.", model.backups) }
            if !model.unusedApps.isEmpty { list("Apps you haven't opened in 6 months", "To remove one, show it in Finder and drag it to the Trash.", model.unusedApps) }
            if !model.leftovers.isEmpty { list("Possible leftovers from deleted apps", "This is a guess. Check each one before you remove it.", model.leftovers) }
        }
        .alert("Move \(selected.count == 1 ? selected[0].name : "\(selected.count) items") to the Trash?", isPresented: $ui.confirming) {
            Button("Move to Trash", role: .destructive) {
                let files = selected
                Task { await model.moveToTrash(files); ui.chosen = [] }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You can put them back until you empty the Trash."
                 + (selected.contains(where: \.inICloud) ? " Some are in iCloud, so they will also disappear from your other devices." : ""))
        }
    }

    @ViewBuilder private var search: some View {
        switch model.fileSearch {
        case .notStarted:
            HStack {
                Text("macOS may ask to let the app look in folders like Downloads and Documents.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Find Large Files") { Task { await model.findFiles() } }.disabled(model.busy)
            }
        case .looking:
            HStack { ProgressView().controlSize(.small); Text("Looking through your folders…") }
        case .done:
            HStack {
                if !model.unreadable.isEmpty {
                    Text("Couldn't look in \(model.unreadable.joined(separator: ", ")). Allow it in System Settings, Privacy & Security, Files & Folders.")
                        .font(.callout).foregroundStyle(.orange)
                } else if model.files.isEmpty {
                    Text("No installers or large files found.").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Look Again") { Task { await model.findFiles() } }.disabled(model.busy)
            }
        }
    }

    private func list(_ title: String, _ subtitle: String, _ files: [FoundFile]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            Text(files.count > limit ? "\(subtitle) Showing the \(limit) largest of \(files.count)." : subtitle)
                .font(.callout).foregroundStyle(.secondary)
            LazyVStack(spacing: 0) {
                ForEach(files.prefix(limit)) { file in
                    if file.id != files.first?.id { Divider() }
                    FileRow(file: file, chosen: Binding(
                        get: { ui.chosen.contains(file.id) },
                        set: { if $0 { ui.chosen.insert(file.id) } else { ui.chosen.remove(file.id) } }))
                }
            }
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
        }
    }
}

struct FileRow: View {
    let file: FoundFile
    @Binding var chosen: Bool

    private var place: String {
        let folder = (file.path as NSString).deletingLastPathComponent
        return folder.hasPrefix(NSHomeDirectory() + "/") ? String(folder.dropFirst(NSHomeDirectory().count + 1)) : folder
    }
    private var details: String {
        func text(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .omitted) }
        var parts: [String] = []
        switch file.group {
        case .backup: parts.append(file.modified.map { "Made \(text($0))" } ?? "Date unknown")
        case .leftover: parts += [place, file.modified.map { "last changed \(text($0))" } ?? ""]
        case .app: parts.append(file.lastOpened.map { "Last opened \(text($0))" } ?? file.added.map { "Never opened, added \(text($0))" } ?? "Never opened")
        case .installer, .large:
            parts += [place, file.lastOpened.map { "last opened \(text($0))" } ?? file.added.map { "added \(text($0))" } ?? ""]
            if file.inICloud { parts.append("in iCloud") }
        }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    var body: some View {
        HStack(spacing: 12) {
            if file.canTrash {
                Toggle("Select \(file.name)", isOn: $chosen).toggleStyle(.checkbox).labelsHidden()
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(file.name).lineLimit(1).truncationMode(.middle)
                Text(details).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 12)
            Text(formatBytes(file.bytes)).monospacedDigit()
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file.path)]) }
                .accessibilityLabel("Show \(file.name) in Finder")
        }
        .padding(12)
    }
}
