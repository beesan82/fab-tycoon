import Foundation

// MARK: - 1.0 レイアウトグラフ（グリッド・配置・レール・接続解析）
// 設計書 design/redesign-1.0.md §1.5〜§1.7・§2。P2 では GameState には組み込まず、
// FloorLayout と ToolInstance の配列を値として扱う（セーブ移行は P3、UI は P4）。
// 座標は x が右、y が下に増える。区画は 8×8 セル、最大 6×6 区画。

// MARK: - 方向

extension RailDirection {
    /// 決定的な反復順（north, east, south, west）
    static let ordered: [RailDirection] = [.north, .east, .south, .west]

    var opposite: RailDirection {
        switch self {
        case .north: return .south
        case .east: return .west
        case .south: return .north
        case .west: return .east
        }
    }

    var rotatedCW: RailDirection {
        switch self {
        case .north: return .east
        case .east: return .south
        case .south: return .west
        case .west: return .north
        }
    }

    var rotatedCCW: RailDirection {
        switch self {
        case .north: return .west
        case .east: return .north
        case .south: return .east
        case .west: return .south
        }
    }

    var delta: (dx: Int, dy: Int) {
        switch self {
        case .north: return (0, -1)
        case .east: return (1, 0)
        case .south: return (0, 1)
        case .west: return (-1, 0)
        }
    }

    var isVertical: Bool { self == .north || self == .south }

    /// 隣接セル a → b の移動方向（隣接していなければ nil）
    static func between(_ a: GridPoint, _ b: GridPoint) -> RailDirection? {
        for d in ordered where a.moved(d) == b {
            return d
        }
        return nil
    }
}

extension GridPoint {
    func moved(_ direction: RailDirection) -> GridPoint {
        let d = direction.delta
        return GridPoint(x: x + d.dx, y: y + d.dy)
    }
}

// MARK: - 区画・フロア

struct ParcelCoord: Codable, Equatable, Hashable {
    var x: Int
    var y: Int
}

enum LinkNode: Codable, Hashable {
    case entry, stocker, shipping
    case tool(UUID)
}

enum TransportMode: String, Codable, CaseIterable, Hashable {
    case manual, efem, oht

    var title: String {
        switch self {
        case .manual: return "人搬入"
        case .efem: return "EFEM直結"
        case .oht: return "OHT"
        }
    }

    var capacity: Int {
        switch self {
        case .manual: return 1
        case .efem: return 2
        case .oht: return 4
        }
    }
}

struct TransportLink: Codable, Equatable, Hashable {
    let from: LinkNode
    let to: LinkNode
    var mode: TransportMode
}

/// Continuous floor coordinates in cells. The centre of grid cell (0, 0) is (0, 0).
struct FloorPoint: Codable, Equatable {
    var x: Double
    var y: Double

    init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    init(origin: GridPoint, size: (width: Int, depth: Int)) {
        self.init(x: Double(origin.x) + Double(size.width - 1) / 2,
                  y: Double(origin.y) + Double(size.depth - 1) / 2)
    }

    /// Grid projection for the existing UI, planner and legacy rail graph.
    func snappedOrigin(size: (width: Int, depth: Int)) -> GridPoint {
        GridPoint(x: Int((x - Double(size.width - 1) / 2).rounded()),
                  y: Int((y - Double(size.depth - 1) / 2).rounded()))
    }
}

struct FloorFootprint {
    let left: Double
    let right: Double
    let top: Double
    let bottom: Double

    init(center: FloorPoint, size: (width: Int, depth: Int)) {
        left = center.x - Double(size.width) / 2
        right = center.x + Double(size.width) / 2
        top = center.y - Double(size.depth) / 2
        bottom = center.y + Double(size.depth) / 2
    }

    func overlaps(_ other: FloorFootprint) -> Bool {
        left < other.right && other.left < right && top < other.bottom && other.top < bottom
    }
}

struct FloorLayout: Codable, Equatable {
    /// 1区画の一辺（セル）
    static let parcelSize = 8
    /// 区画座標の最大値（0...5 → 6×6 区画 = 48×48 セル）
    static let maxParcel = 5
    /// 初期フロア 2×2 区画 = 16×16 セル
    static var initialParcels: Set<ParcelCoord> {
        [ParcelCoord(x: 0, y: 0), ParcelCoord(x: 1, y: 0), ParcelCoord(x: 0, y: 1), ParcelCoord(x: 1, y: 1)]
    }
    /// 固定設備のフットプリント（幅×奥行）
    static let stockerSize: (width: Int, depth: Int) = (2, 2)
    static let entrySize: (width: Int, depth: Int) = (1, 2)
    static let shippingSize: (width: Int, depth: Int) = (1, 2)

    var parcels: Set<ParcelCoord>
    var rails: [RailCell] = [] // v4 migration input
    var links: [TransportLink] = []
    var stocker: Stocker
    var entry: EntryPort
    var shipping: ShippingPort
    /// 敷設費を支払ったレールセル（P6先行分）。撤去時の返金はこの集合に入っているセルだけが対象で、
    /// テンプレート等の無償分は返金 0（無償レールの売却益の抜け穴対策）。
    /// 旧セーブ（このキーを持たない β1 セーブ）では、テンプレート位置と一致しないレールを購入済みとみなす
    var paidRailPoints: Set<GridPoint> = []

    enum CodingKeys: String, CodingKey {
        case links
        case parcels
        case rails
        case stocker
        case entry
        case shipping
        case paidRailPoints
    }

    // MARK: 区画

    /// セルが属する区画（負の座標も床関数で割る）
    func parcel(of cell: GridPoint) -> ParcelCoord {
        let size = Self.parcelSize
        func floorDiv(_ v: Int) -> Int { v >= 0 ? v / size : -((-v + size - 1) / size) }
        return ParcelCoord(x: floorDiv(cell.x), y: floorDiv(cell.y))
    }

    func isPurchased(cell: GridPoint) -> Bool {
        parcels.contains(parcel(of: cell))
    }

    /// A footprint may touch a parcel edge. Every parcel it overlaps with positive area must be purchased.
    func contains(_ footprint: FloorFootprint) -> Bool {
        let size = Double(Self.parcelSize)
        let edge = Double(Self.maxParcel + 1) * size - 0.5
        guard footprint.left >= -0.5, footprint.top >= -0.5,
              footprint.right <= edge, footprint.bottom <= edge,
              footprint.left < footprint.right, footprint.top < footprint.bottom else { return false }

        for y in 0...Self.maxParcel {
            let top = Double(y) * size - 0.5
            guard footprint.top < top + size, top < footprint.bottom else { continue }
            for x in 0...Self.maxParcel {
                let left = Double(x) * size - 0.5
                if footprint.left < left + size, left < footprint.right,
                   !parcels.contains(ParcelCoord(x: x, y: y)) { return false }
            }
        }
        return true
    }

    /// 範囲内・未購入・既存区画と辺で接する区画だけ追加できる（§2.5）
    func canAddParcel(_ coord: ParcelCoord) -> Bool {
        guard (0...Self.maxParcel).contains(coord.x), (0...Self.maxParcel).contains(coord.y),
              !parcels.contains(coord) else { return false }
        let neighbors = [
            ParcelCoord(x: coord.x - 1, y: coord.y), ParcelCoord(x: coord.x + 1, y: coord.y),
            ParcelCoord(x: coord.x, y: coord.y - 1), ParcelCoord(x: coord.x, y: coord.y + 1),
        ]
        return neighbors.contains { parcels.contains($0) }
    }

    @discardableResult
    mutating func addParcel(_ coord: ParcelCoord) -> Bool {
        guard canAddParcel(coord) else { return false }
        parcels.insert(coord)
        return true
    }

    // MARK: フットプリント

    var railIndex: [GridPoint: RailCell] {
        Dictionary(rails.map { ($0.point, $0) }, uniquingKeysWith: { _, last in last })
    }

    /// 回転 90/270 で幅と奥行が入れ替わる（§2.3）
    static func footprintSize(modelId: String, rotation: Int) -> (width: Int, depth: Int) {
        let base: (width: Int, depth: Int) = Catalog.model(id: modelId)?.simFootprint ?? (width: 2, depth: 2)
        let normalized = ((rotation % 360) + 360) % 360
        if normalized == 90 || normalized == 270 {
            return (width: base.depth, depth: base.width)
        }
        return base
    }

    /// origin を左上とする矩形のセル（y → x の順）
    static func cells(origin: GridPoint, size: (width: Int, depth: Int)) -> [GridPoint] {
        var result: [GridPoint] = []
        for dy in 0..<max(size.depth, 0) {
            for dx in 0..<max(size.width, 0) {
                result.append(GridPoint(x: origin.x + dx, y: origin.y + dy))
            }
        }
        return result
    }

    func cells(of tool: ToolInstance) -> [GridPoint] {
        Self.cells(origin: tool.origin, size: Self.footprintSize(modelId: tool.modelId, rotation: tool.rotation))
    }

    func stockerCells() -> [GridPoint] { Self.cells(origin: stocker.origin, size: Self.stockerSize) }
    func entryCells() -> [GridPoint] { Self.cells(origin: entry.origin, size: Self.entrySize) }
    func shippingCells() -> [GridPoint] { Self.cells(origin: shipping.origin, size: Self.shippingSize) }

    /// 固定設備（ストッカー・投入口・出荷口）が占めるセル
    func facilityCells() -> Set<GridPoint> {
        Set(stockerCells() + entryCells() + shippingCells())
    }

    // MARK: 配置バリデーション（§2.4）

    private static let validRotations: Set<Int> = [0, 90, 180, 270]

    /// 装置を origin・rotation に置けない理由（置けるなら nil）。tools のうち同じ id の装置は自分として除外する
    func toolPlacementError(_ tool: ToolInstance, origin: GridPoint, rotation: Int, among tools: [ToolInstance]) -> String? {
        let center = FloorPoint(origin: origin, size: Self.footprintSize(modelId: tool.modelId, rotation: rotation))
        return toolPlacementError(tool, center: center, rotation: rotation, among: tools)
    }

    func toolPlacementError(_ tool: ToolInstance, center: FloorPoint, rotation: Int, among tools: [ToolInstance]) -> String? {
        guard Self.validRotations.contains(rotation) else { return "回転は 0・90・180・270 のいずれかです" }
        let footprint = FloorFootprint(center: center, size: Self.footprintSize(modelId: tool.modelId, rotation: rotation))
        guard contains(footprint) else { return "購入済みの区画の外です" }
        if tools.contains(where: { $0.id != tool.id && footprint.overlaps($0.footprint) }) {
            return "他の装置と重なっています"
        }
        let facilities = [
            FloorFootprint(center: stocker.center, size: Self.stockerSize),
            FloorFootprint(center: entry.center, size: Self.entrySize),
            FloorFootprint(center: shipping.center, size: Self.shippingSize),
        ]
        if facilities.contains(where: { footprint.overlaps($0) }) { return "固定設備と重なっています" }
        let attached = links.filter { $0.mode == .efem && ($0.from == .tool(tool.id) || $0.to == .tool(tool.id)) }
        if !attached.isEmpty {
            var moving = tool
            moving.center = center
            moving.rotation = rotation
            let moved = tools.filter { $0.id != tool.id } + [moving]
            if attached.contains(where: { linkError(for: $0, tools: moved) != nil }) {
                return "EFEM直結の範囲外です。先に搬送方式を変更してください"
            }
        }
        return nil
    }

    /// 検証を通れば origin・rotation・mirrored を設定したコピーを返す。mirrored が nil なら元の値を保つ
    func placed(_ tool: ToolInstance, origin: GridPoint, rotation: Int, among tools: [ToolInstance],
                mirrored: Bool? = nil) -> ToolInstance? {
        let center = FloorPoint(origin: origin, size: Self.footprintSize(modelId: tool.modelId, rotation: rotation))
        return placed(tool, center: center, rotation: rotation, among: tools, mirrored: mirrored)
    }

    func placed(_ tool: ToolInstance, center: FloorPoint, rotation: Int, among tools: [ToolInstance],
                mirrored: Bool? = nil) -> ToolInstance? {
        guard toolPlacementError(tool, center: center, rotation: rotation, among: tools) == nil else { return nil }
        var result = tool
        result.center = center
        result.rotation = rotation
        result.mirrored = mirrored ?? tool.mirrored
        return result
    }

    /// 配置ゴーストの近傍スナップ（β1 実機FB対応）：raw の周囲 radius セル以内で実際に置ける
    /// origin のうち、raw に最も近いもの（マンハッタン距離。同点は y → x の順で決定的）を返す。
    /// raw 自身が置ける場合は raw を返す。範囲内に置ける場所が無ければ nil（ゴーストは raw に出して赤表示）。
    /// ドラッグ配置で指のブレを吸収し、タップ精度に依存しないための補助。
    func snappedOrigin(for tool: ToolInstance, near raw: GridPoint, rotation: Int,
                       among tools: [ToolInstance], radius: Int = 2) -> GridPoint? {
        var candidates: [(point: GridPoint, distance: Int)] = []
        for dy in -radius...radius {
            for dx in -radius...radius {
                let point = GridPoint(x: raw.x + dx, y: raw.y + dy)
                candidates.append((point, abs(dx) + abs(dy)))
            }
        }
        candidates.sort { a, b in
            if a.distance != b.distance { return a.distance < b.distance }
            if a.point.y != b.point.y { return a.point.y < b.point.y }
            return a.point.x < b.point.x
        }
        for candidate in candidates {
            if toolPlacementError(tool, origin: candidate.point, rotation: rotation, among: tools) == nil {
                return candidate.point
            }
        }
        return nil
    }


}

// 旧セーブ互換：paidRailPoints を欠いていても読めるようにする。
// extension に置くことで memberwise init を残す
extension FloorLayout {
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(parcels, forKey: .parcels)
        try c.encode(links, forKey: .links)
        try c.encode(stocker, forKey: .stocker)
        try c.encode(entry, forKey: .entry)
        try c.encode(shipping, forKey: .shipping)
        if !rails.isEmpty { // also supports round-tripping a legacy fixture
            try c.encode(rails, forKey: .rails)
            try c.encode(paidRailPoints, forKey: .paidRailPoints)
        }
    }

    func footprint(of node: LinkNode, tools: [ToolInstance]) -> [GridPoint] {
        switch node {
        case .entry: return entryCells()
        case .shipping: return shippingCells()
        case .stocker: return stockerCells()
        case .tool(let id): return tools.first { $0.id == id }.map { cells(of: $0) } ?? []
        }
    }

    /// Centre-to-centre Euclidean distance, in floor cells.
    func distance(for link: TransportLink, tools: [ToolInstance]) -> Double {
        guard let a = center(of: link.from, tools: tools),
              let b = center(of: link.to, tools: tools) else { return .infinity }
        return hypot(a.x - b.x, a.y - b.y)
    }

    func center(of node: LinkNode, tools: [ToolInstance]) -> FloorPoint? {
        switch node {
        case .entry: return entry.center
        case .shipping: return shipping.center
        case .stocker: return stocker.center
        case .tool(let id): return tools.first { $0.id == id }?.center
        }
    }

    func travelMinutes(for link: TransportLink, tools: [ToolInstance]) -> Double {
        let d = distance(for: link, tools: tools)
        switch link.mode {
        case .manual: return 3 + 2.4 * d
        case .efem: return 1 + 0.5 * d
        case .oht: return 4 + 0.8 * d
        }
    }

    func installCost(for link: TransportLink, tools: [ToolInstance]) -> Double {
        let cells = ceil(distance(for: link, tools: tools))
        switch link.mode {
        case .manual: return 200_000 + cells * 50_000
        case .efem: return 3_000_000 + cells * 200_000
        case .oht: return 5_000_000 + cells * 500_000
        }
    }

    func linkError(for link: TransportLink, tools: [ToolInstance]) -> String? {
        guard link.from != link.to, link.from != .shipping, link.to != .entry else { return "ポートの向きを確認してください" }
        let d = distance(for: link, tools: tools)
        guard d.isFinite else { return "接続先の設備がありません" }
        if link.mode == .efem {
            guard case .tool = link.from, case .tool = link.to, d <= 5 else {
                return "EFEM直結は中心間5セル以内の装置同士に使用できます"
            }
        }
        return nil
    }

    /// A legacy line can be running any supported product or lithography class.
    private static let productionPairs: Set<[ProcessType]> = {
        var pairs = Set<[ProcessType]>()
        for node in Catalog.nodes where Catalog.playableNodeIds.contains(node.id) {
            for litho in LithoClass.allCases {
                let steps = RouteBuilder.routeSteps(node: node, lithoClass: litho)
                for (a, b) in zip(steps, steps.dropFirst()) { pairs.insert([a, b]) }
            }
        }
        return pairs
    }()

    /// Only recipe handoffs and buffer movements can carry a lot. Picking
    /// these from the old directed reachability graph avoids phantom shortcuts.
    mutating func connectProduction(tools: [ToolInstance], newTool: UUID? = nil, migrate: Bool = false) {
        let graph = RailGraph(layout: self)
        let nodes: [LinkNode] = [.entry, .stocker, .shipping] + tools.map { .tool($0.id) }
        var reachable: [LinkNode: Set<GridPoint>] = [:]
        var ports: [LinkNode: [GridPoint]] = [:]
        if migrate {
            for node in nodes {
                let p = graph.portCells(footprint: footprint(of: node, tools: tools))
                ports[node] = p
                reachable[node] = graph.reachableCells(from: p)
            }
        }
        let processes = Dictionary(uniqueKeysWithValues: tools.compactMap { tool in
            Catalog.model(id: tool.modelId).map { (LinkNode.tool(tool.id), $0.process) }
        })
        let steps = RouteBuilder.routeSteps(node: Catalog.defaultNode, lithoClass: nil)
        let pairs = Self.productionPairs
        for a in nodes where a != .shipping {
            for b in nodes where a != b && b != .entry {
                if let id = newTool, a != .tool(id), b != .tool(id) { continue }
                let useful: Bool
                if a == .stocker || b == .stocker { useful = true }
                else if a == .entry { useful = processes[b] == steps.first }
                else if b == .shipping { useful = processes[a] == steps.last }
                else if let x = processes[a], let y = processes[b] { useful = pairs.contains([x, y]) }
                else { useful = false }
                guard useful else { continue }
                if migrate, (reachable[a] ?? []).isDisjoint(with: ports[b] ?? []) { continue }
                if !links.contains(where: { $0.from == a && $0.to == b }) {
                    links.append(TransportLink(from: a, to: b, mode: .manual))
                }
            }
        }
        if migrate { rails.removeAll(); paidRailPoints.removeAll() }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        parcels = try container.decode(Set<ParcelCoord>.self, forKey: .parcels)
        rails = try container.decodeIfPresent([RailCell].self, forKey: .rails) ?? []
        links = try container.decodeIfPresent([TransportLink].self, forKey: .links) ?? []
        stocker = try container.decode(Stocker.self, forKey: .stocker)
        entry = try container.decode(EntryPort.self, forKey: .entry)
        shipping = try container.decode(ShippingPort.self, forKey: .shipping)
        if let paid = try container.decodeIfPresent(Set<GridPoint>.self, forKey: .paidRailPoints) {
            paidRailPoints = paid
        } else {
            // β1 セーブには購入記録が無いため、β1 当時の初期テンプレート（リング型）のレール位置と
            // 一致しないものをプレイヤーが購入したレールとみなす（テンプレ位置の付け替えは記録が
            // 無いので無償扱いになる割り切り）。照合に使うのは現行テンプレートではなく
            // LayoutTemplate.legacyTemplateRailPoints（β1〜β3 のリング位置で固定）：
            // テンプレートを差し替えても旧セーブの復元結果が変わらないようにするため
            paidRailPoints = Set(rails.map { $0.point }).subtracting(LayoutTemplate.legacyTemplateRailPoints)
        }
    }
}

// MARK: - レールグラフ（§1.5）

struct RailGraph {
    let cells: [GridPoint: RailCell]

    init(layout: FloorLayout) {
        cells = layout.railIndex
    }

    /// point から進める隣接セル。直線・コーナー・合流は自セルの向きのみ、分岐・交差は向きと左右。
    /// 隣のレールが逆向き（こちらへ向かってくる）なら進めない。順序は north, east, south, west
    func exits(of point: GridPoint) -> [(direction: RailDirection, to: GridPoint)] {
        guard let cell = cells[point] else { return [] }
        let candidates: [RailDirection]
        switch cell.kind {
        case .straight, .corner, .merge:
            candidates = [cell.direction]
        case .branch, .cross:
            candidates = [cell.direction, cell.direction.rotatedCW, cell.direction.rotatedCCW]
        }
        var result: [(direction: RailDirection, to: GridPoint)] = []
        for d in RailDirection.ordered where candidates.contains(d) {
            let next = point.moved(d)
            if let nextCell = cells[next], nextCell.direction != d.opposite {
                result.append((direction: d, to: next))
            }
        }
        return result
    }

    /// 多始点 BFS。レールのある始点だけを種にし、種がゴールなら [種] を返す。経路は始点・終点を含むセル列
    func shortestPath(from starts: [GridPoint], to goals: Set<GridPoint>) -> [GridPoint]? {
        let seeds = starts.filter { cells[$0] != nil }
        if let hit = seeds.first(where: { goals.contains($0) }) { return [hit] }
        var previous: [GridPoint: GridPoint] = [:]
        var visited = Set<GridPoint>()
        var queue: [GridPoint] = []
        for seed in seeds where !visited.contains(seed) {
            visited.insert(seed)
            queue.append(seed)
        }
        var head = 0
        while head < queue.count {
            let point = queue[head]
            head += 1
            for exit in exits(of: point) where !visited.contains(exit.to) {
                visited.insert(exit.to)
                previous[exit.to] = point
                if goals.contains(exit.to) {
                    var path = [exit.to]
                    var cursor = point
                    path.append(cursor)
                    while let p = previous[cursor] {
                        cursor = p
                        path.append(cursor)
                    }
                    return Array(path.reversed())
                }
                queue.append(exit.to)
            }
        }
        return nil
    }

    /// cell の出口を種にした BFS で goals へ戻る循環経路（先頭は cell、長さ 2 以上）。
    /// cell 自身が goals に含まれていても、1歩以上進んでから最初に goals に着いた経路を返す
    func loopPath(from cell: GridPoint, to goals: Set<GridPoint>) -> [GridPoint]? {
        guard cells[cell] != nil else { return nil }
        let seeds = exits(of: cell).map { $0.to }
        guard let tail = shortestPath(from: seeds, to: goals) else { return nil }
        return [cell] + tail
    }

    /// starts（レールのあるもの）から到達できるセルの集合（始点を含む）
    func reachableCells(from starts: [GridPoint]) -> Set<GridPoint> {
        var visited = Set<GridPoint>()
        var queue: [GridPoint] = []
        for seed in starts where cells[seed] != nil && !visited.contains(seed) {
            visited.insert(seed)
            queue.append(seed)
        }
        var head = 0
        while head < queue.count {
            let point = queue[head]
            head += 1
            for exit in exits(of: point) where !visited.contains(exit.to) {
                visited.insert(exit.to)
                queue.append(exit.to)
            }
        }
        return visited
    }

    /// フットプリントに4近傍で接するレールセル（フットプリント内は除く）。(y, x) 順
    func portCells(footprint: [GridPoint]) -> [GridPoint] {
        let inside = Set(footprint)
        var result = Set<GridPoint>()
        for cell in footprint {
            for d in RailDirection.ordered {
                let next = cell.moved(d)
                if cells[next] != nil && !inside.contains(next) {
                    result.insert(next)
                }
            }
        }
        return result.sorted { ($0.y, $0.x) < ($1.y, $1.x) }
    }
}

// MARK: - 接続解析（§1.7 ライン寸断・未接続装置）

enum LayoutProblem: Equatable {
    /// from nil = 投入口、to nil = 出荷口
    case lineBreak(from: ProcessType?, to: ProcessType?)
    case unconnectedInput(toolId: UUID, modelId: String)
    case unconnectedOutput(toolId: UUID, modelId: String)

    var message: String {
        switch self {
        case .lineBreak(let from, let to):
            let fromName = from?.displayName ?? "投入口"
            let toName = to?.displayName ?? "出荷口"
            return "\(fromName) → \(toName) の搬送リンクが足りません"
        case .unconnectedInput(_, let modelId):
            return "\(Self.modelName(modelId)) が未接続です（入口）"
        case .unconnectedOutput(_, let modelId):
            return "\(Self.modelName(modelId)) が未接続です（出口）"
        }
    }

    private static func modelName(_ modelId: String) -> String {
        Catalog.model(id: modelId)?.name ?? modelId
    }
}

struct LayoutAnalysis {
    var problems: [LayoutProblem]

    /// ライン成立（寸断なし）
    var lineConnected: Bool {
        !problems.contains {
            if case .lineBreak = $0 { return true }
            return false
        }
    }

    /// 施設ノード（投入口・ストッカー・出荷口・装置）
    private typealias Node = LinkNode

    static func analyze(layout: FloorLayout, tools: [ToolInstance], nodeId: String, lithoClass: LithoClass) -> LayoutAnalysis {
        let placedTools = tools.filter { Catalog.model(id: $0.modelId) != nil }
        let nodes: [Node] = [.entry, .stocker, .shipping] + placedTools.map { .tool($0.id) }
        let valid = Set(nodes)
        var edges: [Node: Set<Node>] = [:]
        for link in layout.links where valid.contains(link.from) && valid.contains(link.to) {
            edges[link.from, default: []].insert(link.to)
        }
        func reachable(from seed: Node, through links: [Node: Set<Node>]) -> Set<Node> {
            var seen: Set<Node> = [seed]
            var pending = [seed]
            while let node = pending.popLast() {
                for next in links[node] ?? [] where seen.insert(next).inserted { pending.append(next) }
            }
            return seen
        }
        var incoming: [Node: Set<Node>] = [:]
        for (source, targets) in edges {
            for target in targets { incoming[target, default: []].insert(source) }
        }
        let fromEntry = reachable(from: .entry, through: edges)
        let toShipping = reachable(from: .shipping, through: incoming)
        let steps = RouteBuilder.routeSteps(node: Catalog.node(id: nodeId) ?? Catalog.defaultNode, lithoClass: lithoClass)
        var candidates: [ProcessType: Set<Node>] = [:]
        for tool in placedTools {
            guard let model = Catalog.model(id: tool.modelId), model.supports(nodeId: nodeId) else { continue }
            candidates[model.process, default: []].insert(.tool(tool.id))
        }
        // Carry the actual set of machines reachable at each step. Independent
        // successes at two different machines of the same class cannot form a line.
        var frontier: Set<Node> = [.entry]
        var previous: ProcessType?
        var problems: [LayoutProblem] = []
        for process in steps.map(Optional.some) + [nil] {
            let eligible = process.map { candidates[$0] ?? [] } ?? [.shipping]
            var next = Set<Node>()
            for source in frontier { next.formUnion(edges[source] ?? []) }
            if next.contains(.stocker) { next.formUnion(edges[.stocker] ?? []) }
            frontier = next.intersection(eligible)
            if frontier.isEmpty {
                let problem = LayoutProblem.lineBreak(from: previous, to: process)
                if !problems.contains(problem) { problems.append(problem) }
                // Continue on the far side to report independent downstream gaps.
                frontier = eligible
            }
            previous = process
        }

        // 未接続装置（toolId 文字列順）
        let sortedTools = placedTools.sorted { $0.id.uuidString < $1.id.uuidString }
        for tool in sortedTools where !fromEntry.contains(.tool(tool.id)) {
            problems.append(.unconnectedInput(toolId: tool.id, modelId: tool.modelId))
        }
        for tool in sortedTools where !toShipping.contains(.tool(tool.id)) {
            problems.append(.unconnectedOutput(toolId: tool.id, modelId: tool.modelId))
        }
        return LayoutAnalysis(problems: problems)
    }
}

// MARK: - 工程順（可読性）

enum RouteStepOrder {
    /// ルート（RouteBuilder.routeSteps）で各工程が最初に現れる順位（1始まり）。
    /// フロア上の工程順バッジ（①成膜 → ②露光 → …）と、テンプレートの並びが
    /// 工程順に読めることの検証に使う。ルートに現れない工程は含まれない
    static func ranks(node: NodeSpec, lithoClass: LithoClass?) -> [ProcessType: Int] {
        var result: [ProcessType: Int] = [:]
        for step in RouteBuilder.routeSteps(node: node, lithoClass: lithoClass) where result[step] == nil {
            result[step] = result.count + 1
        }
        return result
    }
}

// MARK: - デフォルト配置テンプレート（§2.6）

enum LayoutTemplate {
    /// β1〜β3 の初期テンプレート（リング型）のレールセルの位置集合（40 セル、スパー 2 セル含む）。
    /// 旧セーブ（paidRailPoints を欠く β1 セーブ）の購入済み判定専用に、位置を固定して保持する。
    /// 現行テンプレートを差し替えても、この集合は絶対に変更しないこと（旧セーブの復元結果が変わる）。
    /// リング形状：上段 y=5 を x=0→15、右端 x=15 を y=6→9、下段 y=9 を x=14→0、左端 x=0 を y=8→6、
    /// ストッカー両脇のスパー (3,6)・(6,6)
    static let legacyTemplateRailPoints: Set<GridPoint> = {
        var points = Set<GridPoint>()
        for x in 0...15 { points.insert(GridPoint(x: x, y: 5)) }
        for y in 6...9 { points.insert(GridPoint(x: 15, y: y)) }
        for x in 0...14 { points.insert(GridPoint(x: x, y: 9)) }
        for y in 6...8 { points.insert(GridPoint(x: 0, y: y)) }
        points.insert(GridPoint(x: 3, y: 6))
        points.insert(GridPoint(x: 6, y: 6))
        return points
    }()

    /// 装置を並べる中央通路の行。セーブ移行時も装置位置を維持する。
    static let templateLaneY = 6

    /// 初期の11台を既存の16×16設備配置に置き、工程間とストッカーへのリンクを設ける。
    static func starter16(equipment: [EquipmentInstance]) -> (layout: FloorLayout, placed: [ToolInstance], stored: [ToolInstance]) {
        let laneY = templateLaneY
        var layout = FloorLayout(
            parcels: FloorLayout.initialParcels,
            stocker: Stocker(origin: GridPoint(x: 3, y: laneY + 1)),
            entry: EntryPort(origin: GridPoint(x: 0, y: laneY - 2)),
            shipping: ShippingPort(origin: GridPoint(x: 15, y: laneY - 2))
        )

        // 配置は機種ごとの出現順。L1 は2台を収めるため90度回転する。
        let slots: [String: [(origin: GridPoint, rotation: Int)]] = [
            "D1": [(GridPoint(x: 1, y: laneY - 2), 0), (GridPoint(x: 3, y: laneY - 2), 0)],
            "L1": [(GridPoint(x: 5, y: laneY - 4), 90), (GridPoint(x: 8, y: laneY - 4), 90)],
            "C1": [(GridPoint(x: 11, y: laneY - 2), 0)],
            "Q1": [(GridPoint(x: 13, y: laneY - 2), 0)],
            "P1": [(GridPoint(x: 1, y: laneY + 1), 0)],
            "E1": [(GridPoint(x: 5, y: laneY + 1), 0), (GridPoint(x: 7, y: laneY + 1), 0), (GridPoint(x: 9, y: laneY + 1), 0)],
            "I1": [(GridPoint(x: 11, y: laneY + 1), 0)],
        ]

        let tools = equipment.map { ToolInstance(instance: $0) }
        var placedByIndex: [Int: ToolInstance] = [:]
        var placedSoFar: [ToolInstance] = []
        var slotUsed: [String: Int] = [:]
        var leftovers: [Int] = []

        // 1周目：スロットに収まる装置
        for (index, tool) in tools.enumerated() {
            let used = slotUsed[tool.modelId] ?? 0
            if let modelSlots = slots[tool.modelId], used < modelSlots.count {
                slotUsed[tool.modelId] = used + 1
                let slot = modelSlots[used]
                if let result = layout.placed(tool, origin: slot.origin, rotation: slot.rotation, among: placedSoFar) {
                    placedByIndex[index] = result
                    placedSoFar.append(result)
                    continue
                }
            }
            leftovers.append(index)
        }

        // 2周目：余剰は y → x の走査順で最初に置ける空きへ（回転 0）
        let maxX = ((layout.parcels.map { $0.x }.max() ?? 0) + 1) * FloorLayout.parcelSize
        let maxY = ((layout.parcels.map { $0.y }.max() ?? 0) + 1) * FloorLayout.parcelSize
        var stored: [ToolInstance] = []
        for index in leftovers {
            let tool = tools[index]
            var result: ToolInstance?
            scan: for y in 0..<maxY {
                for x in 0..<maxX {
                    if let candidate = layout.placed(tool, origin: GridPoint(x: x, y: y), rotation: 0, among: placedSoFar) {
                        result = candidate
                        break scan
                    }
                }
            }
            if let result = result {
                placedByIndex[index] = result
                placedSoFar.append(result)
            } else {
                stored.append(tool)
            }
        }

        let placed = tools.indices.compactMap { placedByIndex[$0] }
        layout.connectProduction(tools: placed)
        return (layout, placed, stored)
    }
}
