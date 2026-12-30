//
//  FFmpegService.swift
//  MP4tools+
//
//  High-level engine that executes an `Operation` end-to-end and reports
//  progress as a fraction (0...1) parsed from ffmpeg's stderr.
//

import Foundation

actor FFmpegService {
    private let runner = ProcessRunner()
    private let inspector = MediaInspector()

    /// Run a job. `progress` is called on a background context; callers should
    /// hop to the main actor before touching UI state.
    ///
    /// Returns the URL actually written. Because the destination is resolved
    /// when the job finishes (not at enqueue time) via `OutputNaming.uniqueURL`, queued jobs
    /// targeting the same name receive sequential suffixes (`-2`, `-3`, …)
    /// instead of overwriting one another.
    @discardableResult
    func execute(source: MediaFile,
                 operation: Operation,
                 selectedTracks: [MediaTrack],
                 output: URL,
                 externalSubtitles: [ExternalSubtitle] = [],
                 progress: @Sendable @escaping (Double) -> Void) async throws -> URL {

        let ffmpeg = try BinaryLocator.ffmpeg
        let totalDuration = source.durationSeconds ?? 0
        // Whether the source video is HEVC, so copy-based ops can re-tag it
        // hvc1 for QuickTime/Preview compatibility.
        let sourceIsHEVC = FFmpegCommandBuilder.isHEVC(
            source.tracks(of: .video).first?.codec ?? "")

        // Work in a folder inside the destination and move finished files out of it, so a
        // cancelled or failed job leaves nothing behind.
        let folder = output.deletingLastPathComponent()
        let work = folder.appendingPathComponent(
            "MP4tools+ in progress \(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        ActiveWork.shared.add(work)
        defer {
            try? FileManager.default.removeItem(at: work)
            ActiveWork.shared.remove(work)
        }
        let temp = work.appendingPathComponent(output.lastPathComponent)
        /// Move a finished file to its final, non-colliding name.
        func publish(_ file: URL, as desired: URL) throws -> URL {
            let dest = OutputNaming.uniqueURL(desired)
            try FileManager.default.moveItem(at: file, to: dest)
            return dest
        }

        switch operation {
        case .convert(let preset):
            let args = FFmpegCommandBuilder.convert(
                input: source, tracks: selectedTracks, preset: preset,
                output: temp, externalSubtitles: externalSubtitles)
            try await runReporting(ffmpeg, args, totalDuration, progress)
            return try publish(temp, as: output)

        case .splitBySize(let maxBytes):
            let times = try await splitTimes(for: source, maxBytes: maxBytes)
            let args = FFmpegCommandBuilder.split(
                input: source, at: times,
                outputPattern: work.appendingPathComponent("%05d.mp4").path,
                hevc: sourceIsHEVC)
            try await runReporting(ffmpeg, args, totalDuration, progress)
            let pieces = try FileManager.default
                .contentsOfDirectory(at: work, includingPropertiesForKeys: nil)
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            let stem = OutputNaming.uniqueSegmentBase(output)
                .deletingPathExtension().lastPathComponent
            let finals = pieces.indices.map {
                folder.appendingPathComponent(stem + String(format: "_%03d.mp4", $0))
            }
            for (piece, final) in zip(pieces, finals) {
                try FileManager.default.moveItem(at: piece, to: final)
            }
            // Return the first segment so the UI can reveal it in Finder.
            return finals.first ?? output

        case .splitByTime(let start, let end):
            let args = FFmpegCommandBuilder.splitByTime(
                input: source, start: start, end: end, output: temp,
                hevc: sourceIsHEVC)
            try await runReporting(ffmpeg, args, end - start, progress)
            return try publish(temp, as: output)

        case .join(let additional):
            var duration = totalDuration
            for url in additional {
                let next = try await inspector.inspect(url: url)
                if let problem = source.joinProblem(with: next) {
                    throw JoinError(message: "\(next.displayName) can't be joined to "
                        + "\(source.displayName) without re-encoding: \(problem).")
                }
                duration += next.durationSeconds ?? 0
            }
            let list = try writeConcatList(first: source.url, rest: additional, in: work)
            let args = FFmpegCommandBuilder.join(listFile: list, output: temp,
                                                 hevc: sourceIsHEVC)
            try await runReporting(ffmpeg, args, duration, progress)
            return try publish(temp, as: output)

        case .extractTracks(let trackIDs):
            let toExtract = selectedTracks.filter { trackIDs.contains($0.id) }
            var extracted: [URL] = []
            for (i, track) in toExtract.enumerated() {
                let ext = Self.elementaryExtension(for: track)
                let file = temp.deletingPathExtension()
                    .appendingPathExtension("track\(track.streamIndex).\(ext)")
                let args = FFmpegCommandBuilder.extract(
                    input: source.url, track: track, output: file)
                try await runReporting(ffmpeg, args, totalDuration) { p in
                    // Weight progress across the set of extractions.
                    progress((Double(i) + p) / Double(max(toExtract.count, 1)))
                }
                extracted.append(file)
            }
            let finals = try extracted.map {
                try publish($0, as: folder.appendingPathComponent($0.lastPathComponent))
            }
            return finals.first ?? output

        case .adjustPAR(let num, let den):
            let args = FFmpegCommandBuilder.adjustPAR(
                input: source.url, numerator: num, denominator: den, output: temp,
                hevc: sourceIsHEVC)
            try await runReporting(ffmpeg, args, totalDuration, progress)
            return try publish(temp, as: output)
        }
    }

    struct JoinError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Read the file's packet sizes and work out where to cut it.
    private func splitTimes(for source: MediaFile, maxBytes: Int64) async throws -> [Double] {
        let streams = source.tracks.filter {
            ($0.kind == .video && !$0.isCoverArt) || $0.kind == .audio
        }
        guard let reference = streams.first(where: { $0.kind == .video }) ?? streams.first else {
            throw FFmpegCommandBuilder.SplitError.alreadySmaller
        }
        let result = try await runner.run(executable: BinaryLocator.ffprobe, arguments: [
            "-v", "error", "-show_entries", "packet=stream_index,pts_time,size,flags",
            "-of", "csv=p=0", source.url.path])
        guard result.didSucceed else {
            throw NSError(domain: "FFmpegService", code: Int(result.exitCode),
                          userInfo: [NSLocalizedDescriptionKey:
                            Self.friendlyError(from: result.standardError)])
        }
        return try FFmpegCommandBuilder.splitTimes(
            packetCSV: result.standardOutput, referenceStream: reference.streamIndex,
            includedStreams: Set(streams.map(\.streamIndex)), maxBytes: maxBytes,
            startTime: source.startSeconds ?? 0)
    }

    // MARK: - Helpers

    private func runReporting(_ ffmpeg: URL,
                              _ args: [String],
                              _ totalDuration: Double,
                              _ progress: @Sendable @escaping (Double) -> Void) async throws {
        let result = try await runner.run(executable: ffmpeg, arguments: args) { line in
            if let t = Self.parseProgressTime(line), totalDuration > 0 {
                progress(min(max(t / totalDuration, 0), 1))
            }
        }
        guard result.didSucceed else {
            throw NSError(domain: "FFmpegService", code: Int(result.exitCode),
                          userInfo: [NSLocalizedDescriptionKey:
                            Self.friendlyError(from: result.standardError)])
        }
        progress(1.0)
    }

    /// Parse `time=00:01:23.45` from an ffmpeg progress line into seconds.
    static func parseProgressTime(_ line: String) -> Double? {
        guard let range = line.range(of: "time=") else { return nil }
        let rest = line[range.upperBound...]
        let token = rest.prefix { !$0.isWhitespace }
        let parts = token.split(separator: ":")
        guard parts.count == 3,
              let h = Double(parts[0]), let m = Double(parts[1]), let s = Double(parts[2])
        else { return nil }
        return h * 3600 + m * 60 + s
    }

    /// Pull the last meaningful error line out of ffmpeg's verbose stderr.
    static func friendlyError(from stderr: String) -> String {
        let lines = stderr.split(separator: "\n").map(String.init)
        if let err = lines.last(where: { $0.lowercased().contains("error")
            || $0.contains("Invalid") || $0.contains("No such") }) {
            return err.trimmingCharacters(in: .whitespaces)
        }
        return "Processing failed. See the log for details."
    }

    /// Write the ffmpeg concat list (a text file of input paths, not media) into
    /// `directory` — the job's work folder inside the destination — so no job
    /// artifact ever lands outside the destination.
    private func writeConcatList(first: URL, rest: [URL], in directory: URL) throws -> URL {
        let all = [first] + rest
        let body = all.map { "file '\($0.path.replacingOccurrences(of: "'", with: "'\\''"))'" }
            .joined(separator: "\n")
        let listURL = directory
            .appendingPathComponent("concat-list.txt")
        try body.write(to: listURL, atomically: true, encoding: .utf8)
        return listURL
    }

    private static func elementaryExtension(for track: MediaTrack) -> String {
        switch track.kind {
        case .video:
            return track.codec.contains("265") || track.codec.contains("hevc") ? "h265" : "h264"
        case .audio:
            switch track.codec {
            case let c where c.contains("aac"): return "aac"
            case let c where c.contains("ac3"): return "ac3"
            case let c where c.contains("dts"): return "dts"
            default: return "mka"
            }
        case .subtitle:
            return track.codec.contains("subrip") ? "srt" : "sub"
        default:
            return "bin"
        }
    }
}
