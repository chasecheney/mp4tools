//
//  MediaInspector.swift
//  MP4tools+
//
//  Uses ffprobe to read a media file's container + stream metadata and maps
//  the JSON output into our `MediaFile` model.
//

import Foundation

actor MediaInspector {
    private let runner = ProcessRunner()

    /// Probe a file on disk and return a populated `MediaFile`.
    func inspect(url: URL) async throws -> MediaFile {
        let ffprobe = try BinaryLocator.ffprobe
        let args = [
            "-v", "quiet",
            "-print_format", "json",
            "-show_format",
            "-show_streams",
            "-show_data_hash", "md5",
            url.path
        ]
        let result = try await runner.run(executable: ffprobe, arguments: args)
        guard result.didSucceed else {
            throw NSError(domain: "MediaInspector", code: Int(result.exitCode),
                          userInfo: [NSLocalizedDescriptionKey:
                            "ffprobe could not read \(url.lastPathComponent)."])
        }
        let probe = try JSONDecoder().decode(FFProbeOutput.self,
                                             from: Data(result.standardOutput.utf8))
        return map(probe, url: url)
    }

    private func map(_ probe: FFProbeOutput, url: URL) -> MediaFile {
        let tracks: [MediaTrack] = probe.streams.compactMap { s in
            guard let kind = TrackKind(rawValue: s.codec_type) else { return nil }
            return MediaTrack(
                streamIndex: s.index,
                kind: kind,
                codec: s.codec_name ?? "unknown",
                language: s.tags?["language"],
                title: s.tags?["title"],
                width: s.width,
                height: s.height,
                frameRate: s.parsedFrameRate,
                channels: s.channels,
                channelLayout: s.channel_layout,
                sampleRate: s.sample_rate.flatMap(Int.init),
                profile: s.profile,
                pixelFormat: s.pix_fmt,
                timeBase: s.time_base,
                rotation: Int(s.side_data_list?.compactMap(\.rotation).first ?? 0),
                configHash: s.extradata_hash,
                isCoverArt: s.disposition?["attached_pic"] == 1,
                averageFrameRate: s.averageFrameRate,
                colorSpace: s.color_space,
                colorTransfer: s.color_transfer,
                endSeconds: s.endSeconds,
                // Default: pick first video, first audio, no subtitles.
                isSelected: kind == .video || kind == .audio
            )
        }
        return MediaFile(
            url: url,
            tracks: tracks,
            durationSeconds: probe.format.duration.flatMap(Double.init),
            startSeconds: probe.format.start_time.flatMap(Double.init),
            sizeBytes: probe.format.size.flatMap(Int64.init),
            formatName: probe.format.format_name
        )
    }
}

// MARK: - ffprobe JSON shapes

private struct FFProbeOutput: Decodable {
    let streams: [Stream]
    let format: Format

    struct Stream: Decodable {
        let index: Int
        let codec_type: String
        let codec_name: String?
        let width: Int?
        let height: Int?
        let channels: Int?
        let channel_layout: String?
        let sample_rate: String?
        let r_frame_rate: String?
        let avg_frame_rate: String?
        let color_space: String?
        let color_transfer: String?
        let start_time: String?
        let duration: String?
        let tags: [String: String]?
        let profile: String?
        let pix_fmt: String?
        let time_base: String?
        let extradata_hash: String?
        let disposition: [String: Int]?
        let side_data_list: [SideData]?

        struct SideData: Decodable { let rotation: Double? }

        /// ffprobe reports frame rate as a "num/den" string.
        var parsedFrameRate: Double? { Self.rate(r_frame_rate) }
        var averageFrameRate: Double? { Self.rate(avg_frame_rate) }

        private static func rate(_ text: String?) -> Double? {
            guard let r = text else { return nil }
            let parts = r.split(separator: "/").compactMap { Double($0) }
            guard parts.count == 2, parts[0] > 0, parts[1] != 0 else { return nil }
            return parts[0] / parts[1]
        }

        /// MKV keeps each track's end time in a DURATION tag ("00:01:02.500000000").
        var endSeconds: Double? {
            if let length = duration.flatMap(Double.init) {
                return length + (start_time.flatMap(Double.init) ?? 0)
            }
            guard let tag = tags?.first(where: { $0.key.uppercased().hasPrefix("DURATION") })?.value
            else { return nil }
            let parts = tag.split(separator: ":").compactMap { Double($0) }
            return parts.count == 3 ? parts[0] * 3600 + parts[1] * 60 + parts[2] : nil
        }
    }

    struct Format: Decodable {
        let format_name: String?
        let duration: String?
        let start_time: String?
        let size: String?
    }
}
