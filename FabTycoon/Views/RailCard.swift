import SwiftUI

// MARK: - RailCard・StockerCard（レールセル／ストッカーをタップしたときの下部カード）
// 設計書 design/ui-redesign-2026-12-02.md §3.13。MapCardContainer に入れた下部カード（.sheet にしない）。
// 行列の長さは Engine.railCongestion(state:)（熱色と同じ値）を正とする。
// 助言の文は出さず、行き先が装置なら「その工程を買う」1 ボタン（BuildDrawer をその工程で開く）に置き換える。

struct RailCard: View {
    @EnvironmentObject private var store: GameStore

    let cell: GridPoint
    let onClose: () -> Void
    /// 行き先の工程で BuildDrawer を開く
    let onOpenBuild: (ProcessType?) -> Void

    var body: some View {
        let state = store.state
        let length = Engine.railCongestion(state: state)[cell] ?? 0
        let head = length > 0 ? Self.headLot(state: state, cell: cell) : nil
        let headProcess = head
            .flatMap { MapCardText.destinationToolId(lot: $0) }
            .flatMap { MapCardText.toolProcess(state: state, toolId: $0) }
        MapCardContainer(onClose: onClose) {
            if length > 0 {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: "hourglass")
                            Text("×\(length)")
                                .monospacedDigit()
                        }
                        .font(.headline)
                        .foregroundStyle(Self.heatColor(length))
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text("待ち \(length)"))
                        if let head {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.turn.up.right")
                                    .foregroundStyle(.secondary)
                                Text(MapCardText.destinationText(state: state, lot: head))
                                    .monospacedDigit()
                                    .lineLimit(1)
                            }
                            .font(.subheadline)
                        }
                    }
                    Spacer(minLength: 0)
                    if let headProcess {
                        Button {
                            onOpenBuild(headProcess)
                        } label: {
                            HStack(spacing: 2) {
                                Image(systemName: "plus.circle.fill")
                                Image(systemName: headProcess.symbolName)
                            }
                            .font(.title3)
                            .foregroundStyle(.white)
                            .frame(minWidth: 56, minHeight: 44)
                            .background(RoundedRectangle(cornerRadius: 10).fill(headProcess.accent))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("増設 \(headProcess.displayName)"))
                    }
                }
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.green)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
        }
    }

    /// 熱色（§3.1：黄 2 個 → 橙 4 個 → 赤 6 個以上）
    private static func heatColor(_ length: Int) -> Color {
        if length >= 6 { return .red }
        if length >= Engine.railCongestionOrangeLength { return .orange }
        return .yellow
    }

    /// 行列の先頭ロット。
    /// 停止ロットの置き場所は Engine.railCongestion と同じ（装置前の列のロットは railQueueSlots のセル、
    /// それ以外は lot.path[cellIndex]）。タップしたセルが属する停止区間（railCongestion と同じ連結成分＝停止セルを
    /// RailGraph の exits で向きを問わず結んだもの）を求めてから、先頭を次のように決める。
    /// - 区間に装置前の列のロットがいれば、その装置の列の先頭＝投入の最も古いロット（sim.lots の並びで最初。
    ///   railQueueSlots の k = 0、次にポートへ入るロット）。装置は、タップしたセルに列のロットがいればその装置、
    ///   いなければ区間内で投入の最も古い列のロットの装置（deadlock-fix-plan §5.1）。
    /// - 列のロットがいない区間（途中のセルで止まったロット＝旧セーブ・テスト等）は従来どおり、
    ///   「停止区間の下流端に最も近い」もの。近さは、そのロット自身の経路（lot.path）を現在セルから進行方向へ辿って
    ///   区間の外へ出るまでに通る区間内セルの数で測り、最小のものを先頭とする（0 ＝次のセルがもう区間外＝下流端にいる）。
    ///   分岐・合流で下流端が複数あって同数になったら、待ち時間（waitedGameMin）が長い方、さらに id 順で決める。
    static func headLot(state: GameState, cell: GridPoint) -> Lot? {
        guard let sim = state.fab.sim, let layout = state.fab.layout else { return nil }
        let queueSlots = Engine.railQueueSlots(state: state)

        // 停止ロットとそのセル（Engine.railCongestion と同じ判定・同じ置き場所）
        var stoppedLots: [(lot: Lot, cellIndex: Int, point: GridPoint)] = []
        var stopped = Set<GridPoint>()
        for lot in sim.lots {
            guard case .rail(let cellIndex, let progress) = lot.location, progress >= 0.999,
                  lot.path.indices.contains(cellIndex) else { continue }
            let point = queueSlots[lot.id] ?? lot.path[cellIndex]
            stoppedLots.append((lot, cellIndex, point))
            stopped.insert(point)
        }
        guard stopped.contains(cell) else { return nil }

        // タップしたセルの連結成分
        let graph = RailGraph(layout: layout)
        var neighbors: [GridPoint: Set<GridPoint>] = [:]
        for point in stopped {
            for exit in graph.exits(of: point) where stopped.contains(exit.to) {
                neighbors[point, default: []].insert(exit.to)
                neighbors[exit.to, default: []].insert(point)
            }
        }
        var component: Set<GridPoint> = [cell]
        var queue: [GridPoint] = [cell]
        var head = 0
        while head < queue.count {
            let point = queue[head]
            head += 1
            for next in neighbors[point] ?? [] where !component.contains(next) {
                component.insert(next)
                queue.append(next)
            }
        }

        // 装置前の列：区間にいる列のロットの装置を決め、その装置の列で投入の最も古いロットを先頭にする
        // （stoppedLots は sim.lots の並び＝投入の古い順。railQueueSlots と同じく destination の装置で列を分ける）
        func queueToolId(of entry: (lot: Lot, cellIndex: Int, point: GridPoint)) -> UUID? {
            guard queueSlots[entry.lot.id] != nil, case .tool(let toolId)? = entry.lot.destination else { return nil }
            return toolId
        }
        var headToolId: UUID?
        for entry in stoppedLots where entry.point == cell {
            if let toolId = queueToolId(of: entry) { headToolId = toolId; break }
        }
        if headToolId == nil {
            for entry in stoppedLots where component.contains(entry.point) {
                if let toolId = queueToolId(of: entry) { headToolId = toolId; break }
            }
        }
        if let headToolId {
            return stoppedLots.first(where: { queueToolId(of: $0) == headToolId })?.lot
        }

        // 列でない場合：下流端までの距離が最小の停止ロット
        var best: (lot: Lot, distance: Int)?
        for (lot, cellIndex, point) in stoppedLots where component.contains(point) {
            var distance = 0
            var index = cellIndex + 1
            while index < lot.path.count, component.contains(lot.path[index]) {
                distance += 1
                index += 1
            }
            if let current = best {
                let better = distance < current.distance
                    || (distance == current.distance && lot.waitedGameMin > current.lot.waitedGameMin)
                    || (distance == current.distance && lot.waitedGameMin == current.lot.waitedGameMin
                        && lot.id.uuidString < current.lot.id.uuidString)
                if better { best = (lot, distance) }
            } else {
                best = (lot, distance)
            }
        }
        return best?.lot
    }
}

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
