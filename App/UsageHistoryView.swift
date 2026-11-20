import AppKit
import Charts
import Combine
import IslandCore
import SwiftUI

@MainActor
final class LedgerStore: ObservableObject {
    @Published private(set) var ledger = TokenLedger()
    private var isReady = false
    private var cancellables = Set<AnyCancellable>()

    init(model: IslandModel) {
        if FileManager.default.fileExists(atPath: IslandPaths.ledger.path), let loaded = TokenLedger.load() {
            var merged = loaded
            merged.merge(model.totals)
            ledger = merged
            isReady = true
            if merged != loaded {
                merged.save()
            }
        } else {
            ledger.merge(model.totals)
            startBackfill(model: model)
        }

        model.$totals
            .removeDuplicates()
            .sink { [weak self] totals in
                self?.apply(totals)
            }
            .store(in: &cancellables)
    }

    private func startBackfill(model: IslandModel) {
        Task { [weak self, weak model] in
            let backfilled = await Task.detached(priority: .utility) {
                TokenLedger.backfill()
            }.value
            guard let self else { return }
            var merged = backfilled
            merged.merge(self.ledger)
            if let model {
                merged.merge(model.totals)
            }
            self.ledger = merged
            self.isReady = true
            merged.save()
        }
    }

    private func apply(_ totals: DailyTotals) {
        var updated = ledger
        updated.merge(totals)
        guard updated != ledger else { return }
        ledger = updated
        if isReady {
            updated.save()
        }
    }
}

@MainActor
final class HistoryWindowController {
    private let store: LedgerStore
    private var window: NSWindow?

    init(store: LedgerStore) {
        self.store = store
    }

    func show() {
        let window = self.window ?? makeWindow()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 340),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Usage History"
        window.minSize = NSSize(width: 400, height: 300)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(Color.espresso)
        window.contentView = NSHostingView(rootView: UsageHistoryView(store: store))
        window.center()
        self.window = window
        return window
    }
}

struct UsageHistoryView: View {
    @ObservedObject var store: LedgerStore
    @State private var period: LedgerPeriod = .week
    @State private var anchor = Date()

    var body: some View {
        let rollup = store.ledger.rollup(period: period, containing: anchor)

        VStack(alignment: .leading, spacing: 12) {
            headerControls(rollup: rollup)
            totalsSummary(rollup: rollup)
            chartSection(rollup: rollup)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.espresso)
    }

    private func headerControls(rollup: LedgerRollup) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                ForEach(LedgerPeriod.allCases, id: \.self) { item in
                    let selected = item == period
                    Button {
                        period = item
                    } label: {
                        Text(item.rawValue.uppercased())
                            .font(Theme.readout(16))
                            .foregroundStyle(selected ? Color.espresso : Color.mocha)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3)
                            .background(selected ? Color.amber : Color.roast)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity)

            HStack {
                stepButton(systemName: "chevron.left", label: "Previous", delta: -1)
                Spacer()
                Text(rollup.title)
                    .font(Theme.name(13))
                    .foregroundStyle(Color.latte)
                    .lineLimit(1)
                Spacer()
                stepButton(systemName: "chevron.right", label: "Next", delta: 1)
            }
        }
    }

    private func stepButton(systemName: String, label: String, delta: Int) -> some View {
        Button {
            anchor = TokenLedger.step(anchor, period: period, delta: delta)
        } label: {
            Image(systemName: systemName)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Color.latte)
                .frame(width: 26, height: 24)
                .background(Color.roast)
                .clipShape(RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func totalsSummary(rollup: LedgerRollup) -> some View {
        HStack(spacing: 16) {
            HStack(spacing: 6) {
                Rectangle().fill(Color.crema).frame(width: 8, height: 8)
                Text("CLAUDE \(Self.compactTokens(rollup.claudeTotal))")
                    .font(Theme.readout(16))
                    .foregroundStyle(Color.crema)
            }
            HStack(spacing: 6) {
                Rectangle().fill(Color.mint).frame(width: 8, height: 8)
                Text("AGY \(Self.compactTokens(rollup.agyTotal))")
                    .font(Theme.readout(16))
                    .foregroundStyle(Color.mint)
            }
            Spacer()
        }
    }

    private func chartSection(rollup: LedgerRollup) -> some View {
        let barWidth: MarkDimension = period == .day ? .fixed(56) : .automatic

        return Chart {
            ForEach(rollup.buckets) { bucket in
                BarMark(
                    x: .value("Period", bucket.label),
                    y: .value("Tokens", bucket.claude),
                    width: barWidth
                )
                .foregroundStyle(by: .value("Agent", "Claude"))

                BarMark(
                    x: .value("Period", bucket.label),
                    y: .value("Tokens", bucket.agy),
                    width: barWidth
                )
                .foregroundStyle(by: .value("Agent", "agy"))
            }
        }
        .chartForegroundStyleScale([
            "Claude": Color.crema,
            "agy": Color.mint,
        ])
        .chartLegend(.hidden)
        .chartPlotStyle { plotArea in
            plotArea.background(Color.espresso)
        }
        .chartXAxis {
            AxisMarks(values: xAxisValues(for: rollup)) { value in
                AxisValueLabel {
                    if let label = value.as(String.self) {
                        Text(label)
                            .font(Theme.readout(12))
                            .foregroundStyle(Color.mocha)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 1))
                    .foregroundStyle(Color.roast)
                AxisValueLabel {
                    if let tokens = value.as(Int.self) {
                        Text(Self.compactTokens(tokens))
                            .font(Theme.readout(12))
                            .foregroundStyle(Color.mocha)
                    }
                }
            }
        }
        .overlay {
            if rollup.claudeTotal == 0 && rollup.agyTotal == 0 {
                Text("NO USAGE DATA")
                    .font(Theme.readout(15))
                    .foregroundStyle(Color.mocha)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func xAxisValues(for rollup: LedgerRollup) -> [String] {
        let labels = rollup.buckets.map(\.label)
        guard period == .month else { return labels }
        let visibleDays: Set<String> = ["1", "5", "10", "15", "20", "25", "30"]
        return labels.filter { visibleDays.contains($0) }
    }

    private static func compactTokens(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1e6) : n >= 1000 ? "\(n / 1000)K" : "\(n)"
    }
}
