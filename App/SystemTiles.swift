import IslandCore
import SwiftUI

struct SystemTiles: View {
    @ObservedObject var monitor: SystemMonitor

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                CPUTile(reading: monitor.reading)
                MemoryTile(reading: monitor.reading)
            }
            NetworkTile(reading: monitor.reading)
        }
    }
}

private struct CPUTile: View {
    let reading: SystemMonitor.Reading

    private var load: Double { reading.cpu.last?.total ?? 0 }

    private var percent: String {
        reading.cpu.last.map { "\(Int(($0.total * 100).rounded()))%" } ?? "--"
    }

    private var temperature: String {
        reading.cpuCelsius.map { "\(Int($0.rounded()))°C" } ?? ""
    }

    private var temperatureColor: Color {
        guard let celsius = reading.cpuCelsius else { return .mocha }
        return celsius >= 95 ? .tomato : celsius >= 80 ? .amber : .mint
    }

    var body: some View {
        TileFrame(title: "CPU") {
            Text(temperature).font(Theme.readout(16)).foregroundStyle(temperatureColor)
        } content: {
            HStack(alignment: .top, spacing: 0) {
                Text(percent).font(Theme.readout(30)).foregroundStyle(Color.latte)
                Spacer(minLength: 4)
                BrewingSprite(isBrewing: load >= 0.1) { Sprites.grinder(load: load, frame: $0) }
            }
            Spacer(minLength: 0)
            HistoryChart(columns: reading.cpu.map { ($0.user, $0.system) }, rows: 8)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("CPU \(percent), \(temperature)")
    }
}

/// One column per reading, newest on the right: the first share in crema with the second on top in sky.
private struct HistoryChart: View {
    let columns: [(lower: Double, upper: Double)]
    let rows: Int
    private let cell: CGFloat = 4
    private let gap: CGFloat = 2

    var body: some View {
        Canvas { context, _ in
            let padded = Array(repeating: (lower: 0.0, upper: 0.0), count: SystemMonitor.historyLength - columns.count) + columns
            for (column, shares) in padded.enumerated() {
                let filled = Int(((shares.lower + shares.upper) * Double(rows)).rounded(.up))
                let lower = Int((shares.lower * Double(rows)).rounded())
                for row in 0..<rows {
                    let color: Color = row >= filled ? .roast : row < lower ? .crema : .sky
                    let y = CGFloat(rows - 1 - row) * (cell + gap / 2)
                    context.fill(Path(CGRect(x: CGFloat(column) * (cell + gap), y: y, width: cell, height: cell)), with: .color(color))
                }
            }
        }
        .frame(width: CGFloat(SystemMonitor.historyLength) * (cell + gap) - gap, height: CGFloat(rows) * (cell + gap / 2) - gap / 2)
    }
}

private struct MemoryTile: View {
    let reading: SystemMonitor.Reading

    private var share: Double { reading.memory?.usedShare ?? 0 }

    private var percent: String {
        reading.memory == nil ? "--" : "\(Int((share * 100).rounded()))%"
    }

    private var amount: String {
        guard let memory = reading.memory else { return "" }
        return "\(LocalModelsSection.gigabytes(memory.usedBytes)) / \(memory.totalBytes >> 30) GB"
    }

    private var swap: String { "SWAP \(LocalModelsSection.gigabytes(reading.swapBytes)) GB" }

    private var pressureColor: Color {
        switch reading.memoryPressure {
        case .normal: .crema
        case .warning: .amber
        case .critical: .tomato
        }
    }

    var body: some View {
        TileFrame(title: "MEMORY") {
            EmptyView()
        } content: {
            HStack(alignment: .top, spacing: 0) {
                Text(percent).font(Theme.readout(30)).foregroundStyle(Color.latte)
                Spacer(minLength: 4)
                PixelView(sprite: Sprites.frenchPress(share: share, coffee: pressureColor), scale: 3)
            }
            Spacer(minLength: 0)
            Text(amount).font(Theme.readout(14)).foregroundStyle(Color.latte)
            Text(swap).font(Theme.readout(14)).foregroundStyle(Color.mocha)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Memory \(percent), \(amount), \(swap)")
    }
}

private struct NetworkTile: View {
    let reading: SystemMonitor.Reading
    private static let activeBitsPerSecond = 100_000.0
    /// The chart is scaled to its highest column, but never below this, so background chatter stays low.
    private static let smallestPeak = 1_000_000.0

    private var down: Double { reading.network.last?.downBitsPerSecond ?? 0 }
    private var up: Double { reading.network.last?.upBitsPerSecond ?? 0 }

    private var connectionText: String {
        guard let connection = reading.connection else { return "OFFLINE" }
        return [connection.isWiFi ? "WI-FI" : "ETHERNET", connection.address].compactMap { $0 }.joined(separator: " ")
    }

    private var columns: [(lower: Double, upper: Double)] {
        let peak = reading.network.map { $0.downBitsPerSecond + $0.upBitsPerSecond }.reduce(Self.smallestPeak, max)
        return reading.network.map { ($0.downBitsPerSecond / peak, $0.upBitsPerSecond / peak) }
    }

    private func rateLine(_ arrow: String, _ bitsPerSecond: Double, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Text(arrow).foregroundStyle(color)
            Text(reading.network.isEmpty ? "--" : NetworkRate.text(bitsPerSecond: bitsPerSecond)).foregroundStyle(Color.latte)
        }
        .font(Theme.readout(16))
    }

    var body: some View {
        let isPouring = down >= Self.activeBitsPerSecond
        let isSteaming = up >= Self.activeBitsPerSecond
        TileFrame(title: "NETWORK", height: 76) {
            Text(connectionText).font(Theme.readout(14)).foregroundStyle(Color.mocha)
        } content: {
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                BrewingSprite(isBrewing: isPouring || isSteaming) {
                    Sprites.kettle(isPouring: isPouring, isSteaming: isSteaming, frame: $0)
                }
                VStack(alignment: .leading, spacing: 0) {
                    rateLine("▼", down, .crema)
                    rateLine("▲", up, .sky)
                }
                .padding(.leading, 10)
                Spacer(minLength: 0)
                HistoryChart(columns: columns, rows: 6)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Network \(connectionText), down \(NetworkRate.text(bitsPerSecond: down)), up \(NetworkRate.text(bitsPerSecond: up))")
    }
}

private struct TileFrame<Accessory: View, Content: View>: View {
    let title: String
    var height: CGFloat = 112
    @ViewBuilder let accessory: Accessory
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).font(Theme.readout(14)).foregroundStyle(Color.mocha)
                Spacer()
                accessory
            }
            .frame(height: 16)
            content
        }
        .lineLimit(1)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: height)
        .background(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.roast, lineWidth: 2))
    }
}
