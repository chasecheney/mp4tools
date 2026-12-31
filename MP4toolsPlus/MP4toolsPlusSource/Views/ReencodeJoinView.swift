//
//  ReencodeJoinView.swift
//  MP4tools+
//
//  The Re-encode & Join tab: collect clips from a folder or by dragging them
//  in, put them in order, choose one output format, and join them as one job.
//

import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers

@MainActor
final class ReencodeJoinViewModel: ObservableObject {
    @Published var clips: [MediaFile] = []
    @Published var settings = ReencodeJoinSettings()
    @Published private(set) var isReading = false
    /// Files that couldn't be added, shown until the next files are added.
    @Published private(set) var problems: [String] = []

    private let inspector = MediaInspector()
    private var pending: [URL] = []

    var totalDuration: Double { clips.compactMap(\.clipDuration).reduce(0, +) }
    var hasUnknownDuration: Bool { clips.contains { $0.clipDuration == nil } }

    /// Where the joined video will go; the name gains a number if it's already taken.
    var outputURL: URL? {
        clips.first.map { OutputNaming.suggest(for: $0.url, suffix: "-joined", ext: "mp4") }
    }

    var canStart: Bool {
        clips.count >= 2 && !isReading
            && ReencodeJoinSettings.videoBitrateRange.contains(settings.videoBitrate)
    }

    func pick() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = LibraryViewModel.acceptedTypes
        panel.message = "Choose a folder or individual videos"
        panel.prompt = "Add"
        if panel.runModal() == .OK { add(panel.urls) }
    }

    /// Add files, and the videos directly inside any folders, sorted by name.
    func add(_ urls: [URL]) {
        problems = []
        for url in Self.sorted(urls) {
            var isDirectory: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            guard isDirectory.boolValue else {
                pending.append(url)
                continue
            }
            let items = (try? FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
            let videos = Self.sorted(items.filter {
                BatchViewModel.videoExtensions.contains($0.pathExtension.lowercased())
            })
            if videos.isEmpty {
                problems.append("No videos found in \(url.lastPathComponent).")
            }
            pending += videos
        }
        guard !isReading, !pending.isEmpty else { return }
        isReading = true
        Task {
            while !pending.isEmpty { await read(pending.removeFirst()) }
            isReading = false
        }
    }

    private func read(_ url: URL) async {
        do {
            let file = try await inspector.inspect(url: url)
            if file.mainVideo != nil {
                clips.append(file)
            } else {
                problems.append("\(url.lastPathComponent) has no video.")
            }
        } catch {
            problems.append("Couldn't read \(url.lastPathComponent).")
        }
    }

    /// Finder's order, so "Clip 2" comes before "Clip 10".
    private static func sorted(_ urls: [URL]) -> [URL] {
        urls.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }

    func start(using jobQueue: JobQueueViewModel) {
        guard canStart, let first = clips.first, let output = outputURL else { return }
        jobQueue.enqueue(source: first,
                         operation: .reencodeJoin(clips: clips, settings: settings),
                         selectedTracks: first.tracks,
                         output: output)
    }
}

struct ReencodeJoinView: View {
    @EnvironmentObject private var jobQueue: JobQueueViewModel
    @StateObject private var model = ReencodeJoinViewModel()
    @State private var selection: Set<MediaFile.ID> = []
    @State private var isTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    clipList
                    if !model.problems.isEmpty { problemList }
                }
                Divider()
                settingsForm.frame(width: 320)
            }
            Divider()
            JobTrayView().frame(height: 150)
        }
        .onDrop(of: [.fileURL], isTargeted: $isTargeted, perform: handleDrop)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(headline).font(.callout)
                Text(caption)
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if model.isReading { ProgressView().controlSize(.small) }
            Button("Clear") {
                model.clips = []
                selection = []
            }
            .disabled(model.clips.isEmpty || model.isReading)
            Button("Add Folder or Videos…") { model.pick() }
            Button {
                model.start(using: jobQueue)
            } label: {
                Label("Re-encode & Join", systemImage: "rectangle.stack.badge.play")
            }
            .buttonStyle(.borderedProminent)
            .disabled(!model.canStart)
        }
        .padding(16)
    }

    private var headline: String {
        guard !model.clips.isEmpty else { return "No clips added" }
        let count = "\(model.clips.count) clip\(model.clips.count == 1 ? "" : "s")"
        let time = OperationSheet.formatTimecode(model.totalDuration)
        let size = ByteCountFormatter.string(
            fromByteCount: model.settings.estimatedBytes(duration: model.totalDuration),
            countStyle: .file)
        let atLeast = model.hasUnknownDuration ? "at least " : ""
        return "\(count) · \(atLeast)\(time) · \(atLeast)about \(size)"
    }

    private var caption: String {
        guard model.clips.count >= 2, let output = model.outputURL else {
            return "Add two or more clips. They're joined from top to bottom, with a chapter for each."
        }
        return "Saves as \(output.lastPathComponent) in "
            + output.deletingLastPathComponent().lastPathComponent
    }

    // MARK: Clips

    @ViewBuilder private var clipList: some View {
        if model.clips.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "rectangle.stack.badge.plus")
                    .font(.system(size: 40, weight: .light))
                Text("Drop a folder or videos here, or add them above.")
            }
            .foregroundStyle(isTargeted ? Color.accentColor : .secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(selection: $selection) {
                ForEach(Array(model.clips.enumerated()), id: \.element.id) { index, clip in
                    row(index + 1, clip)
                }
                .onMove { model.clips.move(fromOffsets: $0, toOffset: $1) }
            }
            .listStyle(.inset)
            .onDeleteCommand { remove(selection) }
        }
    }

    private func row(_ number: Int, _ clip: MediaFile) -> some View {
        HStack(spacing: 10) {
            Text("\(number)")
                .monospacedDigit().foregroundStyle(.secondary)
                .frame(minWidth: 22, alignment: .trailing)
            VStack(alignment: .leading, spacing: 2) {
                Text(clip.displayName).lineLimit(1).truncationMode(.middle)
                Text(details(clip)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button { remove([clip.id]) } label: { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
                .help("Remove this clip")
                .accessibilityLabel("Remove \(clip.displayName)")
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button("Move Up") { move(clip, by: -1) }.disabled(number == 1)
            Button("Move Down") { move(clip, by: 1) }.disabled(number == model.clips.count)
            Divider()
            Button("Remove") { remove([clip.id]) }
        }
    }

    private func details(_ clip: MediaFile) -> String {
        [clip.clipDuration.map { OperationSheet.formatTimecode($0) } ?? "unknown length",
         clip.mainVideo.map(pictureDetails),
         clip.mainAudio == nil ? "no audio (silence will be added)" : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// Codec, size as displayed (sideways phone video is stored unrotated) and frame rate.
    private func pictureDetails(_ video: MediaTrack) -> String {
        let sideways = abs(video.rotation) % 180 == 90
        let width = (sideways ? video.height : video.width) ?? 0
        let height = (sideways ? video.width : video.height) ?? 0
        let fps = (video.averageFrameRate ?? video.frameRate).map { String(format: " · %.4g fps", $0) }
        return "\(video.codec.uppercased()) · \(width)×\(height)" + (fps ?? "")
    }

    private func move(_ clip: MediaFile, by offset: Int) {
        guard let from = model.clips.firstIndex(where: { $0.id == clip.id }),
              model.clips.indices.contains(from + offset) else { return }
        model.clips.swapAt(from, from + offset)
    }

    private func remove(_ ids: Set<MediaFile.ID>) {
        model.clips.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
    }

    private var problemList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(model.problems.enumerated()), id: \.offset) { _, problem in
                    Label(problem, systemImage: "exclamationmark.triangle")
                }
            }
            .font(.caption).foregroundStyle(.orange)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
        .frame(maxHeight: 70)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Settings

    private var settingsForm: some View {
        Form {
            Section {
                Picker("Aspect ratio", selection: $model.settings.aspect) {
                    ForEach(ReencodeJoinSettings.AspectRatio.allCases) { Text($0.label).tag($0) }
                }
                Picker("Resolution", selection: $model.settings.resolution) {
                    ForEach(ReencodeJoinSettings.Resolution.allCases) { Text($0.label).tag($0) }
                }
                .onChange(of: model.settings.resolution) { old, new in
                    // Follow the suggested bitrate unless it was changed by hand.
                    if model.settings.videoBitrate == old.defaultBitrate {
                        model.settings.videoBitrate = new.defaultBitrate
                    }
                }
                Picker("Frame rate", selection: $model.settings.frameRate) {
                    ForEach(ReencodeJoinSettings.FrameRate.allCases) { Text($0.label).tag($0) }
                }
                Picker("Video", selection: $model.settings.videoTarget) {
                    ForEach([VideoTarget.h264, .h265]) { Text($0.label).tag($0) }
                }
                LabeledContent("Video bitrate") {
                    HStack(spacing: 4) {
                        TextField("Video bitrate", value: $model.settings.videoBitrate, format: .number)
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .frame(width: 70)
                        Text("kbps").foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text(formatNote)
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                Picker("Audio", selection: $model.settings.audio) {
                    ForEach(ReencodeJoinSettings.Audio.allCases) { Text($0.label).tag($0) }
                }
                .onChange(of: model.settings.audio) { _, new in
                    model.settings.audioBitrate = new.defaultBitrate
                }
                Picker("Audio bitrate", selection: $model.settings.audioBitrate) {
                    ForEach(model.settings.audio.bitrates, id: \.self) { Text("\($0) kbps").tag($0) }
                }
            } footer: {
                Text("Uses each clip's first audio track. Subtitles aren't included.")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
    }

    private var formatNote: String {
        let range = ReencodeJoinSettings.videoBitrateRange
        guard range.contains(model.settings.videoBitrate) else {
            return "Enter a video bitrate from \(range.lowerBound.formatted()) to "
                + "\(range.upperBound.formatted()) kbps."
        }
        let (w, h) = model.settings.size
        let fps = model.clips.isEmpty && model.settings.frameRate == .matchFirst ? "" :
            String(format: " at %.4g fps", model.settings.rate(firstClip: model.clips.first).fps)
        return "\(w)×\(h)\(fps). Clips with a different shape get black bars."
    }

    // MARK: Drop

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        Task { @MainActor in
            var urls: [URL] = []
            for provider in providers {
                let url: URL? = await withCheckedContinuation { done in
                    _ = provider.loadObject(ofClass: URL.self) { url, _ in done.resume(returning: url) }
                }
                if let url { urls.append(url) }
            }
            model.add(urls)
        }
        return true
    }
}
