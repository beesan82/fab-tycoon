import SwiftUI

struct StockerCard: View {
    @EnvironmentObject private var store: GameStore

    let onClose: () -> Void

    /// ノード別の内訳 1 件
    private struct NodeRow: Identifiable {
        let id: String
        let name: String
        let count: Int
    }

    var body: some View {
        let stocker = store.state.fab.sim?.stocker
        let count = stocker?.lotIds.count ?? 0
        let capacity = stocker?.capacity ?? 0
        let ratio = capacity > 0 ? min(Double(count) / Double(capacity), 1) : 0
        let isFull = capacity > 0 && count >= capacity
        let rows = store.state.fab.sim.map(Self.nodeRows) ?? []
        MapCardContainer(onClose: onClose) {
            VStack(alignment: .leading, spacing: 10) {
                // バー＋「12/12」。満杯は赤＋警告アイコン
                HStack(spacing: 8) {
                    Image(systemName: "square.stack.3d.up.fill")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(Text("ストッカー"))
                    ProgressView(value: ratio)
                        .tint(isFull ? .red : (ratio >= 0.9 ? .orange : .accentColor))
                    Text("\(count)/\(capacity)")
                        .font(.subheadline.bold().monospacedDigit())
                        .foregroundStyle(isFull ? Color.red : Color.primary)
                    if isFull {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .accessibilityLabel(Text("満杯"))
                    }
                }
                // ノード別に「28nm ×5」
                if !rows.isEmpty {
                    HStack(spacing: 12) {
                        ForEach(rows) { row in
                            HStack(spacing: 4) {
                                Text(row.name)
                                    .font(.caption.bold())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                                Text("×\(row.count)")
                                    .font(.subheadline.monospacedDigit())
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    /// stocker.lotIds のロットを nodeId 別に数える（件数の多い順、同数は nodeId 順）
    private static func nodeRows(_ sim: SimSnapshot) -> [NodeRow] {
        let lotsById = Dictionary(sim.lots.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var counts: [String: Int] = [:]
        for lotId in sim.stocker.lotIds {
            guard let lot = lotsById[lotId] else { continue }
            counts[lot.nodeId, default: 0] += 1
        }
        return counts
            .map { nodeId, count in
                NodeRow(id: nodeId, name: Catalog.node(id: nodeId)?.displayName ?? nodeId, count: count)
            }
            .sorted { ($1.count, $0.id) < ($0.count, $1.id) }
    }
}
