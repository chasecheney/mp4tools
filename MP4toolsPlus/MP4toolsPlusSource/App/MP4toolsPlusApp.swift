//
//  MP4toolsPlusApp.swift
//  MP4tools+
//
//  App entry point. Configures the main window and a dedicated Settings
//  scene (native macOS Settings window via ⌘,).
//

import SwiftUI

@main
struct MP4toolsPlusApp: App {
    // A single source of truth for app-wide state, injected into the
    // environment so any view can observe job progress / library changes.
    // The job queue lives here (not in a single view) so the Convert and Batch
    // tabs share one queue and progress tray.
    @StateObject private var library = LibraryViewModel()
    @StateObject private var presetStore = PresetStore()
    @StateObject private var jobQueue = JobQueueViewModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(library)
                .environmentObject(presetStore)
                .environmentObject(jobQueue)
                .frame(minWidth: 920, minHeight: 600)
        }
        .windowToolbarStyle(.unified)
        .commands {
            // Replace the default "New" with an "Add Media…" command.
            CommandGroup(replacing: .newItem) {
                Button("Add Media…") { library.presentOpenPanel() }
                    .keyboardShortcut("o", modifiers: .command)
            }
        }

        // Native macOS Settings window.
        Settings {
            SettingsView()
                .environmentObject(presetStore)
        }
    }
}
