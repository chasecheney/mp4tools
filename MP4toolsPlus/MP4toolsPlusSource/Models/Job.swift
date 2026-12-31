//
//  Job.swift
//  MP4tools+
//
//  A unit of processing work and the operations the app can perform.
//

import Foundation
import Combine

/// The kind of operation a job performs.
enum Operation: Codable, Hashable {
    case convert(preset: Preset)
    /// Split into chunks either by max size (bytes) or by time range.
    case splitBySize(maxBytes: Int64)
    case splitByTime(start: Double, end: Double)
    case join(additional: [URL])
    /// Re-encode every clip to one format, then join them in order.
    case reencodeJoin(clips: [MediaFile], settings: ReencodeJoinSettings)
    case extractTracks(trackIDs: [UUID])
    case adjustPAR(numerator: Int, denominator: Int)

    var label: String {
        switch self {
        case .convert(let p):     return "Convert · \(p.name)"
        case .splitBySize:        return "Split by size"
        case .splitByTime:        return "Split by time"
        case .join:               return "Join"
        case .reencodeJoin(let clips, let settings):
            return "Re-encode & Join · \(clips.count) clips · \(settings.summary)"
        case .extractTracks:      return "Extract tracks"
        case .adjustPAR:          return "Adjust pixel aspect ratio"
        }
    }
}

enum JobStatus: Equatable {
    case queued
    case running(progress: Double)   // 0.0 ... 1.0
    case completed(outputURL: URL)
    case failed(message: String)
    case cancelled

    var isTerminal: Bool {
        switch self {
        case .completed, .failed, .cancelled: return true
        default: return false
        }
    }
}

/// An observable job. Reference type so SwiftUI can track live progress.
/// Each job carries its own track selection and external subtitles so queued
/// jobs (e.g. a batch of different files) don't share one input set.
@MainActor
final class Job: Identifiable, ObservableObject {
    let id = UUID()
    let source: MediaFile
    let operation: Operation
    let outputURL: URL
    let selectedTracks: [MediaTrack]
    let externalSubtitles: [ExternalSubtitle]

    @Published var status: JobStatus = .queued
    /// Current step of a multi-step job, e.g. "Clip 3 of 12".
    @Published var stage: String?

    init(source: MediaFile, operation: Operation, outputURL: URL,
         selectedTracks: [MediaTrack], externalSubtitles: [ExternalSubtitle] = []) {
        self.source = source
        self.operation = operation
        self.outputURL = outputURL
        self.selectedTracks = selectedTracks
        self.externalSubtitles = externalSubtitles
    }
}
