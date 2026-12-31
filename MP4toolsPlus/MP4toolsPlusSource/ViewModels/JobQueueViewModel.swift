//
//  JobQueueViewModel.swift
//  MP4tools+
//
//  Coordinates queued jobs, runs them sequentially against FFmpegService,
//  and surfaces live progress + user-friendly error alerts to the UI.
//

import Foundation
import SwiftUI
import Combine

@MainActor
final class JobQueueViewModel: ObservableObject {
    @Published private(set) var jobs: [Job] = []
    @Published var alertMessage: String?

    private let engine = FFmpegService()
    private var runningTask: Task<Void, Never>?

    init() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: nil
        ) { _ in ActiveWork.shared.abandonAll() }
    }

    /// Enqueue a job and start the queue if idle.
    func enqueue(source: MediaFile,
                 operation: Operation,
                 selectedTracks: [MediaTrack],
                 output: URL,
                 externalSubtitles: [ExternalSubtitle] = []) {
        let job = Job(source: source, operation: operation, outputURL: output,
                      selectedTracks: selectedTracks, externalSubtitles: externalSubtitles)
        jobs.append(job)
        startIfIdle()
    }

    func cancelAll() {
        runningTask?.cancel()
        for job in jobs where !job.status.isTerminal {
            job.status = .cancelled
        }
    }

    private func startIfIdle() {
        // Simple sequential queue: only launch when nothing is running.
        guard runningTask == nil else { return }
        runNext()
    }

    private func runNext() {
        guard let job = jobs.first(where: {
            if case .queued = $0.status { return true } else { return false }
        }) else {
            runningTask = nil
            return
        }

        job.status = .running(progress: 0)
        runningTask = Task {
            do {
                // Each job carries its own track selection + external subtitles.
                let finalURL = try await engine.execute(
                    source: job.source,
                    operation: job.operation,
                    selectedTracks: job.selectedTracks,
                    output: job.outputURL,
                    externalSubtitles: job.externalSubtitles,
                    stage: { text in Task { @MainActor in job.stage = text } }
                ) { fraction in
                    Task { @MainActor in
                        if case .running = job.status {
                            job.status = .running(progress: fraction)
                        }
                    }
                }
                // Reflect the path actually written (may carry a -2/-3 suffix).
                job.status = .completed(outputURL: finalURL)
            } catch where Task.isCancelled || error is CancellationError {
                job.status = .cancelled
            } catch {
                job.status = .failed(message: error.localizedDescription)
                alertMessage = error.localizedDescription
            }
            runningTask = nil
            // Drain any remaining queued jobs.
            runNext()
        }
    }
}
