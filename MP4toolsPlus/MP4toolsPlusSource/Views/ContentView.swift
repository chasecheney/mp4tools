//
//  ContentView.swift
//  MP4tools+
//
//  Top-level NavigationSplitView: a sidebar of imported files, a detail pane
//  with track selection + actions, and a bottom job tray.
//

import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers

/// Top-level tabs: single-file Convert, folder Batch, and Re-encode & Join. They share the
/// app's job queue (injected from the App) so progress shows in every tab's tray.
struct RootView: View {
    @EnvironmentObject private var jobQueue: JobQueueViewModel

    var body: some View {
        TabView {
            ContentView()
                .tabItem { Label("Convert", systemImage: "film") }
            BatchView()
                .tabItem { Label("Batch", systemImage: "square.stack.3d.up.fill") }
            ReencodeJoinView()
                .tabItem { Label("Re-encode & Join", systemImage: "rectangle.stack.badge.play") }
        }
        .alert("Something went wrong",
               isPresented: Binding(get: { jobQueue.alertMessage != nil },
                                    set: { if !$0 { jobQueue.alertMessage = nil } })) {
            Button("OK", role: .cancel) { jobQueue.alertMessage = nil }
        } message: {
            Text(jobQueue.alertMessage ?? "")
        }
    }
}

struct ContentView: View {
    @EnvironmentObject private var library: LibraryViewModel
    @EnvironmentObject private var presetStore: PresetStore
    @EnvironmentObject private var jobQueue: JobQueueViewModel

    var body: some View {
        NavigationSplitView {
            LibrarySidebar()
                .frame(minWidth: 220)
        } detail: {
            VStack(spacing: 0) {
                if let file = library.selectedFile {
                    DetailView(file: file)
                        .environmentObject(jobQueue)
                } else {
                    DropZoneView()
                }
                Divider()
                JobTrayView()
                    .environmentObject(jobQueue)
                    .frame(height: 150)
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    library.presentOpenPanel()
                } label: {
                    Label("Add Media", systemImage: "plus")
                }
                .help("Add a video file")

                Button {
                    jobQueue.cancelAll()
                } label: {
                    Label("Cancel", systemImage: "stop.circle")
                }
                .help("Cancel all running jobs")
            }
        }
        // Accept drops anywhere in the window.
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDrop(providers)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var urls: [URL] = []
        let group = DispatchGroup()
        for provider in providers {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url { urls.append(url) }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            if !urls.isEmpty { library.importFiles(urls) }
        }
        return true
    }
}

// MARK: - Batch mode

/// Scans a folder for video files and converts each with the fixed batch preset
/// (H.265 at native resolution, 128k AAC matching mono/stereo, subtitles kept).
@MainActor
final class BatchViewModel: ObservableObject {
    @Published var folderURL: URL?
    @Published private(set) var videoURLs: [URL] = []
    @Published var isConverting = false
    @Published var statusMessage: String?

    private let inspector = MediaInspector()

    /// Extensions treated as convertible video containers.
    static let videoExtensions: Set<String> = [
        "mkv", "mp4", "m4v", "mov", "webm", "avi", "ogm", "ogv", "mpg", "mpeg",
        "wmv", "flv", "ts", "m2ts", "mts", "vob", "3gp", "divx", "mpeg4"
    ]

    func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose Folder"
        if panel.runModal() == .OK, let url = panel.url { setFolder(url) }
    }

    func setFolder(_ url: URL) {
        folderURL = url
        scan()
    }

    /// Non-recursive scan of the chosen folder for video files.
    private func scan() {
        guard let folder = folderURL else { return }
        let items = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants])) ?? []
        videoURLs = items
            .filter { Self.videoExtensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
        statusMessage = videoURLs.isEmpty ? "No video files found in this folder." : nil
    }

    /// Probe each file and enqueue a batch conversion. Outputs land beside the
    /// source files; files with no audio simply get no audio track.
    func convertAll(using jobQueue: JobQueueViewModel) {
        guard !videoURLs.isEmpty, !isConverting else { return }
        let urls = videoURLs
        Task {
            isConverting = true
            defer { isConverting = false }
            for url in urls {
                do {
                    var media = try await inspector.inspect(url: url)
                    for i in media.tracks.indices {
                        media.tracks[i].isSelected = true
                        if media.tracks[i].kind == .audio {
                            media.tracks[i].audioConversion = .aac_match
                        }
                    }
                    let output = OutputNaming.suggest(
                        for: url, suffix: "-" + Preset.batch.fileSuffix, ext: "mp4")
                    jobQueue.enqueue(source: media,
                                     operation: .convert(preset: Preset.batch),
                                     selectedTracks: media.tracks,
                                     output: output)
                } catch {
                    statusMessage = "Couldn't read \(url.lastPathComponent): \(error.localizedDescription)"
                }
            }
        }
    }
}

/// The Batch tab: pick/drop a folder, review the videos found, convert them all.
struct BatchView: View {
    @EnvironmentObject private var jobQueue: JobQueueViewModel
    @StateObject private var model = BatchViewModel()

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            fileList
            Divider()
            JobTrayView()
                .frame(height: 150)
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in handleFolderDrop(providers) }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.folderURL?.path ?? "No folder selected")
                    .lineLimit(1).truncationMode(.middle)
                    .font(.callout)
                Text("H.265 · native resolution · 128k AAC (match mono/stereo) · subtitles kept")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Choose Folder…") { model.pickFolder() }
            Button {
                model.convertAll(using: jobQueue)
            } label: {
                Label("Convert All (\(model.videoURLs.count))", systemImage: "square.stack.3d.up.fill")
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.videoURLs.isEmpty || model.isConverting)
        }
        .padding(16)
    }

    private var fileList: some View {
        Group {
            if let message = model.statusMessage, model.videoURLs.isEmpty {
                Text(message).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.videoURLs.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 40, weight: .light))
                        .foregroundStyle(.secondary)
                    Text("Drop a folder here, or choose one above.")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(model.videoURLs, id: \.self) { url in
                    Label(url.lastPathComponent, systemImage: "film")
                        .lineLimit(1).truncationMode(.middle)
                }
                .listStyle(.inset)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func handleFolderDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url else { return }
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                Task { @MainActor in model.setFolder(url) }
            }
        }
        return true
    }
}
