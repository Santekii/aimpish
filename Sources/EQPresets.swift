import Foundation

struct EQPreset: Identifiable, Codable, Hashable {
    var id: UUID
    var name: String
    var gains: [Float]
    var preamp: Float
}

@MainActor
final class EQPresetStore: ObservableObject {
    @Published private(set) var presets: [EQPreset] = []

    private let url: URL

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        url = docs.appendingPathComponent("eq-presets.json")
        load()
    }

    @discardableResult
    func create(name: String, gains: [Float], preamp: Float) -> EQPreset {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = clean.isEmpty ? "Пресет \(presets.count + 1)" : clean
        let preset = EQPreset(id: UUID(), name: title, gains: gains, preamp: preamp)
        presets.append(preset)
        save()
        return preset
    }

    func delete(_ preset: EQPreset) {
        presets.removeAll { $0.id == preset.id }
        save()
    }

    func rename(_ preset: EQPreset, to name: String) {
        guard let index = presets.firstIndex(where: { $0.id == preset.id }) else { return }
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        presets[index].name = clean
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([EQPreset].self, from: data) else { return }
        presets = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(presets) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
