import AppKit
import IslandCore
import SwiftUI

@main
struct DoppioApp: App {
    @StateObject private var model: IslandModel
    @StateObject private var ticker: FrameTicker
    private let island: IslandController
    private let ledgerStore: LedgerStore
    private let historyWindow: HistoryWindowController

    init() {
        NSApplication.shared.setActivationPolicy(.accessory)
        Theme.registerFont()
        let model = IslandModel()
        _model = StateObject(wrappedValue: model)
        _ticker = StateObject(wrappedValue: model.menuTicker)
        island = IslandController(model: model)
        let ledgerStore = LedgerStore(model: model)
        self.ledgerStore = ledgerStore
        historyWindow = HistoryWindowController(store: ledgerStore)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuView(model: model) { [historyWindow] in
                historyWindow.show()
            }
        } label: {
            // A plain Image only: a custom view with its own observed state here makes MenuBarExtra redraw nonstop.
            let frame = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : ticker.frame % 12
            Image(nsImage: MenuBarLabel.image(
                cupFrame: model.isBrewing(.claude) ? frame : nil,
                robotFrame: model.isBrewing(.agy) ? frame : nil,
                codexFrame: model.isBrewing(.codex) ? frame : nil,
                claudeUsage: model.fiveHourUsage(.claude),
                agyUsage: model.fiveHourUsage(.agy),
                codexUsage: model.fiveHourUsage(.codex),
                showCodex: model.hasLive(.codex) || model.fiveHourUsage(.codex) != nil,
                needsYou: model.needsYou
            ))
        }
        .menuBarExtraStyle(.window)
    }
}

/// The status item is drawn as a non-template image; a plain SwiftUI label is recoloured monochrome by the menu bar.
struct MenuBarLabel: View {
    let cupFrame: Int?
    let robotFrame: Int?
    let codexFrame: Int?
    let claudeUsage: Int?
    let agyUsage: Int?
    let codexUsage: Int?
    let showCodex: Bool
    let needsYou: Bool

    private func agent(_ sprite: Sprite, usage: Int?, color: Color) -> some View {
        HStack(alignment: .bottom, spacing: 3) {
            PixelView(sprite: sprite, scale: 1.5)
            if let usage {
                Text("\(usage)%").font(Theme.readout(15)).foregroundStyle(usage > 80 ? Color.tomato : color).fixedSize()
            }
        }
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 7) {
            agent(Sprites.menuBarCup(steamFrame: cupFrame), usage: claudeUsage, color: .crema)
            agent(Sprites.menuBarRobot(frame: robotFrame), usage: agyUsage, color: .mint)
            if showCodex {
                agent(Sprites.menuBarCodex(frame: codexFrame), usage: codexUsage, color: .sky)
            }
            if needsYou { Rectangle().fill(Color.tomato).frame(width: 7, height: 7) }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.roast))
    }

    private static var cache: [String: NSImage] = [:]
    private static var cachedUsage: [Int?] = []

    /// Cached by frame: the status bar sprites cycle through 12 frames, so rendering each once is enough. Images with old usage numbers are dropped.
    @MainActor
    static func image(
        cupFrame: Int?, robotFrame: Int?, codexFrame: Int?, claudeUsage: Int?, agyUsage: Int?, codexUsage: Int?, showCodex: Bool, needsYou: Bool
    ) -> NSImage {
        let usage = [claudeUsage, agyUsage, codexUsage]
        if usage != cachedUsage {
            cache = [:]
            cachedUsage = usage
        }
        let key = "\(cupFrame ?? -1)/\(robotFrame ?? -1)/\(codexFrame ?? -1)/\(showCodex)/\(needsYou)"
        if let cached = cache[key] { return cached }
        let renderer = ImageRenderer(content: MenuBarLabel(
            cupFrame: cupFrame, robotFrame: robotFrame, codexFrame: codexFrame,
            claudeUsage: claudeUsage, agyUsage: agyUsage, codexUsage: codexUsage, showCodex: showCodex, needsYou: needsYou
        ))
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        let image = renderer.nsImage ?? NSImage()
        image.isTemplate = false
        cache[key] = image
        return image
    }
}

struct MenuView: View {
    @ObservedObject var model: IslandModel
    let openHistory: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Fixed height: a window whose content resizes while open is misplaced by MenuBarExtra.
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if model.rows.isEmpty {
                        Text("NO CUPS BREWING").font(Theme.readout(16)).foregroundStyle(Color.mocha)
                    }
                    ForEach(model.projects, id: \.name) { project in
                        Text(project.name.uppercased()).font(Theme.readout(14)).foregroundStyle(Color.mocha)
                        ForEach(project.rows) { item in
                            MenuRow(model: model, session: item.session, indented: item.indented)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 180)
            Divider().overlay(Color.roast)
            SystemTiles(monitor: model.system)
            LocalModelsSection(monitor: model.localModels)
            Divider().overlay(Color.roast)
            UsageSectionsView(model: model, inlineReset: false, collapsible: false)
            Divider().overlay(Color.roast)
            HStack {
                Text("Usage history").font(Theme.name(13)).foregroundStyle(Color.latte)
                Spacer()
                Text("▸").font(Theme.readout(16)).foregroundStyle(Color.mocha)
            }
            .contentShape(Rectangle())
            .onTapGesture { openHistory() }
            ToggleLine(title: "Show island on notch", isOn: Binding(get: { model.showIsland }, set: { model.showIsland = $0 }))
            ToggleLine(title: "Pin island open", isOn: Binding(get: { model.pinned }, set: { model.pinned = $0 }))
            ToggleLine(title: "Launch at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.launchAtLogin = $0 }))
            ToggleLine(title: "Play sounds", isOn: Binding(get: { model.playSounds }, set: { model.playSounds = $0 }))
            HStack {
                Button("Quit Doppio") { NSApplication.shared.terminate(nil) }.buttonStyle(.plain)
                Spacer()
                Text("⌘Q").font(Theme.readout(14)).foregroundStyle(Color.mocha)
            }
            .keyboardShortcut("q")
            .font(Theme.name(13))
            .foregroundStyle(Color.latte)
        }
        .padding(12)
        .frame(width: 320, alignment: .leading)
        .background(Color.espresso)
    }
}

struct LocalModelsSection: View {
    @ObservedObject var monitor: LocalModelMonitor

    private var totalText: String {
        let used = monitor.rows.compactMap(\.memoryBytes).reduce(0, +)
        return "\(Self.gigabytes(used)) / \(ProcessInfo.processInfo.physicalMemory >> 30) GB"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("LOCAL MODELS").font(Theme.readout(14))
                Spacer()
                Text(totalText).font(Theme.readout(14))
            }
            .foregroundStyle(Color.mocha)
            // Fixed height for the same reason as the session list: models come and go while the window is open.
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if monitor.rows.isEmpty {
                        Text("NO MODELS RUNNING").font(Theme.readout(16)).foregroundStyle(Color.mocha)
                    }
                    ForEach(monitor.rows) { LocalModelRow(row: $0) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 88)
        }
    }

    static func gigabytes(_ bytes: UInt64) -> String {
        String(format: "%.1f", Double(bytes) / Double(1 << 30))
    }
}

struct LocalModelRow: View {
    let row: LocalModelMonitor.Row

    private var stateLabel: String {
        row.isBusy.map { $0 ? "BREWING" : "ON THE WARMER" } ?? "--"
    }

    private var stateColor: Color {
        row.isBusy == true ? .amber : .mocha
    }

    private var memoryPercent: Double? {
        row.memoryBytes.map { Double($0) / Double(ProcessInfo.processInfo.physicalMemory) * 100 }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            BrewingSprite(isBrewing: row.isBusy == true, scale: 2.5) { Sprites.brewer(Brewer(modelName: row.name), frame: $0) }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(row.name).font(Theme.name(13)).foregroundStyle(Color.latte)
                    Spacer(minLength: 0)
                    Text(stateLabel).font(Theme.readout(14)).foregroundStyle(stateColor)
                }
                .lineLimit(1)
                HStack(spacing: 0) {
                    ModelGauge(label: "RAM", value: row.memoryBytes.map { "\(LocalModelsSection.gigabytes($0)) GB" }, percent: memoryPercent)
                    Spacer(minLength: 0)
                    ModelGauge(label: "GPU", value: row.gpuPercent.map(Self.percentText), percent: row.gpuPercent)
                    Spacer(minLength: 0)
                    ModelGauge(label: "CPU", value: row.cpuPercent.map(Self.percentText), percent: row.cpuPercent)
                }
            }
        }
    }

    private static func percentText(_ percent: Double) -> String { "\(Int(percent.rounded()))%" }
}

/// Share of the whole Mac, so the bars compare directly with the CPU and memory tiles.
private struct ModelGauge: View {
    let label: String
    let value: String?
    let percent: Double?
    private let segments = 10

    var body: some View {
        let filled = Int(((percent ?? 0).rounded() / 100 * Double(segments)).rounded(.up))
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 0) {
                Text(label).foregroundStyle(Color.mocha)
                Spacer(minLength: 0)
                Text(value ?? "--").foregroundStyle(Color.latte)
            }
            .font(Theme.readout(12))
            .lineLimit(1)
            HStack(spacing: 2) {
                ForEach(0..<segments, id: \.self) { index in
                    Rectangle().fill(index < filled ? Color.crema : Color.roast).frame(height: 5)
                }
            }
        }
        .frame(width: 80)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) \(value ?? "unknown")")
    }
}

struct ToggleLine: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        HStack {
            Text(title).font(Theme.name(13)).foregroundStyle(Color.latte)
            Spacer()
            Text(isOn ? "ON" : "OFF").font(Theme.readout(16)).foregroundStyle(isOn ? Color.mint : Color.mocha)
        }
        .contentShape(Rectangle())
        .onTapGesture { isOn.toggle() }
    }
}

struct MenuRow: View {
    @ObservedObject var model: IslandModel
    let session: Session
    let indented: Bool

    private var rowLabel: String {
        switch session.agent {
        case .claude: session.agent.displayName
        case .agy: "\(session.agent.displayName) \(session.rowTitle)"
        case .codex: session.taskId != nil ? "\(session.agent.displayName) \(session.rowTitle)" : session.agent.displayName
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                PixelView(sprite: Sprites.robot(for: session.agent), scale: 2)
                VStack(alignment: .leading, spacing: 1) {
                    Text(rowLabel).font(Theme.name(13)).foregroundStyle(Color.latte).lineLimit(1)
                    Text("\(session.model ?? "unknown model") · \(session.contextText)")
                        .font(Theme.readout(12)).foregroundStyle(session.contextColor).lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(session.state == .runningTool ? "GRINDING" : session.stateLabel).font(Theme.readout(14)).foregroundStyle(session.stateColor).lineLimit(1)
            }
            .contentShape(Rectangle())
            .onTapGesture { model.jump(to: session) }
            sessionActionButton(model: model, session: session)
        }
        .padding(.leading, indented ? 20 : 0)
    }
}
