import SwiftUI
import AppKit

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var phone: PhoneServer
    @EnvironmentObject var ecu: EcuManager

    @StateObject private var copilot = CopilotStore()
    @StateObject private var worksheet = AppModel()
    @SceneStorage("lessonID") private var lessonID = Course.lessons[0].id
    @AppStorage("courseCompleted.v1") private var passed = ""

    @Environment(\.openWindow) private var openWindow

    var body: some View {
        WorkspaceShell {
            HSplitView {
                CourseOutline(selection: $lessonID, passed: passed)
                    .frame(minWidth: 220, idealWidth: 270, maxWidth: 380)
                CourseReader(selection: $lessonID, passed: $passed, worksheet: worksheet)
                    .frame(minWidth: 480)
            }
        } copilot: {
            CopilotView(store: copilot)
        }
        .navigationTitle(model.fileName.isEmpty ? "OpenLink Tuner" : model.fileName)
        .navigationSubtitle(subtitle)
        .onAppear {
            model.openRuntimeWindow = { openWindow(id: "runtime") }
            WorkspaceKeys.shared.install(model)
        }
        .sheet(isPresented: $model.showVersions) { VersionsView().environmentObject(model) }
        .overlay { if ecu.reading { ReadingPanel() } }
        .overlay(alignment: .bottom) {
            if let t = model.toast {
                Text(t)
                    .font(.callout)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(radius: 6)
                    .padding(.bottom, 18)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.toast)
        .onChange(of: model.fileName) { _, _ in phone.broadcastState() }
        .alert("Problem", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") { model.error = nil }
        } message: { Text(model.error ?? "") }
    }

    private var subtitle: String {
        var s: [String] = []
        if model.dirty { s.append("edited — \(model.modifiedIds.count) parameter\(model.modifiedIds.count == 1 ? "" : "s") changed") }
        if model.compare != nil { s.append("comparing with \(model.compareName)") }
        return s.joined(separator: " · ")
    }
}

// MARK: - Settings tree rows

struct GroupSection: View {
    @EnvironmentObject var model: AppModel
    let group: TreeGroup
    @State private var isOpen: Bool
    init(group: TreeGroup, expanded: Bool) { self.group = group; _isOpen = State(initialValue: expanded) }

    var body: some View {
        DisclosureGroup(isExpanded: $isOpen) {
            if isOpen { ForEach(group.params) { p in ParamRow(p: p).tag(p.dataId) } }
        } label: {
            HStack {
                Label(group.name, systemImage: "folder")
                Spacer()
                let mods = group.params.filter { model.modifiedIds.contains($0.dataId) }.count
                let difs = group.params.filter { model.diffs[$0.dataId] != nil }.count
                if mods > 0 { Badge(text: "\(mods)", color: .orange) }
                if difs > 0 && model.compare != nil { Badge(text: "\(difs)", color: .purple) }
                Text("\(group.params.count)").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .onChange(of: model.search.isEmpty && model.filter == .all) { _, collapsed in isOpen = !collapsed }
    }
}

struct Badge: View {
    let text: String; let color: Color
    var body: some View {
        Text(text).font(.caption2.bold()).foregroundStyle(.white)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(color, in: Capsule())
    }
}

struct ParamRow: View {
    @EnvironmentObject var model: AppModel
    let p: TuneFile.Parameter
    var icon: String? = nil
    var iconColor: Color? = nil

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon ?? (p.isTable ? "tablecells" : "slider.horizontal.3"))
                .foregroundStyle(iconColor ?? (p.isTable ? .orange : .secondary))
                .frame(width: 16)
            Text(model.displayName(p)).lineLimit(2).help(model.displayName(p))
                .foregroundStyle(p.readOnly ? .secondary : .primary)
            Spacer(minLength: 4)
            if model.modifiedIds.contains(p.dataId) { Circle().fill(.orange).frame(width: 7, height: 7).help("Edited") }
            if model.compare != nil, model.diffs[p.dataId] != nil { Circle().fill(.purple).frame(width: 7, height: 7).help("Differs from compared tune") }
            if model.unreadIds.contains(p.dataId) { Image(systemName: "questionmark.circle").foregroundStyle(.gray).help("Couldn't be read from the ECU") }
            if model.scaleCheckIds.contains(p.dataId) { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).help("Scaling is tune-specific — check against PCLink") }
            if let s = p.scalar {
                Text(TuneExport.num(s, dp: model.decimals(p.dataId)))
                    .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
            } else if p.isTable {
                Text("\(p.rowCount)×\(p.colCount)").font(.caption).foregroundStyle(.tertiary)
            }
        }
    }
}

// MARK: - Pages

struct Welcome: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var ecu: EcuManager
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "gauge.with.dots.needle.67percent").font(.system(size: 54)).foregroundStyle(.tint)
            Text("Tune workspace").font(.largeTitle.bold())
            Text(ecu.connected ? "ECU connected — read its tune, or open a tune file."
                               : "Open a tune file to explore its settings and tables. You can work offline.")
                .foregroundStyle(.secondary)
            HStack {
                Button("Open Tune…") { model.openPanel() }.controlSize(.large).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                Button("Read Tune from ECU") { ecu.readTune(into: .open) }
                    .controlSize(.large).disabled(!ecu.connected || ecu.reading)
                Button("Start learning") { model.showLearn = true }.controlSize(.large)
            }
            Label(ecu.connected ? "Link cable connected" : "No ECU cable detected",
                  systemImage: ecu.connected ? "cable.connector" : "cable.connector.slash")
                .font(.callout).foregroundStyle(ecu.connected ? Color.green : Color.secondary)
        }
    }
}

/// Progress while the tune is read off the ECU.
struct ReadingPanel: View {
    @EnvironmentObject var ecu: EcuManager
    var body: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 12) {
                Label("Reading tune from the ECU", systemImage: "arrow.down.doc").font(.title3.bold())
                ProgressView(value: ecu.progress)
                Text(ecu.step).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Text("Read-only — nothing is written to the ECU.").font(.caption).foregroundStyle(.tertiary)
                HStack { Spacer(); Button("Cancel") { ecu.cancel() }.keyboardShortcut(.cancelAction) }
            }
            .padding(20)
            .frame(width: 420)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .shadow(radius: 20)
        }
    }
}

struct Overview: View {
    @EnvironmentObject var model: AppModel
    private let cols = [GridItem(.adaptive(minimum: 210), spacing: 10)]

    var body: some View {
        if let t = model.tune {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text((model.fileName as NSString).deletingPathExtension).font(.largeTitle.bold())
                    if let sum = model.ecuReadSummary {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "arrow.down.doc.fill").font(.title2).foregroundStyle(.blue)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(model.isUnsavedECURead ? "Read from your ECU — not saved yet" : "Read from your ECU").font(.headline)
                                Text(sum).font(.callout).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if model.isUnsavedECURead { Button("Save as .pclx…") { model.saveAs() } }
                        }
                        .padding(12)
                        .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    }
                    HStack(spacing: 10) {
                        Stat(title: "ECU", value: "Link ID \(t.memory.linkID)", sub: "firmware \(t.memory.firmware)")
                        Stat(title: "Settings", value: "\(t.parameters.filter { !$0.readOnly }.count)",
                             sub: "\(t.parameters.filter { $0.isTable && !$0.readOnly }.count) tables")
                        Stat(title: "Edited", value: "\(model.modifiedIds.count)", sub: model.dirty ? "unsaved" : "saved", tint: model.modifiedIds.isEmpty ? nil : .orange)
                        Stat(title: "Differences", value: model.compare == nil ? "—" : "\(model.diffs.count)",
                             sub: model.compare == nil ? "no comparison" : model.compareName, tint: model.compare == nil ? nil : .purple)
                    }

                    if !model.mainTables.isEmpty {
                        Text("Main tables").font(.title3.bold())
                        LazyVGrid(columns: cols, alignment: .leading, spacing: 10) {
                            ForEach(model.mainTables, id: \.self) { id in
                                Button { model.selectedId = id } label: { TableCard(id: id) }.buttonStyle(.plain)
                            }
                        }
                    }

                    compareSection

                    Text("Export").font(.title3.bold())
                    HStack {
                        Button { model.exportMarkdown() } label: { Label("Export for AI (Markdown)", systemImage: "doc.text") }
                        Button { model.copyTuneForAI() } label: { Label("Copy for AI", systemImage: "doc.on.clipboard") }
                        Button { model.exportJSON() } label: { Label("JSON", systemImage: "curlybraces") }
                        Button { model.exportXML() } label: { Label("Decrypted XML", systemImage: "chevron.left.forwardslash.chevron.right") }
                    }
                    Text("The AI export lists every setting by name with its units and every table with its RPM / load axes, so you can paste it into ChatGPT, Claude, etc. and ask about your tune.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                .padding(24)
            }
        }
    }

    @ViewBuilder private var compareSection: some View {
        Text("Compare").font(.title3.bold())
        if model.compare == nil {
            HStack {
                Text("Open a second tune to see every setting and table cell that differs.").foregroundStyle(.secondary)
                Button("Compare With…") { model.openComparePanel() }
            }
        } else {
            let items = model.diffs.values.sorted {
                (model.category($0.dataId), model.name($0.dataId)) < (model.category($1.dataId), model.name($1.dataId))
            }
            HStack {
                Text("\(items.count) parameters differ from **\(model.compareName)**")
                Spacer()
                Button("Show only differences") { model.filter = .diffs }
                Button("Report…") { model.exportComparison() }
                Button("Close") { model.closeCompare() }
            }
            VStack(spacing: 0) {
                ForEach(items.prefix(60)) { it in
                    Button { model.selectedId = it.dataId } label: {
                        HStack {
                            Text(model.name(it.dataId)).lineLimit(1)
                            Text(model.category(it.dataId)).foregroundStyle(.secondary).font(.caption)
                            Spacer()
                            Text(diffText(it)).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 5).padding(.horizontal, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Divider()
                }
                if items.count > 60 {
                    Text("…and \(items.count - 60) more — use the Diffs filter in the sidebar").font(.caption).foregroundStyle(.secondary).padding(6)
                }
            }
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func diffText(_ it: TuneDiff.Item) -> String {
        let dp = model.decimals(it.dataId)
        switch it.kind {
        case .scalar: return "\(it.a.map { TuneExport.num($0, dp: dp) } ?? "—") → \(it.b.map { TuneExport.num($0, dp: dp) } ?? "—")"
        case .table: return "\(it.changedCells)/\(it.totalCells) cells, max Δ \(TuneExport.num(it.maxAbsDelta, dp: dp))"
        case .onlyInA: return "only in this tune"
        case .onlyInB: return "only in compared"
        }
    }
}

struct Stat: View {
    let title: String, value: String, sub: String
    var tint: Color? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title.uppercased()).font(.caption2.bold()).foregroundStyle(.secondary)
            Text(value).font(.title2.bold()).foregroundStyle(tint ?? .primary)
            Text(sub).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct TableCard: View {
    @EnvironmentObject var model: AppModel
    let id: Int
    var body: some View {
        let ax = model.axes(id)
        HStack(spacing: 10) {
            Image(systemName: "tablecells.fill").font(.title2).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.name(id)).font(.headline).lineLimit(1)
                Text("\(ax.y.map { short($0.source) } ?? "?") × \(ax.x.map { short($0.source) } ?? "?")")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if model.modifiedIds.contains(id) { Circle().fill(.orange).frame(width: 7, height: 7) }
            if model.diffs[id] != nil && model.compare != nil { Circle().fill(.purple).frame(width: 7, height: 7) }
        }
        .padding(10)
        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
    }
    private func short(_ s: String) -> String { s.replacingOccurrences(of: "Engine Speed", with: "RPM") }
}

// MARK: - Parameter page

struct ParameterPage: View {
    @EnvironmentObject var model: AppModel
    let id: Int

    var body: some View {
        if let p = model.tune?.parameter(id) {
            VStack(alignment: .leading, spacing: 12) {
                header(p)
                if p.scalar != nil {
                    ScrollView { ScalarEditor(id: id).frame(maxWidth: 560, alignment: .leading) }
                } else if !p.rows.isEmpty {
                    TableEditor(id: id)
                } else {
                    Text("This parameter has no editable value.").foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func header(_ p: TuneFile.Parameter) -> some View {
        let ax = model.axes(id)
        return HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.name(id)).font(.title3.bold())
                HStack(spacing: 8) {
                    Text(model.category(id))
                    if !model.unit(id).isEmpty { Text("· \(model.unit(id))") }
                    if p.isTable, let x = ax.x { Text("· X: \(x.title)") }
                    if p.isTable, let y = ax.y { Text("· Y: \(y.title)") }
                    Text(verbatim: "· D\(id)").font(.system(.body, design: .monospaced))
                }
                .font(.callout).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    if p.readOnly { Badge(text: "READ-ONLY", color: .gray) }
                    if model.modifiedIds.contains(id) { Badge(text: "EDITED", color: .orange) }
                    if model.compare != nil && model.diffs[id] != nil { Badge(text: "DIFFERS", color: .purple) }
                    if model.unreadIds.contains(id) { Badge(text: "NOT READ FROM ECU — template value", color: .gray) }
                    if model.scaleCheckIds.contains(id) { Badge(text: "CHECK SCALING", color: .orange) }
                }
            }
            Spacer()
            HStack {
                if model.modifiedIds.contains(id) {
                    Button { model.revert(id) } label: { Label("Revert", systemImage: "arrow.counterclockwise") }
                }
                Button { model.copyParamForAI(id) } label: { Label("Copy for AI", systemImage: "doc.on.clipboard") }
            }
            .controlSize(.small)
        }
    }
}

struct ScalarEditor: View {
    @EnvironmentObject var model: AppModel
    let id: Int
    @State private var text = ""

    var body: some View {
        let p = model.tune?.parameter(id)
        let dp = model.decimals(id)
        let lim = model.limits(id)
        VStack(alignment: .leading, spacing: 14) {
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        TextField("value", text: $text)
                            .textFieldStyle(.roundedBorder)
                            .font(.title2.monospaced())
                            .frame(width: 170)
                            .onSubmit(commit)
                            .disabled(p?.readOnly == true)
                        Stepper("", onIncrement: { bump(1) }, onDecrement: { bump(-1) })
                            .labelsHidden().disabled(p?.readOnly == true)
                        Text(model.unit(id)).foregroundStyle(.secondary)
                        Button("Set", action: commit).keyboardShortcut(.defaultAction).disabled(p?.readOnly == true)
                    }
                    if lim.min != nil || lim.max != nil {
                        Text("Allowed range: \(lim.min.map { TuneExport.num($0) } ?? "–") … \(lim.max.map { TuneExport.num($0) } ?? "–")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(8)
            } label: { Text("Value") }

            if model.modifiedIds.contains(id), let o = model.original(id)?.scalar {
                HStack {
                    Text("Original value: **\(TuneExport.num(o, dp: dp))**")
                    Button("Revert") { model.revert(id) }
                }
            }
            if let b = model.compared(id)?.scalar {
                HStack {
                    Text("In \(model.compareName): **\(TuneExport.num(b, dp: dp))**")
                    if b != p?.scalar {
                        Image(systemName: "circle.fill").foregroundStyle(.purple).font(.caption2)
                        Button("Use this value") { model.takeFromCompare(id) }
                    }
                }
            }
            Text("Option and mode settings are stored as numeric codes (0, 1, 2…), the same as PCLink stores them.")
                .font(.caption).foregroundStyle(.tertiary)
        }
        .onAppear(perform: sync)
        .onChange(of: model.revision) { _, _ in sync() }
    }

    private func sync() {
        if let v = model.tune?.parameter(id)?.scalar { text = TuneExport.num(v, dp: model.decimals(id)) }
    }
    private func commit() {
        if let v = Double(text.trimmingCharacters(in: .whitespaces)) { model.apply(id, [(.scalar, v)]) }
        sync()
    }
    private func bump(_ dir: Double) {
        let cur = model.tune?.parameter(id)?.scalar ?? 0
        model.apply(id, [(.scalar, cur + dir * model.step(id))])
    }
}
