import SwiftUI
import AppKit

/// Snapshots of a tune with a note, kept per car in
/// ~/Library/Application Support/OpenLink Tuner/Versions/<car>/. A version is written when you save,
/// apply a Copilot or auto-tune change, read the tune from the ECU, or save one by hand.
struct TuneVersion: Codable, Identifiable, Hashable {
    var id: String { file }
    let file: String          // <timestamp>.pclx in the car's folder
    let date: Date
    let note: String
    let tuneName: String
    let changed: [String]     // settings changed since the previous version
}

enum TuneVersions {
    static var root: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/OpenLink Tuner/Versions", isDirectory: true)
    }

    /// One history per car: the ECU serial when the tune has one, else the file name.
    static func key(_ tune: TuneFile, fileName: String) -> String {
        let serial = tune.memory.serialNumber.trimmingCharacters(in: .whitespaces)
        let raw = serial.isEmpty || serial == "0" ? (fileName as NSString).deletingPathExtension : "ECU \(tune.memory.linkID)-\(serial)"
        return String(raw.map { "/:\\".contains($0) ? "-" : $0 }).trimmingCharacters(in: .whitespaces)
    }

    static func folder(_ key: String) -> URL {
        let u = root.appendingPathComponent(key, isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    static func list(_ key: String) -> [TuneVersion] {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let files = (try? FileManager.default.contentsOfDirectory(at: folder(key), includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { (try? Data(contentsOf: $0)).flatMap { try? dec.decode(TuneVersion.self, from: $0) } }
            .sorted { $0.date > $1.date }
    }

    static func load(_ v: TuneVersion, key: String) throws -> TuneFile {
        try TuneFile(fileURL: folder(key).appendingPathComponent(v.file))
    }

    /// Saves a snapshot unless nothing changed since the last one (a hand-written note always saves).
    @discardableResult
    static func save(_ tune: TuneFile, key: String, fileName: String, note: String, catalog: Catalog?, force: Bool = false) -> TuneVersion? {
        let previous = list(key).first.flatMap { try? load($0, key: key) }
        var changed: [String] = []
        if let previous {
            changed = TuneDiff.compare(previous, tune).map { catalog?.name($0.dataId) ?? "D\($0.dataId)" }.sorted()
            if changed.isEmpty && !force { return nil }
        }
        let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate, .withTime, .withFractionalSeconds])
            .replacingOccurrences(of: ":", with: "-")
        let v = TuneVersion(file: stamp + ".pclx", date: Date(), note: note, tuneName: fileName, changed: changed)
        let dir = folder(key)
        do {
            try tune.encryptedData().write(to: dir.appendingPathComponent(v.file), options: .atomic)
            let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = .prettyPrinted
            try enc.encode(v).write(to: dir.appendingPathComponent(stamp + ".json"), options: .atomic)
            return v
        } catch { return nil }
    }

    static func delete(_ v: TuneVersion, key: String) {
        let dir = folder(key)
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(v.file))
        try? FileManager.default.removeItem(at: dir.appendingPathComponent((v.file as NSString).deletingPathExtension + ".json"))
    }

    /// Recent history as text for Copilot.
    static func summary(_ key: String, limit: Int = 12) -> String? {
        let versions = list(key).prefix(limit)
        guard !versions.isEmpty else { return nil }
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short
        return versions.map { v in
            "- \(f.string(from: v.date)): \(v.note)" + (v.changed.isEmpty ? "" : " — changed " + v.changed.prefix(8).joined(separator: ", ") + (v.changed.count > 8 ? " +\(v.changed.count - 8) more" : ""))
        }.joined(separator: "\n")
    }
}

// MARK: - Versions sheet

struct VersionsView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var versions: [TuneVersion] = []
    @State private var note = ""
    @State private var confirmRestore: TuneVersion?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Tune versions", systemImage: "clock.arrow.circlepath").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Text("A version is saved when you save, apply a Copilot or auto-tune change, or read the tune from the ECU. Compare any version with the open tune, or restore it (undoable).")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                TextField("Note for a new version, e.g. “+3% fuel 4–5k after dyno day”", text: $note)
                    .textFieldStyle(.roundedBorder).onSubmit(saveNow)
                Button("Save Version", action: saveNow).disabled(model.tune == nil)
            }
            if versions.isEmpty {
                Text("No versions yet for this car.").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 120)
            } else {
                List(versions) { v in
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(v.note).font(.system(size: 13, weight: .semibold))
                            Text(v.date.formatted(date: .abbreviated, time: .shortened) + " · " + v.tuneName).font(.system(size: 11)).foregroundStyle(.secondary)
                            if !v.changed.isEmpty {
                                Text("Changed: " + v.changed.prefix(6).joined(separator: ", ") + (v.changed.count > 6 ? " +\(v.changed.count - 6) more" : ""))
                                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                        Spacer()
                        Button("Compare") { compare(v) }.help("Show differences between this version and the open tune")
                        Button("Restore…") { confirmRestore = v }
                        Button { TuneVersions.delete(v, key: model.versionKey); reload() } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless).help("Delete this version")
                    }
                    .padding(.vertical, 4)
                }
                .listStyle(.inset)
            }
        }
        .padding(20)
        .frame(width: 680, height: 520)
        .onAppear(perform: reload)
        .alert("Restore this version?", isPresented: Binding(get: { confirmRestore != nil }, set: { if !$0 { confirmRestore = nil } })) {
            Button("Restore") { if let v = confirmRestore { restore(v) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every setting that differs is set back to “\(confirmRestore?.note ?? "")”. You can undo it with ⌘Z. Nothing is written to the ECU.")
        }
    }

    private func reload() { versions = model.tune == nil ? [] : TuneVersions.list(model.versionKey) }

    private func saveNow() {
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        model.saveVersion(note: text.isEmpty ? "Saved by hand" : text, force: true)
        note = ""; reload()
    }

    private func compare(_ v: TuneVersion) {
        do { model.setCompare(try TuneVersions.load(v, key: model.versionKey), name: v.note); dismiss() }
        catch { model.error = error.localizedDescription }
    }

    private func restore(_ v: TuneVersion) {
        do {
            let n = model.restore(from: try TuneVersions.load(v, key: model.versionKey), label: "Restored “\(v.note)”")
            if n > 0 { model.saveVersion(note: "Restored “\(v.note)”") }
            dismiss()
        } catch { model.error = error.localizedDescription }
    }
}
