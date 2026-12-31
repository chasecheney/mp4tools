//
//  ReencodeJoin.swift
//  MP4tools+
//
//  Settings for Re-encode & Join: every clip is converted to one shared
//  format, then the matching clips are joined in order.
//

import Foundation

struct ReencodeJoinSettings: Codable, Hashable {

    enum AspectRatio: String, Codable, CaseIterable, Identifiable {
        case wide = "16:9", tall = "9:16", standard = "4:3", square = "1:1"
        var id: String { rawValue }
        var label: String {
            switch self {
            case .wide:     return "16:9 (Widescreen)"
            case .tall:     return "9:16 (Vertical)"
            case .standard: return "4:3 (Standard)"
            case .square:   return "1:1 (Square)"
            }
        }
    }

    /// Named by the shorter side of the frame, so 1080p vertical is 1080×1920.
    enum Resolution: Int, Codable, CaseIterable, Identifiable {
        case p720 = 720, p1080 = 1080, p2160 = 2160
        var id: Int { rawValue }
        var label: String { self == .p2160 ? "4K" : "\(rawValue)p" }
        /// Suggested video bitrate in kbps.
        var defaultBitrate: Int {
            switch self {
            case .p720:  return 3000
            case .p1080: return 6000
            case .p2160: return 18000
            }
        }
    }

    enum Audio: String, Codable, CaseIterable, Identifiable {
        case aacStereo, aac51, ac351
        var id: String { rawValue }
        var label: String {
            switch self {
            case .aacStereo: return "AAC (stereo)"
            case .aac51:     return "AAC (5.1)"
            case .ac351:     return "AC-3 (5.1)"
            }
        }
        var codec: String { self == .ac351 ? "ac3" : "aac" }
        var channels: Int { self == .aacStereo ? 2 : 6 }
        var layout: String { self == .aacStereo ? "stereo" : "5.1" }
        /// Bitrates in kbps that the encoder accepts for this format.
        var bitrates: [Int] {
            switch self {
            case .aacStereo: return [96, 128, 160, 192, 256, 320]
            case .aac51:     return [256, 320, 384, 448, 512]
            case .ac351:     return [384, 448, 640]
            }
        }
        var defaultBitrate: Int {
            switch self {
            case .aacStereo: return 128
            case .aac51:     return 384
            case .ac351:     return 640
            }
        }
    }

    enum FrameRate: String, Codable, CaseIterable, Identifiable {
        case matchFirst, fps24, fps25, fps30, fps50, fps60
        var id: String { rawValue }
        var label: String {
            switch self {
            case .matchFirst: return "Match first clip"
            case .fps24: return "24 fps"
            case .fps25: return "25 fps"
            case .fps30: return "30 fps"
            case .fps50: return "50 fps"
            case .fps60: return "60 fps"
            }
        }
    }

    /// An exact frame rate, e.g. 30000/1001 for 29.97 fps.
    struct Rate: Hashable {
        let num: Int, den: Int
        var fps: Double { Double(num) / Double(den) }

        static let standard = [Rate(num: 24000, den: 1001), Rate(num: 24, den: 1),
                               Rate(num: 25, den: 1), Rate(num: 30000, den: 1001),
                               Rate(num: 30, den: 1), Rate(num: 50, den: 1),
                               Rate(num: 60000, den: 1001), Rate(num: 60, den: 1)]
    }

    static let videoBitrateRange = 200...200_000

    var aspect: AspectRatio = .wide
    var resolution: Resolution = .p1080
    var videoTarget: VideoTarget = .h265
    var videoBitrate = Resolution.p1080.defaultBitrate      // kbps
    var audio: Audio = .aacStereo
    var audioBitrate = Audio.aacStereo.defaultBitrate       // kbps
    var frameRate: FrameRate = .matchFirst

    /// Output frame size in pixels (always even).
    var size: (width: Int, height: Int) {
        let short = resolution.rawValue
        switch aspect {
        case .wide:     return (short * 16 / 9, short)
        case .tall:     return (short, short * 16 / 9)
        case .standard: return (short * 4 / 3, short)
        case .square:   return (short, short)
        }
    }

    /// The shared frame rate. "Match first clip" picks the nearest standard rate, since
    /// phone videos often report an irregular average such as 29.98.
    func rate(firstClip: MediaFile?) -> Rate {
        switch frameRate {
        case .fps24: return Rate(num: 24, den: 1)
        case .fps25: return Rate(num: 25, den: 1)
        case .fps30: return Rate(num: 30, den: 1)
        case .fps50: return Rate(num: 50, den: 1)
        case .fps60: return Rate(num: 60, den: 1)
        case .matchFirst:
            let track = firstClip?.mainVideo
            let fps = track?.averageFrameRate ?? track?.frameRate ?? 30
            return Rate.standard.min { abs($0.fps - fps) < abs($1.fps - fps) }!
        }
    }

    var summary: String {
        "\(resolution.label) \(aspect.rawValue) · \(videoTarget.label) · \(audio.label)"
    }

    /// Approximate size of the finished file.
    func estimatedBytes(duration: Double) -> Int64 {
        Int64(duration * Double(videoBitrate + audioBitrate) * 125)
    }

    /// Free space needed while running: the converted clips (with uncompressed audio)
    /// plus the finished file, with some room to spare.
    func workingBytes(duration: Double) -> Int64 {
        let pcm = Double(48 * 16 * audio.channels)      // kbps
        let clips = duration * (Double(videoBitrate) + pcm) * 125
        return Int64((clips + Double(estimatedBytes(duration: duration))) * 1.1)
    }
}

extension MediaFile {
    /// The picture (not cover art) and the main audio track.
    var mainVideo: MediaTrack? { tracks.first { $0.kind == .video && !$0.isCoverArt } }
    var mainAudio: MediaTrack? { tracks.first { $0.kind == .audio } }

    /// Playing time of the main video and audio, ignoring any longer subtitle or data
    /// tracks. Nil if the file doesn't say.
    var clipDuration: Double? {
        let ends = [mainVideo, mainAudio].compactMap { $0 }.map(\.endSeconds)
        if !ends.isEmpty, !ends.contains(where: { $0 == nil }),
           let end = ends.compactMap({ $0 }).max() {
            let length = end - (startSeconds ?? 0)
            if length > 0 { return length }
        }
        return durationSeconds.flatMap { $0 > 0 ? $0 : nil }
    }
}
