import IslandCore
import SwiftUI

struct SystemTiles: View {
    @ObservedObject var monitor: SystemMonitor

    var body: some View {
        HStack(spacing: 8) {
            CPUTile(reading: monitor.reading)
            MemoryTile(reading: monitor.reading)
        }
    }
}

private struct CPUTile: View {
    let reading: SystemMonitor.Reading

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
            Text(percent).font(Theme.readout(30)).foregroundStyle(Color.latte)
            Spacer(minLength: 0)
            LoadChart(loads: reading.cpu)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("CPU \(percent), \(temperature)")
    }
}

/// One column per reading, newest on the right: user load in crema with system load on top in sky.
private struct LoadChart: View {
    let loads: [CPULoad]
    private let rows = 8
    private let cell: CGFloat = 4
    private let gap: CGFloat = 2

    var body: some View {
        Canvas { context, _ in
            let columns = SystemMonitor.historyLength
            let padded = Array(repeating: CPULoad(user: 0, system: 0), count: columns - loads.count) + loads
            for (column, load) in padded.enumerated() {
                let filled = Int((load.total * Double(rows)).rounded(.up))
                let user = Int((load.user * Double(rows)).rounded())
                for row in 0..<rows {
                    let color: Color = row >= filled ? .roast : row < user ? .crema : .sky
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
                PixelView(sprite: Sprites.cup(contextPercent: share * 100, fillColor: pressureColor, steamFrame: nil), scale: 3)
            }
            Spacer(minLength: 0)
            Text(amount).font(Theme.readout(14)).foregroundStyle(Color.latte)
            Text(swap).font(Theme.readout(14)).foregroundStyle(Color.mocha)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Memory \(percent), \(amount), \(swap)")
    }
}

private struct TileFrame<Accessory: View, Content: View>: View {
    let title: String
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
        .frame(height: 112)
        .background(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.roast, lineWidth: 2))
    }
}
