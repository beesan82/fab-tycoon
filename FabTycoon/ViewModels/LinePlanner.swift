import Foundation

enum LinePlanner {
    typealias ConnectEnd = LinkNode

    enum ConnectVerdict: Equatable {
        case notNeeded, flows, outOfOrder(Int, Int), blocked
    }

    struct ConnectPlan: Equatable {
        let link: TransportLink
        let verdict: ConnectVerdict
        let cost: Double
        var from: LinkNode { link.from }
        var to: LinkNode { link.to }
        var canCommit: Bool { verdict != .blocked && verdict != .notNeeded }
    }

    static func resolveConnectEnd(at cell: GridPoint, layout: FloorLayout, tools: [ToolInstance]) -> LinkNode? {
        if layout.entryCells().contains(cell) { return .entry }
        if layout.shippingCells().contains(cell) { return .shipping }
        if layout.stockerCells().contains(cell) { return .stocker }
        return tools.first { layout.cells(of: $0).contains(cell) }.map { .tool($0.id) }
    }

    static func planConnection(from: LinkNode, to: LinkNode, mode: TransportMode, state: GameState) -> ConnectPlan {
        let link = TransportLink(from: from, to: to, mode: mode)
        let tools = state.fab.placed
        guard let layout = state.fab.layout else { return ConnectPlan(link: link, verdict: .blocked, cost: 0) }
        if layout.links.contains(where: { $0.from == from && $0.to == to && $0.mode == mode }) {
            return ConnectPlan(link: link, verdict: .notNeeded, cost: 0)
        }
        let cost = layout.installCost(for: link, tools: tools)
        guard layout.linkError(for: link, tools: tools) == nil else {
            return ConnectPlan(link: link, verdict: .blocked, cost: cost)
        }
        let ranks = stepRanks(state: state)
        func rank(_ node: LinkNode) -> Int? {
            guard case .tool(let id) = node, let tool = tools.first(where: { $0.id == id }),
                  let process = Catalog.model(id: tool.modelId)?.process else { return nil }
            return ranks[process]
        }
        let verdict: ConnectVerdict
        if let a = rank(from), let b = rank(to), b != a + 1 { verdict = .outOfOrder(a, b) }
        else { verdict = .flows }
        return ConnectPlan(link: link, verdict: verdict, cost: cost)
    }

    /// ルートの工程順で process の次の工程（⑦PKG などルートの最後なら nil）
    static func suggestedPlacement(state: GameState, tool: ToolInstance, after id: UUID?)
        -> (origin: GridPoint, rotation: Int)? {
        guard let id, let layout = state.fab.layout,
              let source = state.fab.placed.first(where: { $0.id == id }) else {
            return Engine.autoPlaceOrigin(state: state, tool: tool)
        }
        let others = state.fab.placed.filter { $0.id != tool.id }
        var best: (origin: GridPoint, rotation: Int, distance: Double)?
        let size = FloorLayout.parcelSize
        for parcel in layout.parcels {
            for y in parcel.y*size..<(parcel.y+1)*size {
                for x in parcel.x*size..<(parcel.x+1)*size {
                    let origin = GridPoint(x: x, y: y)
                    for rotation in [0, 90] {
                        guard layout.placed(tool, origin: origin, rotation: rotation, among: others) != nil else { continue }
                        let distance = hypot(Double(x-source.origin.x), Double(y-source.origin.y))
                        if let best, (best.distance, best.origin.y, best.origin.x, best.rotation) <= (distance, y, x, rotation) {
                            continue
                        }
                        best = (origin, rotation, distance)
                    }
                }
            }
        }
        return best.map { ($0.origin, $0.rotation) }
    }

    static func nextProcess(after process: ProcessType, ranks: [ProcessType: Int]) -> ProcessType? {
        guard let rank = ranks[process] else { return nil }
        return ranks.first(where: { $0.value == rank + 1 })?.key
    }

    static func nextProcess(after process: ProcessType, state: GameState) -> ProcessType? {
        nextProcess(after: process, ranks: stepRanks(state: state))
    }

    /// 工程順バッジと同じ順位（FloorDrawData と同じ求め方）
    static func stepRanks(state: GameState) -> [ProcessType: Int] {
        RouteStepOrder.ranks(node: Engine.currentNode(state: state), lithoClass: Engine.topLithoClass(state: state))
    }

    /// 「次工程」の既定機種（§4.2）：その工程で設置台数が最も多い機種、無ければその工程で買える最安の機種。
    /// ロック中の機種は除く。どれも買えなければロックされていない最安（確定ボタン側で資金不足として止まる）
    static func defaultModelId(state: GameState, process: ProcessType) -> String? {
        let models = Catalog.models(for: process).filter { Engine.lockReasons(model: $0, state: state).isEmpty }
        guard !models.isEmpty else { return nil }
        var counts: [String: Int] = [:]
        for tool in Engine.installedTools(state: state) {
            counts[tool.modelId, default: 0] += 1
        }
        var mostInstalled: (id: String, count: Int)?
        for model in models {
            let count = counts[model.id] ?? 0
            if count > 0 && count > (mostInstalled?.count ?? 0) {
                mostInstalled = (model.id, count)
            }
        }
        if let mostInstalled { return mostInstalled.id }
        let priced = models.map { (id: $0.id, price: Engine.purchasePriceYen(state: state, model: $0)) }
        if let cheapest = priced
            .filter({ Engine.buyBlockReason(state: state, modelId: $0.id) == nil })
            .min(by: { $0.price < $1.price }) {
            return cheapest.id
        }
        return priced.min(by: { $0.price < $1.price })?.id
    }
}
