import SwiftUI
import AppKit

// PC Link-style workspace: command bar, page tabs, left-edge ECU Settings flyout,
// status bar and the Runtime Values window — laid out like the Windows app, drawn with
// modern (Fluent / macOS) styling.

// MARK: - Pages and navigation

enum WorkspacePage: Hashable {
    case config, param(Int), live, copilot, learn
}

extension AppModel {
    var activePage: WorkspacePage {
        if showLearn { return .learn }
        if showCopilot { return .copilot }
        if showLive { return .live }
        if let id = selectedId, tune?.parameter(id) != nil { return .param(id) }
        return .config
    }

    /// Tabs left to right: Config, pinned tables, the setting opened from the tree, then the tool pages.
    var pages: [WorkspacePage] {
        var p: [WorkspacePage] = [.config]
        p += pinnedTables.filter { tune?.parameter($0) != nil }.map { .param($0) }
        if let id = previewId, !pinnedTables.contains(id), tune?.parameter(id) != nil { p.append(.param(id)) }
        p += [.live, .copilot, .learn]
        return p
    }

    func go(_ page: WorkspacePage) {
        switch page {
        case .config: showLearn = false; showLive = false; showCopilot = false; selectedId = nil
        case .param(let id): showLearn = false; showLive = false; showCopilot = false; selectedId = id
        case .live: showLearn = false; showCopilot = false; showLive = true
        case .copilot: showLearn = false; showLive = false; showCopilot = true
        case .learn: showLearn = true
        }
    }

    func cyclePage(_ dir: Int) {
        let p = pages
        guard let i = p.firstIndex(of: activePage) else { return go(.config) }
        go(p[(i + dir + p.count) % p.count])
    }

    func goBack() {
        guard let id = backStack.popLast() else { return }
        goingBack = true
        go(tune?.parameter(id) != nil ? .param(id) : .config)
        goingBack = false
    }

    func pin(_ id: Int) {
        if !pinnedTables.contains(id) { pinnedTables.append(id) }
        if previewId == id { previewId = nil }
    }

    func closePage(_ page: WorkspacePage) {
        guard case .param(let id) = page else { return }
        let wasActive = activePage == page
        let idx = pages.firstIndex(of: page) ?? 1
        pinnedTables.removeAll { $0 == id }
        if previewId == id { previewId = nil }
        if wasActive {
            let p = pages
            go(p[max(0, min(idx - 1, p.count - 1))])
        }
    }

    func movePage(_ id: Int, by d: Int) {
        guard let i = pinnedTables.firstIndex(of: id) else { return }
        let j = i + d
        guard pinnedTables.indices.contains(j) else { return }
        pinnedTables.swapAt(i, j)
    }

    var fuelTableId: Int? {
        mainTables.first { let n = name($0).lowercased(); return n.contains("fuel table") || n.contains("fueltable") }
    }
    var ignitionTableId: Int? {
        mainTables.first { let n = name($0).lowercased(); return n.hasPrefix("ign") || n.contains("ignition table") }
    }

    func pageTitle(_ page: WorkspacePage) -> String {
        switch page {
        case .config: return "Config"
        case .param(let id): return name(id)
        case .live: return "Live Data"
        case .copilot: return "Copilot"
        case .learn: return "Learn"
        }
    }

    func pageIcon(_ page: WorkspacePage) -> String {
        switch page {
        case .config: return "gearshape"
        case .param(let id): return tune?.parameter(id)?.isTable == true ? "tablecells" : "slider.horizontal.3"
        case .live: return "waveform.path.ecg"
        case .copilot: return "sparkles"
        case .learn: return "book"
        }
    }
}

// MARK: - Keyboard (PC Link hotkeys)

/// F = fuel table, I = ignition table, R / F12 = Runtime Values, Esc = hide ECU Settings,
/// ⌃PgUp / ⌃PgDn = previous / next page. Single letters only fire outside text fields.
final class WorkspaceKeys {
    static let shared = WorkspaceKeys()
    private var monitor: Any?
    weak var model: AppModel?

    func install(_ model: AppModel) {
        self.model = model
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, let m = self.model else { return e }
            return self.handle(e, m) ? nil : e
        }
    }

    private func handle(_ e: NSEvent, _ m: AppModel) -> Bool {
        guard let win = e.window, win.attachedSheet == nil, NSApp.modalWindow == nil else { return false }
        let mods = e.modifierFlags.intersection([.command, .control, .option, .shift])
        let typing = (win.firstResponder as? NSTextView)?.isEditable == true

        if e.keyCode == 53, mods.isEmpty, m.flyoutOpen, !m.flyoutPinned {            // Esc
            m.flyoutOpen = false; return true
        }
        if e.keyCode == 111 { m.openRuntimeWindow?(); return true }                      // F12
        if mods == .control, e.keyCode == 116 { m.cyclePage(-1); return true }          // ⌃PgUp
        if mods == .control, e.keyCode == 121 { m.cyclePage(1); return true }           // ⌃PgDn

        guard !typing, mods.isEmpty || mods == .shift, let ch = e.charactersIgnoringModifiers?.lowercased() else { return false }
        // ECU Settings open: typing searches the tree (PC Link type-to-search), never fires page hotkeys
        if m.flyoutOpen {
            guard let s = e.characters, s.count == 1, let c = s.first, c.isLetter || c.isNumber || c == " " else { return false }
            m.search += s
            return true
        }
        switch ch {
        case "f": if let id = m.fuelTableId { m.go(.param(id)) } else { m.flash("No fuel table in this tune") }; return true
        case "i": if let id = m.ignitionTableId { m.go(.param(id)) } else { m.flash("No ignition table in this tune") }; return true
        case "r": m.openRuntimeWindow?(); return true
        default: return false
        }
    }
}

// MARK: - Shell

struct WorkspaceShell<Learn: View, Copilot: View>: View {
    @EnvironmentObject var model: AppModel
    @ViewBuilder var learn: () -> Learn
    @ViewBuilder var copilot: () -> Copilot
    @AppStorage("show3DGraph") private var show3D = true

    var body: some View {
        VStack(spacing: 0) {
            CommandBar()
            Divider()
            HStack(spacing: 0) {
                SettingsRail()
                Divider()
                if model.flyoutOpen && model.flyoutPinned {
                    SettingsPanel().frame(width: 320)
                    Divider()
                }
                VStack(spacing: 0) {
                    PageTabStrip()
                    page
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(nsColor: .controlBackgroundColor))
                }
                .overlay(alignment: .leading) { flyoutOverlay }
            }
            Divider()
            StatusBar()
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .animation(.easeOut(duration: 0.16), value: model.flyoutOpen)
    }

    @ViewBuilder private var flyoutOverlay: some View {
        if model.flyoutOpen && !model.flyoutPinned {
            ZStack(alignment: .leading) {
                Color.black.opacity(0.12)
                    .contentShape(Rectangle())
                    .onTapGesture { model.flyoutOpen = false }
                SettingsPanel()
                    .frame(width: 340)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .overlay(alignment: .trailing) { Divider() }
                    .shadow(color: .black.opacity(0.25), radius: 14, x: 4)
                    .transition(.move(edge: .leading))
            }
            .transition(.opacity)
        }
    }

    @ViewBuilder private var page: some View {
        switch model.activePage {
        case .learn: learn()
        case .copilot: copilot()
        case .live: LiveView()
        case .config:
            if model.tune == nil { Welcome() } else { Overview() }
        case .param(let id):
            let p = model.tune?.parameter(id)
            let isTable = p?.isTable == true
            let is2D = isTable && (p?.rows.count ?? 0) > 1 && (p?.rows.first?.count ?? 0) > 1
            VStack(spacing: 0) {
                if is2D && show3D {
                    GeometryReader { g in
                        HStack(spacing: 0) {
                            ParameterPage(id: id).id(id)
                            Divider()
                            TableSurface3D(id: id) { show3D = false }
                                .frame(width: min(440, max(260, g.size.width * 0.32)))
                        }
                    }
                } else {
                    ParameterPage(id: id).id(id)
                }
                if isTable {
                    Divider()
                    RuntimePanel()
                }
            }
        }
    }
}

// MARK: - Command bar (Windows-style toolbar)

struct CommandBar: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var ecu: EcuManager
    @EnvironmentObject var live: LiveEngine

    var body: some View {
        HStack(spacing: 2) {
            BarButton("Open", "folder.fill", tint: .orange) { model.openPanel() }.help("Open tune (⌘O)")
            BarButton("Save", "square.and.arrow.down.fill", tint: .blue) { model.save() }
                .disabled(model.tune == nil || !(model.dirty || model.isUnsavedECURead)).help("Save (⌘S)")
            BarButton("Save As", "square.and.arrow.down.on.square.fill", tint: .blue) { model.saveAs() }
                .disabled(model.tune == nil).help("Save a copy (⇧⌘S)")
            BarSeparator()
            BarButton(live.connected ? "Disconnect" : "Connect",
                      live.connected ? "bolt.horizontal.circle.fill" : "bolt.horizontal.circle",
                      tint: live.connected ? .green : .secondary) {
                live.select(live.source == .off ? .usb : .off)
            }
            .disabled(!ecu.connected && live.source == .off)
            .help(live.connected ? "Stop live data" : "Start live data over the Link USB cable")
            BarButton("Read ECU", "arrow.down.doc.fill", tint: .teal) { ecu.readTune(into: .open) }
                .disabled(!ecu.connected || ecu.reading).help("Read the whole tune from the ECU (⌘R)")
            BarButton("vs ECU", "arrow.left.arrow.right.square.fill", tint: .indigo) { ecu.readTune(into: .compare) }
                .disabled(!ecu.connected || ecu.reading || model.tune == nil).help("Compare the open tune with the ECU (⌥⌘R)")
            BarMenu("ECU", "cpu") {
                Button("Import ECU layouts from PCLink installer…") { ecu.importLayouts() }
                Divider()
                Toggle("Read tune automatically when no tune is open", isOn: $ecu.autoRead)
                Toggle("Start live data when ECU connects", isOn: $ecu.autoLive)
            }
            BarSeparator()
            BarButton(live.recording ? "Stop Log" : "Log", live.recording ? "stop.circle.fill" : "record.circle",
                      tint: .red) { live.setRecording(!live.recording) }
                .disabled(!live.connected).help("Record a PC log (CSV)")
            BarButton("Runtime", "list.bullet.rectangle.fill", tint: .blue) { model.openRuntimeWindow?() }
                .help("Runtime Values (R or F12)")
            BarSeparator()
            BarButton("Back", "arrowshape.backward.fill", tint: .green) { model.goBack() }
                .disabled(model.backStack.isEmpty).help("Back to the previous table")
            BarButton("Undo", "arrow.uturn.backward") { model.undo() }.disabled(!model.canUndo).help("Undo (⌘Z)")
            BarButton("Redo", "arrow.uturn.forward") { model.redo() }.disabled(!model.canRedo).help("Redo (⇧⌘Z)")
            BarSeparator()
            BarButton(model.compare == nil ? "Compare" : "End Compare",
                      model.compare == nil ? "square.split.2x1" : "xmark.square",
                      tint: .purple) {
                model.compare == nil ? model.openComparePanel() : model.closeCompare()
            }
            .disabled(model.tune == nil).help(model.compare == nil ? "Compare with another tune file (⇧⌘O)" : "Close the comparison")
            BarButton("Versions", "clock.arrow.circlepath", tint: .brown) { model.showVersions = true }
                .disabled(model.tune == nil).help("Tune versions (⇧⌘Y)")
            BarMenu("Export", "square.and.arrow.up") {
                Button("For AI (Markdown)…") { model.exportMarkdown() }
                Button("Copy whole tune for AI") { model.copyTuneForAI() }
                Button("JSON…") { model.exportJSON() }
                Button("Decrypted XML…") { model.exportXML() }
                if model.compare != nil { Divider(); Button("Comparison report…") { model.exportComparison() } }
            }
            .disabled(model.tune == nil)
            Spacer(minLength: 8)
            OnlineBadge()
        }
        .padding(.horizontal, 6)
        .frame(height: 34)
    }
}

struct BarButton: View {
    let title: String, icon: String
    var tint: Color?
    let action: () -> Void
    init(_ title: String, _ icon: String, tint: Color? = nil, action: @escaping () -> Void) {
        self.title = title; self.icon = icon; self.tint = tint; self.action = action
    }
    var body: some View {
        Button(action: action) { BarLabel(title: title, icon: icon, tint: tint) }
            .buttonStyle(BarButtonStyle())
    }
}

struct BarMenu<Content: View>: View {
    let title: String, icon: String
    @ViewBuilder var content: () -> Content
    init(_ title: String, _ icon: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title; self.icon = icon; self.content = content
    }
    var body: some View {
        Menu(content: content) { BarLabel(title: title, icon: icon, tint: nil, chevron: true) }
            .menuStyle(.button)
            .buttonStyle(BarButtonStyle())
            .menuIndicator(.hidden)
            .fixedSize()
    }
}

struct BarLabel: View {
    let title: String, icon: String
    let tint: Color?
    var chevron = false
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        HStack(spacing: 1) {
            Image(systemName: icon)
                .font(.system(size: 15))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(tint ?? .primary)
            if chevron { Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).foregroundStyle(.secondary) }
        }
        .saturation(enabled ? 1 : 0)
        .opacity(enabled ? 1 : 0.35)
        .frame(minWidth: 28, minHeight: 26)
        .padding(.horizontal, 2)
        .accessibilityLabel(title)
    }
}

/// PC Link-style ECU online / offline indicator at the right of the toolbar.
struct OnlineBadge: View {
    @EnvironmentObject var ecu: EcuManager
    @EnvironmentObject var live: LiveEngine
    var body: some View {
        let (text, color): (String, Color) = live.connected ? ("ONLINE", .green) : ecu.connected ? ("CABLE", .orange) : ("OFFLINE", .gray)
        HStack(spacing: 5) {
            Circle().fill(.white.opacity(0.9)).frame(width: 6, height: 6)
            Text(text).font(.system(size: 10.5, weight: .bold)).tracking(0.6)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 9).frame(height: 20)
        .background(RoundedRectangle(cornerRadius: 4).fill(color.gradient))
        .help(live.connected ? "Live data from the ECU" : ecu.connected ? "Link cable connected — press Connect for live data" : "No ECU connected")
    }
}

struct BarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { BarButtonBody(configuration: configuration) }
    private struct BarButtonBody: View {
        let configuration: Configuration
        @State private var hover = false
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.primary.opacity(!enabled ? 0 : configuration.isPressed ? 0.12 : hover ? 0.06 : 0))
                )
                .contentShape(Rectangle())
                .onHover { hover = $0 }
        }
    }
}

struct BarSeparator: View {
    var body: some View {
        Rectangle().fill(Color.primary.opacity(0.14)).frame(width: 1, height: 20).padding(.horizontal, 4)
    }
}

// MARK: - Page tab strip

struct PageTabStrip: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .bottom, spacing: 1) {
                    ForEach(model.pages, id: \.self) { page in tab(page) }
                    Button {
                        if let id = model.previewId { model.pin(id) } else { model.flyoutOpen = true }
                    } label: {
                        Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                            .frame(width: 26, height: 24)
                    }
                    .buttonStyle(BarButtonStyle())
                    .help(model.previewId != nil ? "Keep \(model.name(model.previewId!)) as a page" : "Open a setting from ECU Settings")
                    .padding(.leading, 4).padding(.bottom, 3)
                }
                .padding(.horizontal, 8)
                .padding(.top, 5)
            }
        }
        .frame(height: 34)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1) }
    }

    private func tab(_ page: WorkspacePage) -> some View {
        let active = model.activePage == page
        var closable = false
        var isPreview = false
        var pinnedId: Int?
        if case .param(let id) = page {
            closable = true
            isPreview = !model.pinnedTables.contains(id)
            pinnedId = isPreview ? nil : id
        }
        return PageTab(title: model.pageTitle(page), icon: model.pageIcon(page), active: active,
                       italic: isPreview, closable: closable,
                       dot: { if case .param(let id) = page { return model.modifiedIds.contains(id) } else { return false } }(),
                       select: { model.go(page) }, close: { model.closePage(page) })
            .contextMenu {
                if case .param(let id) = page, isPreview { Button("Keep as Page") { model.pin(id) } }
                if let id = pinnedId {
                    Button("Move Left") { model.movePage(id, by: -1) }
                    Button("Move Right") { model.movePage(id, by: 1) }
                }
                if closable { Divider(); Button("Close Page") { model.closePage(page) } }
            }
    }
}

struct PageTab: View {
    let title: String, icon: String
    let active: Bool, italic: Bool, closable: Bool, dot: Bool
    let select: () -> Void, close: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 11)).foregroundStyle(active ? Color.accentColor : .secondary)
            Text(title)
                .font(.system(size: 12, weight: active ? .semibold : .regular))
                .italic(italic)
                .lineLimit(1)
                .frame(maxWidth: 190)
            if dot { Circle().fill(.orange).frame(width: 6, height: 6) }
            if closable {
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                        .frame(width: 14, height: 14)
                        .background(Circle().fill(Color.primary.opacity(hover ? 0.08 : 0)))
                }
                .buttonStyle(.plain)
                .opacity(active || hover ? 1 : 0)
                .help("Close page")
            }
        }
        .padding(.horizontal, 11)
        .frame(height: 28)
        .background(
            UnevenRoundedRectangle(topLeadingRadius: 6, topTrailingRadius: 6)
                .fill(active ? Color(nsColor: .controlBackgroundColor) : Color.primary.opacity(hover ? 0.05 : 0))
        )
        .overlay(alignment: .top) {
            if active { Capsule().fill(Color.accentColor).frame(height: 2).padding(.horizontal, 8) }
        }
        .overlay {
            if active {
                UnevenRoundedRectangle(topLeadingRadius: 6, topTrailingRadius: 6)
                    .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                    .mask(Rectangle().padding(.bottom, 1))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .onHover { hover = $0 }
        .offset(y: active ? 1 : 0)
        .zIndex(active ? 1 : 0)
    }
}

// MARK: - ECU Settings rail + flyout

struct SettingsRail: View {
    @EnvironmentObject var model: AppModel
    @State private var hover = false

    var body: some View {
        let on = model.flyoutOpen
        VStack(spacing: 0) {
            Button { model.flyoutOpen.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "list.bullet.indent").font(.system(size: 11)).rotationEffect(.degrees(90))
                    Text("ECU Settings").font(.system(size: 11.5, weight: .semibold)).fixedSize()
                }
                .foregroundStyle(on ? Color.white : .primary)
                .padding(.horizontal, 14)
                .frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 5)
                    .fill(on ? Color.accentColor : Color.primary.opacity(hover ? 0.10 : 0.05)))
                .rotationEffect(.degrees(-90))
                .fixedSize()
                .frame(width: 24, height: 132)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hover = $0 }
            .help("ECU Settings (Esc to hide)")
            .padding(.top, 10)
            Spacer()
        }
        .frame(width: 30)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct SettingsPanel: View {
    @EnvironmentObject var model: AppModel
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let tune = model.tune {
                tree(tune)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "doc.badge.gearshape").font(.system(size: 30)).foregroundStyle(.tertiary)
                    Text("Open a tune or read one from the ECU to browse its settings.")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("Open Tune…") { model.openPanel() }
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            // after the slide-in, so the page's own focused field doesn't win
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                searchFocused = model.tune != nil
                // focusing selects the field; put the caret after anything already typed
                DispatchQueue.main.async {
                    if let tv = NSApp.keyWindow?.firstResponder as? NSTextView {
                        tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
                    }
                }
            }
        }
    }

    private var header: some View {
        VStack(spacing: 7) {
            HStack(spacing: 6) {
                Text("ECU Settings").font(.system(size: 13, weight: .semibold))
                Spacer()
                Picker("", selection: $model.filter) {
                    Image(systemName: "list.bullet.indent").help("Full tree").tag(SidebarFilter.all)
                    Image(systemName: "pencil").help("Edited (\(model.modifiedIds.count))").tag(SidebarFilter.modified)
                    Image(systemName: "arrow.left.arrow.right").help("Differs from compared tune (\(model.diffs.count))").tag(SidebarFilter.diffs)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 100)
                Menu {
                    Toggle("Hide runtime (read-only) values", isOn: $model.hideReadOnly)
                } label: { Image(systemName: "line.3.horizontal.decrease.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                Button { model.flyoutPinned.toggle() } label: {
                    Image(systemName: model.flyoutPinned ? "pin.fill" : "pin")
                        .foregroundStyle(model.flyoutPinned ? Color.accentColor : .secondary)
                }
                .buttonStyle(.plain)
                .help(model.flyoutPinned ? "Unpin (show as pop-out)" : "Pin open beside the page")
            }
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).font(.system(size: 11))
                TextField("Type to search settings", text: $model.search)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($searchFocused)
                if !model.search.isEmpty {
                    Button { model.search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 7).frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(searchFocused ? Color.accentColor : Color.primary.opacity(0.15)))
        }
        .controlSize(.small)
        .padding(.horizontal, 10).padding(.vertical, 8)
    }

    private func tree(_ tune: TuneFile) -> some View {
        List(selection: $model.selectedId) {
            if model.filter == .all && model.search.isEmpty && !model.mainTables.isEmpty {
                Section("Main tables") {
                    ForEach(model.mainTables, id: \.self) { id in
                        if let p = tune.parameter(id) { ParamRow(p: p, icon: "star.fill", iconColor: .yellow).tag(id) }
                    }
                }
            }
            let groups = model.groups
            if groups.isEmpty {
                Text(emptyText).foregroundStyle(.secondary).font(.callout)
            }
            ForEach(groups) { g in
                GroupSection(group: g, expanded: !model.search.isEmpty || model.filter != .all)
            }
        }
        .listStyle(.sidebar)
        .environment(\.defaultMinListRowHeight, 22)
        .font(.system(size: 12))
    }

    private var emptyText: String {
        switch model.filter {
        case .modified: return "Nothing edited yet."
        case .diffs: return model.compare == nil ? "Open a tune to compare with (⇧⌘O)." : "No differences."
        case .all: return "No matches."
        }
    }
}

// MARK: - Status bar

struct StatusBar: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var ecu: EcuManager
    @EnvironmentObject var live: LiveEngine

    var body: some View {
        HStack(spacing: 0) {
            item {
                Circle().fill(dotColor).frame(width: 8, height: 8)
                Text(connectionText)
            }
            if let t = model.tune {
                sep
                item { Image(systemName: "cpu"); Text("Link ID \(t.memory.linkID) · fw \(t.memory.firmware)") }
                sep
                item { Image(systemName: "doc"); Text(model.fileName) }
            } else {
                sep
                item { Text("No tune open").foregroundStyle(.secondary) }
            }
            if model.isUnsavedECURead {
                sep
                item { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange); Text("Read from ECU — not saved to a file") }
            } else if model.dirty {
                sep
                item {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("\(model.modifiedIds.count) setting\(model.modifiedIds.count == 1 ? "" : "s") changed — not saved")
                }
            }
            if model.compare != nil {
                sep
                item { Circle().fill(.purple).frame(width: 7, height: 7); Text("Comparing with \(model.compareName) · \(model.diffs.count) differ") }
            }
            if live.recording, let s = live.recordStart {
                sep
                item { Image(systemName: "record.circle.fill").foregroundStyle(.red); Text("LOG"); Text(s, style: .timer).monospacedDigit() }
            }
            Spacer(minLength: 8)
            item { Image(systemName: "lock.fill"); Text("Read-only ECU access") }
                .foregroundStyle(.secondary)
                .help("OpenLink never writes to the ECU")
        }
        .font(.system(size: 11))
        .lineLimit(1)
        .padding(.horizontal, 6)
        .frame(height: 24)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var dotColor: Color {
        if live.connected { return model.dirty ? .orange : .green }
        if ecu.connected { return .yellow }
        return .red
    }
    private var connectionText: String {
        if ecu.reading { return "Reading tune… \(Int(ecu.progress * 100))%" }
        if live.connected { return "Online · \(Int(live.rate)) Hz" }
        if ecu.connected { return "Cable connected · offline" }
        return "No ECU"
    }

    private func item<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        HStack(spacing: 5) { c() }.padding(.horizontal, 8)
    }
    private var sep: some View { Rectangle().fill(Color.primary.opacity(0.15)).frame(width: 1, height: 14) }
}

// MARK: - Runtime values (under tables, and the R / F12 window)

/// Runtime values beneath a table, laid out like PC Link's: label, boxed value, units.
struct RuntimePanel: View {
    @EnvironmentObject var live: LiveEngine
    private let ids = [1000, 1001, 1078, 3040, 2936, 1064, 1007, 1004, 1011, 1081]
    private let cols = Array(repeating: GridItem(.flexible(), spacing: 14), count: 5)

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("RUNTIME VALUES").font(.system(size: 9.5, weight: .bold)).tracking(0.5).foregroundStyle(.secondary)
                Circle().fill(live.connected ? Color.green : Color.gray.opacity(0.6)).frame(width: 6, height: 6)
                if !live.connected { Text("offline").font(.system(size: 9.5)).foregroundStyle(.tertiary) }
            }
            LazyVGrid(columns: cols, alignment: .leading, spacing: 4) {
                ForEach(ids, id: \.self) { id in
                    if let c = live.channels.first(where: { $0.id == id }) { field(c) }
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func field(_ c: PhoneLink.Channel) -> some View {
        let v = live.latest[c.id]
        let hot = c.warn.map { w in (v ?? -.infinity) >= w } ?? false
        return HStack(spacing: 5) {
            Text(c.name).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .trailing)
            Text(v.map(fmtLive) ?? "")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(hot ? Color.white : .primary)
                .frame(width: 62, height: 19, alignment: .trailing)
                .padding(.horizontal, 4)
                .background(RoundedRectangle(cornerRadius: 3).fill(hot ? Color.red : Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.primary.opacity(0.2)))
            Text(c.unit).font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 28, alignment: .leading)
        }
    }
}

struct RuntimeValuesView: View {
    @EnvironmentObject var live: LiveEngine
    @AppStorage("runtimeFontSize") private var size = 12.0
    @AppStorage("runtimeTab") private var tab = "Engine"

    static let categories: [(String, [Int])] = [
        ("Engine", [1000, 1001, 1091, 1051, 1078]),
        ("Fuel", [3040, 2936, 2392, 1669, 1007, 3008, 3038, 1013]),
        ("Ignition", [1064, 1099, 1094]),
        ("Temps", [1004, 1011, 1014, 1012, 1081]),
        ("Boost / Idle", [1317, 1316, 1305, 1306]),
        ("All", []),
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 1) {
                ForEach(Self.categories, id: \.0) { name, _ in
                    PageTab(title: name, icon: icon(name), active: tab == name, italic: false, closable: false, dot: false,
                            select: { tab = name }, close: {})
                }
                Spacer()
                Button { size = max(9, size - 1) } label: { Image(systemName: "textformat.size.smaller") }
                    .buttonStyle(.borderless).help("Smaller text")
                Button { size = min(24, size + 1) } label: { Image(systemName: "textformat.size.larger") }
                    .buttonStyle(.borderless).help("Larger text").padding(.trailing, 8)
            }
            .padding(.leading, 8).padding(.top, 6)
            .background(Color(nsColor: .windowBackgroundColor))
            .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1) }

            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 18), GridItem(.flexible(), spacing: 18)], spacing: 0) {
                    ForEach(channels) { c in row(c) }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
            }
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()
            HStack(spacing: 6) {
                Circle().fill(live.connected ? Color.green : Color.red).frame(width: 7, height: 7)
                Text(live.connected ? "Online · \(Int(live.rate)) Hz" : live.status)
                Spacer()
                Text("R / F12").foregroundStyle(.tertiary)
            }
            .font(.system(size: 11)).padding(.horizontal, 10).frame(height: 22)
        }
        .frame(minWidth: 460, minHeight: 300)
    }

    private var channels: [PhoneLink.Channel] {
        let ids = Self.categories.first { $0.0 == tab }?.1 ?? []
        if ids.isEmpty { return live.channels }
        return ids.compactMap { id in live.channels.first { $0.id == id } }
    }

    private func row(_ c: PhoneLink.Channel) -> some View {
        let v = live.latest[c.id]
        let hot = c.warn.map { w in (v ?? -.infinity) >= w } ?? false
        return HStack(spacing: 6) {
            Text(c.name).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 4)
            Text(v.map(fmtLive) ?? "—").fontWeight(.semibold).monospacedDigit().foregroundStyle(hot ? .red : .primary)
            Text(c.unit).foregroundStyle(.secondary).frame(width: size * 3, alignment: .leading)
        }
        .font(.system(size: size))
        .padding(.vertical, size * 0.3)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 1) }
    }

    private func icon(_ name: String) -> String {
        switch name {
        case "Engine": return "engine.combustion"
        case "Fuel": return "fuelpump"
        case "Ignition": return "bolt"
        case "Temps": return "thermometer.medium"
        case "Boost / Idle": return "gauge.with.dots.needle.33percent"
        default: return "list.bullet"
        }
    }
}
