//
//  PresetStore.swift
//  MP4tools+
//
//  Owns the user's presets and persists them to UserDefaults. Built-in
//  presets are merged in on first launch.
//

import Foundation
import Combine

@MainActor
final class PresetStore: ObservableObject {
    @Published private(set) var presets: [Preset] = []

    // Bump this version to re-seed the built-in presets (discards saved ones).
    private let defaultsKey = "mp4tools.presets.v2"
    // Names of built-ins already introduced to this user, so new built-ins can
    // be merged in on later launches without re-adding ones they deleted.
    private let seededNamesKey = "mp4tools.presets.seededBuiltIns"

    init() { load() }

    func add(_ preset: Preset) {
        presets.append(preset)
        save()
    }

    func update(_ preset: Preset) {
        guard let idx = presets.firstIndex(where: { $0.id == preset.id }) else { return }
        presets[idx] = preset
        save()
    }

    func delete(_ preset: Preset) {
        presets.removeAll { $0.id == preset.id }
        save()
    }

    // MARK: - Persistence

    private func load() {
        let defaults = UserDefaults.standard
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([Preset].self, from: data),
              !decoded.isEmpty else {
            // First launch: seed all built-ins.
            presets = Preset.builtIns
            defaults.set(Preset.builtIns.map(\.name), forKey: seededNamesKey)
            save()
            return
        }

        // Existing user: append any built-in introduced since we last seeded,
        // keeping their custom presets and NOT resurrecting built-ins they
        // deleted. On the first run of this merge logic (no record yet), treat
        // the originally-shipped built-ins as already seeded.
        let originalBuiltIns = ["Remux", "H.265 720p", "H.265 1080p", "H.265 4K"]
        var seeded = Set(defaults.stringArray(forKey: seededNamesKey) ?? originalBuiltIns)
        let existing = Set(decoded.map(\.name))
        var result = decoded
        for builtIn in Preset.builtIns where !seeded.contains(builtIn.name) {
            if !existing.contains(builtIn.name) { result.append(builtIn) }
            seeded.insert(builtIn.name)
        }
        presets = result
        defaults.set(Array(seeded), forKey: seededNamesKey)
        if result.count != decoded.count { save() }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(presets) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }
}
