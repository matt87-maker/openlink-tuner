import SwiftUI
import AppKit
import Charts
import UniformTypeIdentifiers

/// Tuning-software style table editor: axis headers, heat map, range selection,
/// type-to-edit, +/− stepping, scale, interpolate, smooth, copy/paste, compare.
struct TableEditor: View {
    @EnvironmentObject var model: AppModel
    let id: Int

    enum Mode: String, CaseIterable, Identifiable { case values = "This tune", other = "Compared", delta = "Difference"; var id: String { rawValue } }

    @State private var anchor = CellRef(r: 0, c: 0)
    @State private var cursor = CellRef(r: 0, c: 0)
    @State private var buffer: String? = nil        // in-cell typing
    @State private var replaceOnType = false
    @State private var mode: Mode = .values
    @State private var showUnused = false
    @State private var showGraph = false
    @State private var setText = ""
    @State private var stepText = ""
    @State private var pctText = "5"
    @FocusState private var gridFocused: Bool
    @EnvironmentObject private var live: LiveEngine
    @State private var tunable: (fuel: Bool, ign: Bool) = (false, false)
    @State private var helperOp: String?          // boost_correct / warmup_correct / accel_correct
    @State private var analysing = false

    private let cw: CGFloat = 54, ch: CGFloat = 22, hw: CGFloat = 70, hh: CGFloat = 26

    // MARK: data

    private var p: TuneFile.Parameter? { _ = model.revision; return model.tune?.parameter(id) }
    private var b: TuneFile.Parameter? { model.compared(id) }
    private var axes: (x: TableAxis?, y: TableAxis?) { model.axes(id) }
    private var fullRows: Int { p?.rows.count ?? 0 }
    private var fullCols: Int { p?.rows.first?.count ?? 0 }
    private var nr: Int { showUnused ? fullRows : min(fullRows, axes.y?.active ?? fullRows) }
    private var nc: Int { showUnused ? fullCols : min(fullCols, axes.x?.active ?? fullCols) }
    private var hasHiddenCells: Bool { nr < fullRows || nc < fullCols }

    private var rect: (r0: Int, r1: Int, c0: Int, c1: Int) {
        (min(anchor.r, cursor.r), max(anchor.r, cursor.r), min(anchor.c, cursor.c), max(anchor.c, cursor.c))
    }
    private var selected: [CellRef] {
        let s = rect
        return (s.r0...s.r1).flatMap { r in (s.c0...s.c1).map { CellRef(r: r, c: $0) } }
    }
    private func isSelected(_ r: Int, _ c: Int) -> Bool {
        let s = rect; return r >= s.r0 && r <= s.r1 && c >= s.c0 && c <= s.c1
    }
    private func value(_ r: Int, _ c: Int) -> Double { p?.rows[safe: r]?[safe: c] ?? 0 }
    private func valueB(_ r: Int, _ c: Int) -> Double? { b?.rows[safe: r]?[safe: c] }
    private func shown(_ r: Int, _ c: Int) -> Double? {
        switch mode {
        case .values: return value(r, c)
        case .other: return valueB(r, c)
        case .delta: return valueB(r, c).map { $0 - value(r, c) }
        }
    }
    private var visibleValues: [Double] {
        (0..<nr).flatMap { r in (0..<nc).compactMap { shown(r, $0) } }
    }
    private var step: Double { Double(stepText) ?? model.step(id) }

    // MARK: body

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            toolbar
            if showGraph { graph } else { grid }
            statusBar
        }
        .onAppear {
            if let t = model.tune {
                let tables = LogAnalysis.tables(t, model.catalog)
                tunable = (tables.fuel.contains { $0.id == id }, tables.ign.contains { $0.id == id })
                let helpers = LogAnalysis.helperTables(t, model.catalog)
                helperOp = helpers.boost.contains { $0.id == id } ? "boost_correct"
                    : helpers.warmup.contains { $0.id == id } ? "warmup_correct"
                    : helpers.accel.contains { $0.id == id } ? "accel_correct" : nil
            }
            stepText = TuneExport.num(model.step(id))
            gridFocused = true
        }
    }

    // MARK: toolbar

    private var toolbar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                TextField("value", text: $setText).frame(width: 64).onSubmit(setSelection)
                Button("Set", action: setSelection).help("Set all selected cells to this value")
                Divider().frame(height: 18)
                Button { adjust(-1) } label: { Image(systemName: "minus") }.help("Decrease selection by step  ( - )")
                TextField("step", text: $stepText).frame(width: 46).help("Step size for + / −")
                Button { adjust(1) } label: { Image(systemName: "plus") }.help("Increase selection by step  ( + )")
                Divider().frame(height: 18)
                TextField("%", text: $pctText).frame(width: 40)
                Button("Scale %") { scale() }.help("Multiply selection by (1 + %/100). Use a negative % to reduce.")
                Divider().frame(height: 18)
                Button { interpolate(horizontal: true) } label: { Label("Interp", systemImage: "arrow.left.and.right") }
                    .help("Interpolate across each selected row (axis-weighted)")
                Button { interpolate(horizontal: false) } label: { Label("Interp", systemImage: "arrow.up.and.down") }
                    .help("Interpolate down each selected column (axis-weighted)")
                Button("Smooth") { smooth() }.help("Average each selected cell with its neighbours")
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                if model.compare != nil {
                    Picker("", selection: $mode) { ForEach(Mode.allCases) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented).frame(width: 290).labelsHidden()
                    Button("Copy selection from compared") { model.takeFromCompare(id, cells: selected) }
                        .disabled(b == nil)
                }
                if tunable.fuel || tunable.ign || helperOp != nil { autoTuneControls }
                Spacer(minLength: 0)
                if hasHiddenCells || showUnused {
                    Toggle("Show unused cells", isOn: $showUnused).toggleStyle(.checkbox)
                        .help("Breakpoints past the configured axis size aren't used by the ECU")
                }
                Picker("", selection: $showGraph) {
                    Image(systemName: "tablecells").tag(false)
                    Image(systemName: "chart.xyaxis.line").tag(true)
                }
                .pickerStyle(.segmented).frame(width: 90).labelsHidden()
                Menu {
                    Button("Copy selection (⌘C)") { copySelection() }
                    Button("Paste at selection (⌘V)") { pasteFromClipboard() }
                    Button("Select all") { selectAll() }
                    Divider()
                    Button("Revert table to original") { model.revert(id) }.disabled(!model.modifiedIds.contains(id))
                    Button("Copy whole table from compared") { model.takeFromCompare(id) }.disabled(b == nil)
                    Divider()
                    Button("Copy table for AI") { model.copyParamForAI(id) }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).frame(width: 34)
            }
        }
        .controlSize(.small)
        .disabled(p?.readOnly == true && model.compare == nil)
    }

    // MARK: grid

    private struct Range { let lo: Double; let hi: Double; let maxAbs: Double }
    private var range: Range {
        let v = visibleValues
        return Range(lo: v.min() ?? 0, hi: v.max() ?? 0, maxAbs: v.map { abs($0) }.max() ?? 0)
    }

    private var grid: some View {
        let rng = range
        return ScrollView([.horizontal, .vertical]) {
            ZStack(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 0) {
                        corner
                        ForEach(0..<nc, id: \.self) { c in colHeader(c) }
                    }
                    ForEach(0..<nr, id: \.self) { r in
                        HStack(spacing: 0) {
                            rowHeader(r)
                            ForEach(0..<nc, id: \.self) { c in cell(r, c, rng) }
                        }
                    }
                }
                selectionOutline
                liveCellOutline
            }
            .contentShape(Rectangle())
            .gesture(dragSelect)
            .simultaneousGesture(TapGesture(count: 2).onEnded { beginEdit() })
            .padding(1)
        }
        .frame(minHeight: 200, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(gridFocused ? Color.accentColor.opacity(0.6) : .secondary.opacity(0.25)))
        .focusable()
        .focusEffectDisabled()
        .focused($gridFocused)
        .onKeyPress(phases: .down) { handleKey($0) }
        .onCopyCommand { copySelection(); return [] }
        .onPasteCommand(of: [.plainText, .utf8PlainText]) { _ in pasteFromClipboard() }
    }

    private var corner: some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text(axes.x.map { short($0.source) } ?? "").font(.system(size: 11)).foregroundStyle(.secondary)
            Text(axes.y.map { short($0.source) } ?? "").font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .frame(width: hw, height: hh, alignment: .trailing)
        .padding(.trailing, 2)
        .background(Color.secondary.opacity(0.18))
    }

    private func short(_ s: String) -> String {
        s.replacingOccurrences(of: "Engine Speed", with: "RPM")
         .replacingOccurrences(of: "Manifold Absolute Pressure (MAP)", with: "MAP")
         .replacingOccurrences(of: "Gauge Pressure (MGP)", with: "MGP")
         .replacingOccurrences(of: "Engine Coolant Temperature (ECT)", with: "ECT")
         .replacingOccurrences(of: "Inlet Air Temperature (IAT)", with: "IAT")
    }

    private func colHeader(_ c: Int) -> some View {
        let txt = axes.x.map { c < $0.values.count ? TuneExport.num($0.values[c]) : "" } ?? "\(c + 1)"
        let hot = c >= rect.c0 && c <= rect.c1
        return Text(txt)
            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
            .frame(width: cw, height: hh)
            .background(hot ? Color.accentColor.opacity(0.35) : Color.secondary.opacity(0.18))
            .overlay(Rectangle().stroke(Color.black.opacity(0.25), lineWidth: 0.5))
            .opacity(c >= (axes.x?.active ?? Int.max) ? 0.45 : 1)
    }

    private func rowHeader(_ r: Int) -> some View {
        let txt = axes.y.map { r < $0.values.count ? TuneExport.num($0.values[r]) : "" } ?? "\(r + 1)"
        let hot = r >= rect.r0 && r <= rect.r1
        return Text(txt)
            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
            .frame(width: hw, height: ch, alignment: .trailing)
            .padding(.trailing, 0)
            .background(hot ? Color.accentColor.opacity(0.35) : Color.secondary.opacity(0.18))
            .overlay(Rectangle().stroke(Color.black.opacity(0.25), lineWidth: 0.5))
            .opacity(r >= (axes.y?.active ?? Int.max) ? 0.45 : 1)
    }

    @ViewBuilder
    private func cell(_ r: Int, _ c: Int, _ rng: Range) -> some View {
        let isCursor = cursor == CellRef(r: r, c: c)
        let v = shown(r, c)
        let text: String = {
            if isCursor, let buf = buffer { return buf + "▏" }
            guard let v else { return "—" }
            return (mode == .delta && v > 0 ? "+" : "") + TuneExport.num(v, dp: model.decimals(id))
        }()
        let unused = r >= (axes.y?.active ?? Int.max) || c >= (axes.x?.active ?? Int.max)
        Text(text)
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(mode == .delta || v == nil ? Color.primary : Color.black)
            .frame(width: cw, height: ch)
            .background(cellColor(v, rng))
            .overlay(isSelected(r, c) ? Color.accentColor.opacity(buffer != nil && isCursor ? 0.45 : 0.28) : Color.clear)
            .overlay(Rectangle().stroke(Color.black.opacity(0.22), lineWidth: 0.5))
            .overlay(alignment: .topLeading) {
                if model.isCellModified(id, r, c) {
                    Circle().fill(Color.orange).frame(width: 5, height: 5).padding(2)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let k = correction(r, c) {
                    Text(CopilotPlan.signed(k.percent) + (helperOp == "boost_correct" ? "DC" : "%"))
                        .font(.system(size: 9, weight: .bold).monospacedDigit())
                        .foregroundStyle(k.percent >= 0 ? Color.orange : Color.blue)
                        .padding(.horizontal, 2).background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 2))
                        .help(tunable.fuel
                              ? String(format: "Logged λ %.3f vs target %.3f%@ · %d samples", k.measured, k.target, abs(k.trim) > 0.05 ? String(format: ", closed-loop trim %+.1f%%", k.trim) : "", Int(k.weight.rounded()))
                              : helperOp == "boost_correct" ? String(format: "Boost %.1f kPa off target · %d samples", k.target, Int(k.weight.rounded()))
                              : helperOp == "accel_correct" ? "\(Int(k.weight)) tip-in\(k.weight == 1 ? "" : "s") off target at this RPM"
                              : String(format: "%d cold samples", Int(k.weight.rounded())))
                } else if let k = knockCell(r, c) {
                    Text("K\(k.events)")
                        .font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 2).background(Color.red, in: RoundedRectangle(cornerRadius: 2))
                        .help("\(k.events) knock event\(k.events == 1 ? "" : "s") logged here" + (k.maxRetard > 0 ? ", up to \(TuneExport.num(k.maxRetard))° retard" : ""))
                }
            }
            .overlay(alignment: .topTrailing) {
                if mode == .values, b != nil, let p, TuneDiff.cellDiffers(p, b, r, c) {
                    Triangle().fill(Color.purple).frame(width: 7, height: 7)
                }
            }
            .opacity(unused ? 0.45 : 1)
    }

    // MARK: auto-tune from logs

    /// The analysis still describes this table (it hasn't been corrected or edited since).
    private var analysisCurrent: Bool { model.autoTuneBase[id] == nil || model.autoTuneBase[id] == p?.rows }

    /// The correction map shown on this table: fuel, or a boost / warm-up / accel helper map.
    private var overlayMap: [[Int]: LogAnalysis.Correction]? {
        guard analysisCurrent, let a = model.autoTune else { return nil }
        if tunable.fuel { return a.corrections[id] }
        switch helperOp {
        case "boost_correct": return a.boostDuty[id]
        case "warmup_correct": return a.warmup[id]
        case "accel_correct": return a.accel[id]
        default: return nil
        }
    }

    private var correctOp: String? { tunable.fuel ? "lambda_correct" : helperOp }

    private func correction(_ r: Int, _ c: Int) -> LogAnalysis.Correction? {
        guard mode == .values, let m = overlayMap, let k = m[[r, c]] ?? (helperOp == "accel_correct" ? m[[0, c]] : nil),
              abs(k.percent) >= (helperOp == "boost_correct" ? 0.1 : 0.5) else { return nil }
        if helperOp == "accel_correct" && value(r, c) == 0 { return nil }   // a % change does nothing to 0
        return k
    }

    private func knockCell(_ r: Int, _ c: Int) -> LogAnalysis.KnockCell? {
        guard mode == .values, analysisCurrent else { return nil }
        return model.autoTune?.knock[id]?[[r, c]]
    }

    /// Cells the Correct button would change (rounded to the table's precision).
    private var correctableCells: Int {
        guard let op = correctOp, overlayMap != nil, let tune = model.tune else { return 0 }
        return CopilotPlanner(tune: tune, catalog: model.catalog, analysis: model.autoTune).plan(CopilotChange(id: id, op: op)).edits.count
    }

    private var autoTuneControls: some View {
        HStack(spacing: 6) {
            Menu {
                Button("Analyse Logs…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.commaSeparatedText, .plainText]; panel.allowsMultipleSelection = true
                    panel.message = "Choose data logs to tune this table from"
                    if panel.runModal() == .OK { analyse(panel.urls) }
                }
                let recent = live.logs.list().prefix(8)
                if !recent.isEmpty {
                    Section("Recent recordings") {
                        ForEach(recent) { info in Button(info.id) { analyse([live.logs.folder.appendingPathComponent(info.id)]) } }
                    }
                }
                Divider()
                Toggle("Live Auto-tune While Driving", isOn: $live.liveTune)
                    .disabled(!live.connected && !live.liveTune)
                if model.autoTune != nil {
                    Divider()
                    Button("Clear Log Analysis") { model.autoTune = nil; model.autoTuneLogs = []; model.autoTuneBase = [:] }
                }
            } label: {
                if analysing { ProgressView().controlSize(.mini) }
                else if live.liveTune { Label("Live · \(model.autoTuneLogs.first.map { $0.replacingOccurrences(of: "Live session ", with: "") } ?? "starting")", systemImage: "dot.radiowaves.left.and.right") }
                else { Label("Auto-tune", systemImage: "wand.and.stars") }
            }
            .fixedSize()
            .help(model.autoTuneLogs.isEmpty ? "Correct this table from data logs" : "Analysed: " + model.autoTuneLogs.joined(separator: ", "))
            if let op = correctOp, case let n = correctableCells, n > 0 {
                Button(selected.count > 1 ? "Correct selection" : "Correct \(n) cells") { applyAutoTune(op: op, value: nil) }
                    .buttonStyle(.borderedProminent)
                    .help("Apply the logged lambda corrections (max ±15 % per pass). Undo with ⌘Z.")
            }
            if tunable.ign, analysisCurrent, let k = model.autoTune?.knock[id], !k.isEmpty {
                Button(selected.count > 1 ? "Pull 2° in selection" : "Pull 2° where it knocked") { applyAutoTune(op: "knock_retard", value: 2) }
                    .help("Retard knocking cells 2° and their neighbours 1°. Undo with ⌘Z.")
            }
        }
    }

    private func analyse(_ urls: [URL]) {
        guard !urls.isEmpty, let tune = model.tune else { return }
        analysing = true
        Task { @MainActor in
            defer { analysing = false }
            do {
                let logs = try await Task.detached(priority: .userInitiated) {
                    try urls.map { url -> (name: String, table: LogTable) in
                        let t = LogTable(csv: try String(contentsOf: url, encoding: .utf8))
                        guard !t.time.isEmpty else { throw CopilotError("No samples in \(url.lastPathComponent)") }
                        return (url.lastPathComponent, t)
                    }
                }.value
                let analysis = LogAnalysis(logs: logs, tune: tune, catalog: model.catalog)
                model.autoTune = analysis
                model.autoTuneLogs = logs.map(\.name)
                model.autoTuneBase = Dictionary(uniqueKeysWithValues: analysis.tableIDs.compactMap { k in tune.parameter(k).map { (k, $0.rows) } })
                let cells = analysis.corrections[id]?.count ?? 0, knock = analysis.knock[id]?.count ?? 0
                let helper = helperOp == "boost_correct" ? analysis.boostDuty[id]?.count : helperOp == "warmup_correct" ? analysis.warmup[id]?.count : helperOp == "accel_correct" ? analysis.accel[id]?.count : nil
                model.flash(tunable.fuel ? (cells > 0 ? "Auto-tune: \(cells) cells have enough data" : "No usable warm, steady lambda data for this table")
                            : tunable.ign ? (knock > 0 ? "Knock logged in \(knock) cells" : "No knock in these logs")
                            : (helper ?? 0) > 0 ? "Corrections for \(helper!) cells" : "No usable data for this table in these logs")
            } catch { model.error = error.localizedDescription }
        }
    }

    private func applyAutoTune(op: String, value: Double?) {
        guard let tune = model.tune else { return }
        var change = CopilotChange(id: id, op: op, value: value)
        if selected.count > 1, let x = axes.x, let y = axes.y {
            let s = rect
            change.x = [x.values[s.c0], x.values[s.c1]]; change.y = [y.values[s.r0], y.values[s.r1]]
        }
        let plan = CopilotPlanner(tune: tune, catalog: model.catalog, blocked: model.unreadIds.union(model.scaleCheckIds), analysis: model.autoTune).plan(change)
        if let problem = plan.problem { model.flash(problem); return }
        model.apply(id, plan.edits.map { (.cell($0.row, $0.col), $0.new) },
                    label: (op == "knock_retard" ? "Pulled timing in " : "Corrected ") + "\(plan.edits.count) cells · ⌘Z to undo")
        model.saveVersion(note: (op == "knock_retard" ? "Pulled timing where it knocked" : "Auto-tune") + " · \(model.name(id)), \(plan.edits.count) cells")
    }

    /// The cell the engine is in right now, from live ECU data.
    private var liveCell: CellRef? {
        guard live.connected, let x = axes.x, let y = axes.y else { return nil }
        let v = live.latest
        func input(_ a: TableAxis) -> Double? {
            let s = (a.source + a.unit).lowercased()
            if s.contains("gauge") || s.contains("mgp") { return v[1091] ?? v[1001].map { $0 - (v[1051] ?? 101.3) } }
            if s.contains("speed") || s.contains("rpm") { return v[1000] }
            if s.contains("map") || s.contains("absolute") { return v[1001] }
            if s.contains("throttle") || s.contains("tp") { return v[1078] }
            if s.contains("coolant") || s.contains("ect") { return v[1004] }
            if s.contains("air temp") || s.contains("iat") { return v[1011] }
            return nil
        }
        guard let xv = input(x), let yv = input(y) else { return nil }
        let c = CopilotPlanner.nearest(x, count: min(nc, x.values.count), xv), r = CopilotPlanner.nearest(y, count: min(nr, y.values.count), yv)
        return CellRef(r: r, c: c)
    }

    @ViewBuilder private var liveCellOutline: some View {
        if let cell = liveCell {
            RoundedRectangle(cornerRadius: 3)
                .stroke(Color.yellow, lineWidth: 2.5)
                .frame(width: cw, height: ch)
                .offset(x: hw + CGFloat(cell.c) * cw, y: hh + CGFloat(cell.r) * ch)
                .allowsHitTesting(false)
                .animation(.easeOut(duration: 0.15), value: cell)
        }
    }

    private var selectionOutline: some View {
        let s = rect
        return Rectangle()
            .stroke(Color.accentColor, lineWidth: 2)
            .frame(width: CGFloat(s.c1 - s.c0 + 1) * cw, height: CGFloat(s.r1 - s.r0 + 1) * ch)
            .offset(x: hw + CGFloat(s.c0) * cw, y: hh + CGFloat(s.r0) * ch)
            .allowsHitTesting(false)
    }

    private func cellColor(_ v: Double?, _ rng: Range) -> Color {
        guard let v else { return .clear }
        if mode == .delta {
            if abs(v) < 1e-9 { return .clear }
            let t = min(1, abs(v) / max(rng.maxAbs, 1e-9))
            return (v > 0 ? Color.red : Color.blue).opacity(0.15 + 0.5 * t)
        }
        guard rng.hi > rng.lo else { return Color.green.opacity(0.18) }
        let t = (v - rng.lo) / (rng.hi - rng.lo)
        return Color(nsColor: heatColor(t))
    }

    // MARK: selection gestures

    private func cellAt(_ pt: CGPoint) -> CellRef? {
        let c = Int(floor((pt.x - hw) / cw)), r = Int(floor((pt.y - hh) / ch))
        return CellRef(r: max(-1, min(r, nr - 1)), c: max(-1, min(c, nc - 1)))
    }

    private var dragSelect: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { g in
                gridFocused = true
                commitBuffer()
                guard let start = cellAt(g.startLocation), let now = cellAt(g.location) else { return }
                if start.r < 0 && start.c < 0 { selectAll(); return }                // corner
                if start.r < 0 {                                                     // column header(s)
                    anchor = CellRef(r: 0, c: max(0, start.c)); cursor = CellRef(r: nr - 1, c: max(0, now.c)); return
                }
                if start.c < 0 {                                                     // row header(s)
                    anchor = CellRef(r: max(0, start.r), c: 0); cursor = CellRef(r: max(0, now.r), c: nc - 1); return
                }
                if !(NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags).contains(.shift) {   // shift-click extends from the anchor
                    anchor = CellRef(r: max(0, start.r), c: max(0, start.c))
                }
                cursor = CellRef(r: max(0, now.r), c: max(0, now.c))
            }
    }

    private func selectAll() {
        anchor = CellRef(r: 0, c: 0); cursor = CellRef(r: max(0, nr - 1), c: max(0, nc - 1))
    }

    // MARK: keyboard

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        let shift = press.modifiers.contains(.shift)
        if press.modifiers.contains(.command) { return .ignored }
        switch press.key {
        case .upArrow: commitBuffer(); move(-1, 0, shift); return .handled
        case .downArrow: commitBuffer(); move(1, 0, shift); return .handled
        case .leftArrow: commitBuffer(); move(0, -1, shift); return .handled
        case .rightArrow: commitBuffer(); move(0, 1, shift); return .handled
        case .return:
            if buffer != nil { commitBuffer() } else { beginEdit() }
            return .handled
        case .escape:
            if buffer != nil { buffer = nil } else { anchor = cursor }
            return .handled
        case .delete:
            if var b = buffer { if replaceOnType { b = "" ; replaceOnType = false } else if !b.isEmpty { b.removeLast() }; buffer = b }
            return .handled
        case .tab: commitBuffer(); move(0, shift ? -1 : 1, false); return .handled
        default: break
        }
        guard let chr = press.characters.first else { return .ignored }
        if buffer != nil {
            if chr.isNumber || chr == "." || (chr == "-" && (replaceOnType || buffer!.isEmpty)) {
                buffer = (replaceOnType ? "" : buffer!) + String(chr); replaceOnType = false
                return .handled
            }
            return .ignored
        }
        if chr.isNumber || chr == "." {
            guard p?.readOnly == false, mode == .values else { return .ignored }
            buffer = String(chr); replaceOnType = false
            return .handled
        }
        if chr == "+" || chr == "=" { adjust(shift && chr == "=" ? 10 : 1); return .handled }
        if chr == "-" || chr == "_" { adjust(chr == "_" ? -10 : -1); return .handled }
        if chr == "*" { scale(); return .handled }
        if chr == "h" || chr == "H" { interpolate(horizontal: true); return .handled }
        if chr == "v" || chr == "V" { interpolate(horizontal: false); return .handled }
        if chr == "s" || chr == "S" { smooth(); return .handled }
        return .ignored
    }

    private func move(_ dr: Int, _ dc: Int, _ extend: Bool) {
        cursor = CellRef(r: min(max(0, cursor.r + dr), max(0, nr - 1)), c: min(max(0, cursor.c + dc), max(0, nc - 1)))
        if !extend { anchor = cursor }
    }

    private func beginEdit() {
        guard p?.readOnly == false, mode == .values else { return }
        buffer = TuneExport.num(value(cursor.r, cursor.c), dp: model.decimals(id))
        replaceOnType = true
        gridFocused = true
    }

    private func commitBuffer() {
        guard let buf = buffer else { return }
        buffer = nil
        guard let v = Double(buf.trimmingCharacters(in: .whitespaces)) else { return }
        model.apply(id, selected.map { (.cell($0.r, $0.c), v) })
    }

    // MARK: operations

    private func setSelection() {
        guard let v = Double(setText.trimmingCharacters(in: .whitespaces)) else { return }
        model.apply(id, selected.map { (.cell($0.r, $0.c), v) }, label: "Set \(selected.count) cells to \(TuneExport.num(v))")
        gridFocused = true
    }

    private func adjust(_ times: Double) {
        let d = step * times
        model.apply(id, selected.map { (.cell($0.r, $0.c), value($0.r, $0.c) + d) })
    }

    private func scale() {
        guard let pct = Double(pctText) else { return }
        let f = 1 + pct / 100
        model.apply(id, selected.map { (.cell($0.r, $0.c), value($0.r, $0.c) * f) },
                    label: "Scaled \(selected.count) cells by \(pct > 0 ? "+" : "")\(TuneExport.num(pct))%")
    }

    /// Linear interpolation between the selection's edges, weighted by axis breakpoints.
    private func interpolate(horizontal: Bool) {
        let s = rect
        var ch: [(EditTarget, Double)] = []
        func pos(_ axis: TableAxis?, _ i: Int) -> Double {
            guard let a = axis, i < a.values.count else { return Double(i) }
            return a.values[i]
        }
        if horizontal {
            guard s.c1 > s.c0 else { return }
            for r in s.r0...s.r1 {
                let x0 = pos(axes.x, s.c0), x1 = pos(axes.x, s.c1)
                let v0 = value(r, s.c0), v1 = value(r, s.c1)
                for c in (s.c0 + 1)..<s.c1 {
                    let t = x1 != x0 ? (pos(axes.x, c) - x0) / (x1 - x0) : Double(c - s.c0) / Double(s.c1 - s.c0)
                    ch.append((.cell(r, c), v0 + (v1 - v0) * t))
                }
            }
        } else {
            guard s.r1 > s.r0 else { return }
            for c in s.c0...s.c1 {
                let y0 = pos(axes.y, s.r0), y1 = pos(axes.y, s.r1)
                let v0 = value(s.r0, c), v1 = value(s.r1, c)
                for r in (s.r0 + 1)..<s.r1 {
                    let t = y1 != y0 ? (pos(axes.y, r) - y0) / (y1 - y0) : Double(r - s.r0) / Double(s.r1 - s.r0)
                    ch.append((.cell(r, c), v0 + (v1 - v0) * t))
                }
            }
        }
        if ch.isEmpty { model.flash("Select at least 3 cells in a line to interpolate"); return }
        model.apply(id, ch, label: "Interpolated \(ch.count) cells")
    }

    private func smooth() {
        var ch: [(EditTarget, Double)] = []
        for cell in selected {
            var sum = 0.0, n = 0.0
            for dr in -1...1 { for dc in -1...1 {
                let r = cell.r + dr, c = cell.c + dc
                guard r >= 0, r < nr, c >= 0, c < nc else { continue }
                let w = (dr == 0 && dc == 0) ? 2.0 : 1.0
                sum += value(r, c) * w; n += w
            } }
            ch.append((.cell(cell.r, cell.c), sum / n))
        }
        model.apply(id, ch, label: "Smoothed \(ch.count) cells")
    }

    // MARK: clipboard (tab-separated, Excel/PCLink compatible)

    private func copySelection() {
        let s = rect
        let lines = (s.r0...s.r1).map { r in
            (s.c0...s.c1).map { TuneExport.num(shown(r, $0) ?? 0, dp: model.decimals(id)) }.joined(separator: "\t")
        }
        model.copy(lines.joined(separator: "\n"))
        model.flash("Copied \(selected.count) cells")
    }

    private func pasteFromClipboard() {
        guard let str = NSPasteboard.general.string(forType: .string) else { return }
        let rows = str.split(whereSeparator: \.isNewline).map {
            $0.split(whereSeparator: { $0 == "\t" || $0 == "," || $0 == " " }).compactMap { Double($0) }
        }.filter { !$0.isEmpty }
        guard !rows.isEmpty else { model.flash("Clipboard has no numbers"); return }
        let s = rect
        var ch: [(EditTarget, Double)] = []
        // a single value fills the whole selection; a block pastes from the top-left
        if rows.count == 1 && rows[0].count == 1 {
            ch = selected.map { (.cell($0.r, $0.c), rows[0][0]) }
        } else {
            for (i, row) in rows.enumerated() { for (j, v) in row.enumerated() {
                let r = s.r0 + i, c = s.c0 + j
                if r < nr && c < nc { ch.append((.cell(r, c), v)) }
            } }
        }
        model.apply(id, ch, label: "Pasted \(ch.count) cells")
    }

    // MARK: status bar

    private var statusBar: some View {
        let r = cursor.r, c = cursor.c
        var parts: [String] = []
        func axisText(_ a: TableAxis, _ i: Int) -> String {
            let n = short(a.source), u = a.unit
            return u.isEmpty || n == u ? "\(n) \(TuneExport.num(a.values[i]))" : "\(n) \(TuneExport.num(a.values[i])) \(u)"
        }
        if let x = axes.x, c < x.values.count { parts.append(axisText(x, c)) }
        if let y = axes.y, r < y.values.count { parts.append(axisText(y, r)) }
        let u = model.unit(id)
        parts.append("value \(TuneExport.num(value(r, c), dp: model.decimals(id)))\(u.isEmpty ? "" : " " + u)")
        if model.isCellModified(id, r, c), let o = model.original(id)?.rows[safe: r]?[safe: c] {
            parts.append("was \(TuneExport.num(o, dp: model.decimals(id)))")
        }
        if let vb = valueB(r, c) { parts.append("compared \(TuneExport.num(vb, dp: model.decimals(id)))") }
        let sel = selected.map { value($0.r, $0.c) }
        var selText = ""
        if sel.count > 1 {
            let avg = sel.reduce(0, +) / Double(sel.count)
            selText = "\(sel.count) cells · min \(TuneExport.num(sel.min()!, dp: 2)) · avg \(TuneExport.num(avg, dp: 2)) · max \(TuneExport.num(sel.max()!, dp: 2))"
        }
        return HStack {
            Text(parts.joined(separator: "  ·  "))
            Spacer()
            Text(selText)
        }
        .font(.system(size: 11, design: .monospaced))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 4)
    }

    // MARK: graph

    private var graph: some View {
        let xs = (0..<nc).map { c in axes.x.map { c < $0.values.count ? $0.values[c] : Double(c) } ?? Double(c) }
        let rowLabel: (Int) -> String = { r in axes.y.map { r < $0.values.count ? TuneExport.num($0.values[r]) : "\(r)" } ?? "row \(r + 1)" }
        return Chart {
            ForEach(0..<nr, id: \.self) { r in
                ForEach(0..<nc, id: \.self) { c in
                    if let v = shown(r, c) {
                        LineMark(x: .value(axes.x?.source ?? "X", xs[c]), y: .value("Value", v),
                                 series: .value("Row", rowLabel(r)))
                            .foregroundStyle(by: .value("Row", rowLabel(r)))
                            .interpolationMethod(.linear)
                        if isSelected(r, c) {
                            PointMark(x: .value(axes.x?.source ?? "X", xs[c]), y: .value("Value", v)).symbolSize(20)
                        }
                    }
                }
            }
            if nr == 1, mode == .values, b != nil {
                ForEach(0..<nc, id: \.self) { c in
                    if let vb = valueB(0, c) {
                        LineMark(x: .value(axes.x?.source ?? "X", xs[c]), y: .value("Value", vb), series: .value("Row", "compared"))
                            .foregroundStyle(Color.purple)
                            .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    }
                }
            }
        }
        .chartXAxisLabel(axes.x?.title ?? "")
        .chartYAxisLabel(model.unit(id))
        .chartLegend(nr > 1 ? .visible : .hidden)
        .frame(minHeight: 260, maxHeight: .infinity)
        .padding(8)
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}

struct Triangle: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path(); p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); p.closeSubpath(); return p
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
