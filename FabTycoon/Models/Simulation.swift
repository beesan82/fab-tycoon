import Foundation

// MARK: - 1.0 シミュレーションコア（ロット単位の離散シミュレーション）
// 製造と精算は1ゲーム分ずつ進める。フロア上では各リンクの方向・距離・方式から搬送を決め、
// 出発時にキャリアの到着時刻を予約して装置のポートを空ける。到着後は行き先の列から投入順に収容する。
// 行き先が満杯でもキャリアは予約時刻に解放される。ストッカーへの退避と回収には個別のリンクが必要。
// layout が nil の仮想搬送はフロアを使わない既存の計測向け。SimSnapshot はオンライン・オフラインで共有する。

// MARK: - エンティティ

struct GridPoint: Codable, Equatable, Hashable {
    var x: Int
    var y: Int
}

extension CodingUserInfoKey {
    static let requiresFloorCenters = CodingUserInfoKey(rawValue: "requiresFloorCenters")!
}

private extension KeyedDecodingContainer {
    func decodeCenter(centerKey: Key, originKey: Key, size: (width: Int, depth: Int),
                      decoder: Decoder) throws -> FloorPoint {
        let center: FloorPoint
        if contains(centerKey) || decoder.userInfo[.requiresFloorCenters] as? Bool == true {
            center = try decode(FloorPoint.self, forKey: centerKey)
        } else {
            center = FloorPoint(origin: try decode(GridPoint.self, forKey: originKey), size: size)
        }
        // Keep coordinates finite and leave room for the legacy grid projection and its offsets.
        let limit = Double(Int.max) / 2
        guard abs(center.x) < limit, abs(center.y) < limit else {
            throw DecodingError.dataCorruptedError(forKey: centerKey, in: self, debugDescription: "Invalid floor center")
        }
        return center
    }
}

enum LoadPortState: String, Codable, Equatable {
    case empty
    case waiting
    case processing
    case done
}

/// 装置のロードポート（入力キュー容量を兼ねる）
struct LoadPort: Codable, Equatable {
    var lotId: UUID?
    var state: LoadPortState = .empty
    var remainingGameMin: Double = 0
}

/// 既存 EquipmentInstance ＋ 配置・稼働状態
struct ToolInstance: Codable, Equatable, Identifiable {
    var id: UUID
    var modelId: String
    var level: Int
    var purchasedAt: Date
    var center: FloorPoint
    var origin: GridPoint {
        get { center.snappedOrigin(size: footprintSize) }
        set { center = FloorPoint(origin: newValue, size: footprintSize) }
    }
    var footprintSize: (width: Int, depth: Int) {
        FloorLayout.footprintSize(modelId: modelId, rotation: rotation)
    }
    var footprint: FloorFootprint { FloorFootprint(center: center, size: footprintSize) }
    /// 0 / 90 / 180 / 270
    var rotation: Int
    var mirrored: Bool
    var ports: [LoadPort]
    /// 直近24ゲーム時間の稼働率
    var busyEMA: Double = 0
    /// 故障は未実装（1.0 では常に nil）
    var downUntilGameMin: Double? = nil
    /// 処理時間の端数繰越（<= 0）
    var processingRemainderGameMin: Double = 0

    init(instance: EquipmentInstance) {
        id = instance.id
        modelId = instance.modelId
        level = instance.level
        purchasedAt = instance.purchasedAt
        center = FloorPoint(origin: GridPoint(x: 0, y: 0),
                            size: FloorLayout.footprintSize(modelId: instance.modelId, rotation: 0))
        rotation = 0
        mirrored = false
        let portCount = Catalog.model(id: instance.modelId)?.simLoadPortCount ?? 2
        ports = Array(repeating: LoadPort(lotId: nil), count: portCount)
    }

    enum CodingKeys: String, CodingKey {
        case id, modelId, level, purchasedAt, center, rotation, mirrored, ports
        case busyEMA, downUntilGameMin, processingRemainderGameMin
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        modelId = try c.decode(String.self, forKey: .modelId)
        level = try c.decode(Int.self, forKey: .level)
        purchasedAt = try c.decode(Date.self, forKey: .purchasedAt)
        rotation = try c.decode(Int.self, forKey: .rotation)
        mirrored = try c.decode(Bool.self, forKey: .mirrored)
        ports = try c.decode([LoadPort].self, forKey: .ports)
        busyEMA = try c.decode(Double.self, forKey: .busyEMA)
        downUntilGameMin = try c.decodeIfPresent(Double.self, forKey: .downUntilGameMin)
        processingRemainderGameMin = try c.decode(Double.self, forKey: .processingRemainderGameMin)
        let position = try decoder.container(keyedBy: FloorPositionKeys.self)
        center = try position.decodeCenter(centerKey: .center, originKey: .origin,
                                           size: FloorLayout.footprintSize(modelId: modelId, rotation: rotation),
                                           decoder: decoder)
    }
}

enum LotLocation: Codable, Equatable {
    case entry
    case stocker
    /// 残り時間 0 は行き先の待機列。固定設備行きは lot.destination で区別する。
    case inTransit(remainingGameMin: Double, destinationToolId: UUID?)
    /// レール上（P2）。cellIndex は lot.path のインデックス、progress はそのセル内の進み（1 で次セルへ）
    case rail(cellIndex: Int, progress: Double)
    case port(toolId: UUID, portIndex: Int)
}

/// FOUP 1個 = ウェハ25枚
struct Lot: Codable, Equatable, Identifiable {
    var id: UUID
    var nodeId: String
    var productId: String
    var lithoClass: LithoClass
    var wafers: Int = 25
    /// 次に処理するルートステップ
    var stepIndex: Int = 0
    var location: LotLocation
    var destinationToolId: UUID? = nil
    /// 期待良品率（装置寄与を累積）。S4（M-2）以降は通常の欠陥分だけで、異常の上乗せ分は excursionGoodFraction に分ける
    var goodFraction: Double = 1.0
    /// 歩留まり異常による上乗せ分の良品率（原因装置の通過で累積。異常が無ければ 1。S4 で追加）
    var excursionGoodFraction: Double = 1.0
    /// 検査で見逃す割合（検査パスで累積）
    var undetectedFraction: Double = 1.0
    var excursionHits: Int = 0
    var releasedAtGameMin: Double
    var waitedGameMin: Double = 0
    /// 投入時点の学習枚数 W
    var learningWafersAtRelease: Double
    /// v4 からの移行時に残り時間を復元する旧経路
    var path: [GridPoint] = []
    /// 搬送先
    var destination: LotDestination? = nil
    var linkOrigin: LinkNode? = nil
    var linkTravelMinutes: Double? = nil
    var linkMode: TransportMode? = nil
    /// ストッカーの取り扱い完了時刻（これより前は払い出さない）
    var stockerHandlingUntilGameMin: Double = 0
}

extension Lot {
    /// S4 より前のセーブのロットには excursionGoodFraction のキーが無いので 1.0 とみなす。
    /// 既定値のある項目は decodeIfPresent で読む（extension に置いて memberwise init を残す）
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        nodeId = try container.decode(String.self, forKey: .nodeId)
        productId = try container.decode(String.self, forKey: .productId)
        lithoClass = try container.decode(LithoClass.self, forKey: .lithoClass)
        wafers = try container.decodeIfPresent(Int.self, forKey: .wafers) ?? 25
        stepIndex = try container.decodeIfPresent(Int.self, forKey: .stepIndex) ?? 0
        location = try container.decode(LotLocation.self, forKey: .location)
        destinationToolId = try container.decodeIfPresent(UUID.self, forKey: .destinationToolId)
        goodFraction = try container.decodeIfPresent(Double.self, forKey: .goodFraction) ?? 1.0
        excursionGoodFraction = try container.decodeIfPresent(Double.self, forKey: .excursionGoodFraction) ?? 1.0
        undetectedFraction = try container.decodeIfPresent(Double.self, forKey: .undetectedFraction) ?? 1.0
        excursionHits = try container.decodeIfPresent(Int.self, forKey: .excursionHits) ?? 0
        releasedAtGameMin = try container.decode(Double.self, forKey: .releasedAtGameMin)
        waitedGameMin = try container.decodeIfPresent(Double.self, forKey: .waitedGameMin) ?? 0
        learningWafersAtRelease = try container.decode(Double.self, forKey: .learningWafersAtRelease)
        path = try container.decodeIfPresent([GridPoint].self, forKey: .path) ?? []
        destination = try container.decodeIfPresent(LotDestination.self, forKey: .destination)
        linkOrigin = try container.decodeIfPresent(LinkNode.self, forKey: .linkOrigin)
        linkMode = try container.decodeIfPresent(TransportMode.self, forKey: .linkMode)
        linkTravelMinutes = try container.decodeIfPresent(Double.self, forKey: .linkTravelMinutes)
        stockerHandlingUntilGameMin = try container.decodeIfPresent(Double.self, forKey: .stockerHandlingUntilGameMin) ?? 0
    }
}

/// 搬送先
enum LotDestination: Codable, Equatable {
    case tool(UUID)
    case stocker
    case shipping
}

private extension LotDestination {
    var toolId: UUID? {
        if case .tool(let id) = self { return id }
        return nil
    }
    var node: LinkNode {
        switch self {
        case .tool(let id): return .tool(id)
        case .shipping: return .shipping
        case .stocker: return .stocker
        }
    }
}

enum RailDirection: String, Codable, Equatable {
    case north, east, south, west
}

enum RailCellKind: String, Codable, Equatable {
    case straight, corner, branch, merge, cross
}

/// レール1セル（P1 では定義のみ）
struct RailCell: Codable, Equatable {
    var point: GridPoint
    var direction: RailDirection
    var kind: RailCellKind
    var occupantLotId: UUID? = nil
    /// 交差セルの第2枠
    var crossOccupantLotId: UUID? = nil
}

private enum FloorPositionKeys: String, CodingKey {
    case center, origin
}

struct Stocker: Codable, Equatable {
    var center: FloorPoint
    var origin: GridPoint { center.snappedOrigin(size: FloorLayout.stockerSize) }
    var capacity: Int
    var lotIds: [UUID]
    var handlingGameMin: Double

    init(origin: GridPoint = GridPoint(x: 0, y: 0), capacity: Int = 40, lotIds: [UUID] = [],
         handlingGameMin: Double = 10) {
        center = FloorPoint(origin: origin, size: FloorLayout.stockerSize)
        self.capacity = capacity
        self.lotIds = lotIds
        self.handlingGameMin = handlingGameMin
    }

    enum CodingKeys: String, CodingKey {
        case center, capacity, lotIds, handlingGameMin
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        capacity = try c.decode(Int.self, forKey: .capacity)
        lotIds = try c.decode([UUID].self, forKey: .lotIds)
        handlingGameMin = try c.decode(Double.self, forKey: .handlingGameMin)
        let position = try decoder.container(keyedBy: FloorPositionKeys.self)
        center = try position.decodeCenter(centerKey: .center, originKey: .origin,
                                           size: FloorLayout.stockerSize, decoder: decoder)
    }
}

struct EntryPort: Codable, Equatable {
    var center: FloorPoint
    var origin: GridPoint { center.snappedOrigin(size: FloorLayout.entrySize) }

    init(origin: GridPoint = GridPoint(x: 0, y: 0)) {
        center = FloorPoint(origin: origin, size: FloorLayout.entrySize)
    }

    init(from decoder: Decoder) throws {
        let position = try decoder.container(keyedBy: FloorPositionKeys.self)
        center = try position.decodeCenter(centerKey: .center, originKey: .origin,
                                           size: FloorLayout.entrySize, decoder: decoder)
    }
}

struct ShippingPort: Codable, Equatable {
    var center: FloorPoint
    var origin: GridPoint { center.snappedOrigin(size: FloorLayout.shippingSize) }

    init(origin: GridPoint = GridPoint(x: 0, y: 0)) {
        center = FloorPoint(origin: origin, size: FloorLayout.shippingSize)
    }

    init(from decoder: Decoder) throws {
        let position = try decoder.container(keyedBy: FloorPositionKeys.self)
        center = try position.decodeCenter(centerKey: .center, originKey: .origin,
                                           size: FloorLayout.shippingSize, decoder: decoder)
    }
}

// MARK: - 装置のフットプリント・ロードポート（§2.2）

extension EquipmentModel {
    /// ロードポート数：露光・クラスタは3、EUV/High-NA は4、それ以外は2
    var simLoadPortCount: Int {
        switch id {
        case "L1", "L2", "D2", "P3": return 3
        case "L3", "L4": return 4
        default: return 2
        }
    }

    /// フットプリント（幅×奥行、セル）
    var simFootprint: (width: Int, depth: Int) {
        switch id {
        case "L1", "L2": return (4, 3)
        case "L3": return (5, 4)
        case "L4": return (6, 4)
        case "D2", "P3": return (3, 3)
        case "D3", "E2", "E3", "C2", "P2": return (3, 2)
        case "I1", "I2": return (4, 2)
        default: return (2, 2)   // D1, E1, C1, Q1, Q2, Q3, P1
        }
    }
}

// MARK: - ルート生成（§1.4）

enum RouteBuilder {
    /// 露光パス数（= 層数 L）。露光クラスのオーバーライドがあればそれ
    static func lithoPasses(node: NodeSpec, lithoClass: LithoClass?) -> Int {
        Engine.passCount(for: .lithography, node: node, topLitho: lithoClass)
    }

    static func effectivePasses(node: NodeSpec, lithoClass: LithoClass?) -> [ProcessType: Int] {
        Dictionary(uniqueKeysWithValues: ProcessType.allCases.map {
            ($0, Engine.passCount(for: $0, node: node, topLitho: lithoClass))
        })
    }

    /// 工程ステップの列。工程ごとの出現回数は effectivePasses と一致する
    static func routeSteps(node: NodeSpec, lithoClass: LithoClass?) -> [ProcessType] {
        let passes = effectivePasses(node: node, lithoClass: lithoClass)
        let layers = lithoPasses(node: node, lithoClass: lithoClass)
        func count(_ p: ProcessType) -> Int { passes[p] ?? 1 }
        // 後ろの層から循環して数える（1始まりの j 番目 → 層 L − ((j−1) mod L)）
        func countsFromBack(_ n: Int) -> [Int] {
            var result = Array(repeating: 0, count: layers + 1)
            for j in stride(from: 1, through: n, by: 1) {
                result[layers - (j - 1) % layers] += 1
            }
            return result
        }
        // 前の層から循環して数える（j 番目 → 層 ((j−1) mod L) + 1）
        func countsFromFront(_ n: Int) -> [Int] {
            var result = Array(repeating: 0, count: layers + 1)
            for j in stride(from: 1, through: n, by: 1) {
                result[(j - 1) % layers + 1] += 1
            }
            return result
        }

        let implants = countsFromFront(count(.implant))
        // 成膜・エッチの余剰は [成膜, エッチ] ペアとして後ろの層から
        let extraDep = max(0, count(.deposition) - layers)
        let extraEtch = max(0, count(.etching) - layers)
        let extraDeps = countsFromBack(extraDep)
        let extraEtches = countsFromBack(extraEtch)
        let cmps = countsFromBack(count(.cmp))
        let inspectionPasses = count(.inspection)
        var inspections = Array(repeating: 0, count: layers + 1)
        for k in stride(from: 1, through: inspectionPasses, by: 1) {
            let layer = Int((Double(k * layers) / Double(inspectionPasses)).rounded())
            inspections[min(max(layer, 1), layers)] += 1
        }

        var steps: [ProcessType] = []
        for i in 1...layers {
            steps += [.deposition, .lithography, .etching]
            steps += Array(repeating: .implant, count: implants[i])
            for pair in 0..<max(extraDeps[i], extraEtches[i]) {
                if pair < extraDeps[i] { steps.append(.deposition) }
                if pair < extraEtches[i] { steps.append(.etching) }
            }
            steps += Array(repeating: .cmp, count: cmps[i])
            steps += Array(repeating: .inspection, count: inspections[i])
        }
        steps += Array(repeating: .packaging, count: count(.packaging))
        return steps
    }
}

// MARK: - 精算結果・統計

struct LotSettlement: Codable, Equatable {
    var lotId: UUID
    var wafers: Int
    /// 学習・製品倍率適用後のロット歩留まり
    var lotYield: Double
    /// このロットの D_lot = 1 − undetectedFraction
    var detectionRate: Double
    var goodChips: Double
    var detectedDefectChips: Double
    var shippedDefectChips: Double
    var grossYen: Double
    var cogsYen: Double
    var penaltyYen: Double
    var netYen: Double
}

struct SimStats: Codable, Equatable {
    /// 学習 W への加算累計（現行 learningWafers に対応）
    var releasedWafers: Double = 0
    var releasedLots: Int = 0
    var completedLots: Int = 0
    var completedWafers: Double = 0
    var sumLotYield: Double = 0
    var sumDetectionRate: Double = 0
    var sumGoodChips: Double = 0
    var sumDetectedDefectChips: Double = 0
    var sumShippedDefectChips: Double = 0
    var sumNetYen: Double = 0
    /// 先頭16件だけ保持
    var firstCompletions: [LotSettlement] = []
    /// 総売上・原価・市場不良ペナルティの累計（P3。オフライン精算で Stats へ反映する観測値）
    var sumGrossYen: Double = 0
    var sumCogsYen: Double = 0
    var sumPenaltyYen: Double = 0
}

/// SimCore のセーブ用スナップショット（P3、§7.1 の Fab.sim）。lots は投入順
struct SimSnapshot: Codable, Equatable {
    var tools: [ToolInstance]
    var lots: [Lot]
    var stocker: Stocker
    var currentGameMin: Double
    var lastProgressGameMin: Double
    var pendingMinutes: Double
    var wipCap: Int
    var nextLotSerial: Int
    var stats: SimStats
    var throughputEMA: Double
    var yieldEMA: Double
    var detectionEMA: Double
    var incomeEMA: Double
    var cycleTimeEMA: Double
    /// 学習枚数 W の起点（P4）。ロットの learningWafersAtRelease = これ ＋ stats.releasedWafers
    var learningWafersBase: Double = 0
}

extension SimSnapshot {
    /// P4 より前のセーブには learningWafersBase のキーが無いので 0 とみなす
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tools = try container.decode([ToolInstance].self, forKey: .tools)
        lots = try container.decode([Lot].self, forKey: .lots)
        stocker = try container.decode(Stocker.self, forKey: .stocker)
        currentGameMin = try container.decode(Double.self, forKey: .currentGameMin)
        lastProgressGameMin = try container.decode(Double.self, forKey: .lastProgressGameMin)
        pendingMinutes = try container.decode(Double.self, forKey: .pendingMinutes)
        wipCap = try container.decode(Int.self, forKey: .wipCap)
        nextLotSerial = try container.decode(Int.self, forKey: .nextLotSerial)
        stats = try container.decode(SimStats.self, forKey: .stats)
        throughputEMA = try container.decode(Double.self, forKey: .throughputEMA)
        yieldEMA = try container.decode(Double.self, forKey: .yieldEMA)
        detectionEMA = try container.decode(Double.self, forKey: .detectionEMA)
        incomeEMA = try container.decode(Double.self, forKey: .incomeEMA)
        cycleTimeEMA = try container.decode(Double.self, forKey: .cycleTimeEMA)
        learningWafersBase = try container.decodeIfPresent(Double.self, forKey: .learningWafersBase) ?? 0
    }
}

// MARK: - SimCore

struct SimCore {
    /// P1 の仮想搬送遅延（§1.6 の平均ホップ 8セル×3分相当）
    static let virtualTransitGameMin: Double = 24
    static let lotWafers = 25
    static let firstCompletionsLimit = 16
    /// busyEMA の時定数（24ゲーム時間）
    static let busyEMATimeConstantGameMin: Double = 1_440

    var tools: [ToolInstance]
    var lots: [UUID: Lot] = [:]
    /// 投入順（反復はこの順で行い、辞書 lots は直接回さない）
    var lotReleaseOrder: [UUID] = []
    var stocker = Stocker()
    var currentGameMin: Double = 0
    var releaseNodeId: String
    var releaseProductId: String
    var releaseLithoClass: LithoClass
    var research: Engine.ResearchEffects
    var settlementPriceYen: Double
    var wipCap: Int = 200
    var stats = SimStats()
    var nextLotSerial: Int = 0
    /// 学習枚数 W の起点（P4）。sim 作成時点の state.learningWafers[ノード]
    var learningWafersBase: Double = 0

    // MARK: Engine が tick ごとに設定する（P4。スナップショットには含めない）

    /// 歩留まり異常の原因装置（§4・§9-7）。nil なら異常なし
    var excursionToolId: UUID? = nil
    /// 異常の欠陥倍率（工程全体に対する値。原因装置の台数シェアで割り戻して適用する）
    var excursionDefectMultiplier: Double = 1
    /// 市場イベント（汚染事故）によるロット歩留まり倍率。Engine.tick / OfflineProgress が毎回設定する（スナップショットには保存しない）
    var eventYieldMultiplier: Double = 1
    /// false なら投入しない（ノード切替の排出モード）。搬送・処理・払い出しは通常どおり
    var releasesEnabled: Bool = true

    // MARK: 観測専用（P3。シミュレーションの判断には使わない）

    /// 実時間から換算したゲーム分の端数繰越（1 ステップ未満の残り）
    var pendingMinutes: Double = 0
    /// 完了ウェハ/時（時定数 24 ゲーム時間）
    var throughputEMA: Double = 0
    /// 完了ロットの歩留まり（ロット単位、alpha 0.1）
    var yieldEMA: Double = 0
    /// 完了ロットの検出率（ロット単位、alpha 0.1）
    var detectionEMA: Double = 0
    /// 純収入/時（時定数 24 ゲーム時間）
    var incomeEMA: Double = 0
    /// 投入から出荷までのゲーム分（ロット単位、alpha 0.1）
    var cycleTimeEMA: Double = 0
    /// ロット単位の EMA の重み
    static let lotEMAAlpha: Double = 0.1
    /// 時間 EMA（throughputEMA・incomeEMA）の時定数（ゲーム分）
    static let rateEMATimeConstantGameMin: Double = 1_440

    // MARK: 搬送と停止検知

    /// v4 の経路を残り時間に換算する旧セル通過時間（ゲーム分）
    static let railCellGameMin: Double = 3
    /// デッドロック判定：WIP>0 かつこの時間「処理完了・出発・到着」が無い（§1.7）
    static let deadlockGameMin: Double = 60

    /// nil なら仮想搬送（P1）
    var layout: FloorLayout? = nil
    /// 直近の進行イベント（処理完了・出発・到着・精算）の時刻
    var lastProgressGameMin: Double = 0

    var isDeadlocked: Bool {
        !lots.isEmpty && currentGameMin - lastProgressGameMin >= Self.deadlockGameMin
    }

    var deadlockCells: [GridPoint] {
        tools.filter { tool in tool.ports.contains { $0.state == .done } }.map(\.origin)
    }

    private struct Trip {
        var link: TransportLink
        var minutes: Double
        var toolIndex: Int?
    }

    private var outgoing: [LinkNode: [Trip]] = [:]
    private var toolIndices: [UUID: Int] = [:]

    init(state: GameState) {
        self.init(state: state, tools: state.fab.equipment.map { ToolInstance(instance: $0) }, layout: nil)
    }

    /// tools は配置済みの装置。layout が nil なら仮想搬送、あれば直接リンク搬送。
    /// knownPriceYen は呼び出し側が同じ state から計算済みの精算価格（nil なら derived から計算する）
    init(state: GameState, tools: [ToolInstance], layout: FloorLayout?, knownPriceYen: Double? = nil) {
        self.tools = tools
        releaseNodeId = state.fab.currentNodeId
        releaseProductId = state.currentProductId
        releaseLithoClass = Engine.topLithoClass(state: state) ?? .duvDry
        research = Engine.researchEffects(state: state)
        settlementPriceYen = knownPriceYen ?? Engine.derived(state: state).currentPriceYen
        self.layout = layout
        if let layout = layout {
            stocker.center = layout.stocker.center
            stocker.capacity = layout.stocker.capacity
            for (index, tool) in tools.enumerated() { toolIndices[tool.id] = index }
            for link in layout.links {
                var target: Int?
                if case .tool(let id) = link.to {
                    guard let index = toolIndices[id] else { continue }
                    target = index
                }
                let trip = Trip(link: link, minutes: max(1, ceil(layout.travelMinutes(for: link, tools: tools))),
                                toolIndex: target)
                outgoing[link.from, default: []].append(trip)
            }
        }
    }

    // MARK: スナップショット（P3、§7.1）

    /// セーブから復元する。レイアウトは state.fab.layout、装置はスナップショットのもの。
    /// 経路キャッシュ等の派生値は init で作り直す（レイアウトから決定的に決まるので結果は変わらない）
    init(state: GameState, snapshot: SimSnapshot, knownPriceYen: Double? = nil) {
        self.init(state: state, tools: snapshot.tools, layout: state.fab.layout, knownPriceYen: knownPriceYen)
        lots = Dictionary(snapshot.lots.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        lotReleaseOrder = snapshot.lots.map { $0.id }
        stocker = snapshot.stocker
        currentGameMin = snapshot.currentGameMin
        lastProgressGameMin = snapshot.lastProgressGameMin
        pendingMinutes = snapshot.pendingMinutes
        wipCap = snapshot.wipCap
        nextLotSerial = snapshot.nextLotSerial
        stats = snapshot.stats
        throughputEMA = snapshot.throughputEMA
        yieldEMA = snapshot.yieldEMA
        detectionEMA = snapshot.detectionEMA
        incomeEMA = snapshot.incomeEMA
        cycleTimeEMA = snapshot.cycleTimeEMA
        learningWafersBase = snapshot.learningWafersBase
        if layout != nil { recoverLegacyTrips() }
    }

    /// 現在の状態のスナップショット（lots は投入順）
    func snapshot() -> SimSnapshot {
        SimSnapshot(
            tools: tools,
            lots: lotReleaseOrder.compactMap { lots[$0] },
            stocker: stocker,
            currentGameMin: currentGameMin,
            lastProgressGameMin: lastProgressGameMin,
            pendingMinutes: pendingMinutes,
            wipCap: wipCap,
            nextLotSerial: nextLotSerial,
            stats: stats,
            throughputEMA: throughputEMA,
            yieldEMA: yieldEMA,
            detectionEMA: detectionEMA,
            incomeEMA: incomeEMA,
            cycleTimeEMA: cycleTimeEMA,
            learningWafersBase: learningWafersBase
        )
    }

    /// ロットの流れていない初期スナップショット（新規ゲーム・v3 → v4 移行用）。
    /// WIP 上限は運転点、学習 W の起点は現在ノードの state.learningWafers
    static func freshSnapshot(state: GameState, tools: [ToolInstance], layout: FloorLayout?) -> SimSnapshot {
        var core = SimCore(state: state, tools: tools, layout: layout)
        core.wipCap = operatingWipCap(layout: layout)
        core.learningWafersBase = state.learningWafers[state.fab.currentNodeId] ?? 0
        return core.snapshot()
    }

    /// The starter's eleven connected tools support the previous 53-lot operating point.
    static func operatingWipCap(layout: FloorLayout?) -> Int {
        guard let layout else { return 200 }
        var connected: Set<UUID> = []
        for link in layout.links {
            if case .tool(let id) = link.from { connected.insert(id) }
            if case .tool(let id) = link.to { connected.insert(id) }
        }
        return min(200, max(30, 9 + 4 * connected.count))
    }

    /// 初期ラインの初回出荷は空の状態から 3,275 ゲーム分。2,500 分間の仕掛かりを
    /// 引き継ぐと、創業後約 310 tick（実時間約 78 秒）で初回出荷を迎える。
    static let initialWarmUpGameMinutes = 2_500

    /// 新規ゲーム専用の初期スナップショット（GameState.initial だけが使う。移行用の freshSnapshot は空のまま）。
    /// ウォームアップで投入されたロットは実在の仕掛かりとして残すが、統計と学習 W には数えない：
    /// SimStats をゼロに戻し、学習 W の起点も state の値（新規ゲームでは 0）のままにするため、
    /// プレイヤーの実績（総投入・学習曲線）はゲーム開始時点から数え始める。
    /// 仕掛かりロットの learningWafersAtRelease は投入時点の刻印（最大で WIP 上限 × 25 枚分）として残り、
    /// 初回ロット（最初に投入されたロット）の刻印はほぼ 0 なので初回歩留まりは従来どおり 0.6983 になる
    static func warmedInitialSnapshot(state: GameState, tools: [ToolInstance], layout: FloorLayout?) -> SimSnapshot {
        var core = SimCore(state: state, snapshot: freshSnapshot(state: state, tools: tools, layout: layout))
        for _ in 0..<initialWarmUpGameMinutes {
            core.step()
        }
        core.stats = SimStats()
        core.learningWafersBase = state.learningWafers[state.fab.currentNodeId] ?? 0
        return core.snapshot()
    }

    /// 1パスの処理時間（ゲーム分）。§1.3
    static func tPass(model: EquipmentModel, level: Int, throughputMultiplier: Double, uptimeAddition: Double) -> Double {
        let wph = model.nominalWPH * Engine.levelMultiplier(level) * throughputMultiplier
        return Double(lotWafers) / wph * 60 / min(Engine.uptime + uptimeAddition, 0.99)
    }

    /// 連番から決定的なロットIDを作る
    static func lotId(serial: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", serial))!
    }

    // MARK: ルート

    private struct RouteInfo {
        var steps: [ProcessType]
        var passes: [ProcessType: Int]
    }

    private static func node(id: String) -> NodeSpec {
        Catalog.node(id: id) ?? Catalog.defaultNode
    }

    private static func product(id: String) -> ProductSpec {
        Catalog.product(id: id) ?? Catalog.defaultProduct
    }

    private static func routeInfo(nodeId: String, lithoClass: LithoClass,
                                  cache: inout [String: RouteInfo]) -> RouteInfo {
        let key = nodeId + "/" + lithoClass.rawValue
        if let info = cache[key] { return info }
        let spec = Self.node(id: nodeId)
        let info = RouteInfo(steps: RouteBuilder.routeSteps(node: spec, lithoClass: lithoClass),
                             passes: RouteBuilder.effectivePasses(node: spec, lithoClass: lithoClass))
        cache[key] = info
        return info
    }

    // MARK: 行き先選択

    private func toolPass(_ index: Int, models: [EquipmentModel?]) -> Double {
        guard let model = models[index] else { return .infinity }
        return Self.tPass(model: model, level: tools[index].level,
                          throughputMultiplier: research.throughputMultiplier,
                          uptimeAddition: research.uptimeAddition)
    }

    /// 次に処理を開始したときの remainingGameMin（1 パス ＋ 端数繰越。手順 2 と共通）
    private func nextPassGameMin(_ index: Int, models: [EquipmentModel?]) -> Double {
        toolPass(index, models: models) + tools[index].processingRemainderGameMin
    }

    /// 予想待ち：ポート上の残り時間＋搬送中で向かっているロット数 × T_pass
    private func score(_ index: Int, models: [EquipmentModel?], inbound: [UUID: Int]) -> Double {
        let pass = toolPass(index, models: models)
        var total = 0.0
        for port in tools[index].ports {
            switch port.state {
            case .processing: total += port.remainingGameMin
            case .waiting, .done: total += pass
            case .empty: break
            }
        }
        return total + Double(inbound[tools[index].id] ?? 0) * pass
    }

    /// 工程 process・ノード nodeId を処理できる装置のうちスコア最小のもの（同点は index 順）。
    /// requireEmptyPort が true なら .empty ポートを持つ装置だけを候補にする（ストッカー払い出し・投入）
    private func bestTool(process: ProcessType, nodeId: String, requireEmptyPort: Bool,
                          models: [EquipmentModel?], inbound: [UUID: Int]) -> Int? {
        var best: (index: Int, score: Double)?
        for index in tools.indices {
            guard let model = models[index], model.process == process, model.supports(nodeId: nodeId) else { continue }
            if requireEmptyPort && !tools[index].ports.contains(where: { $0.state == .empty }) { continue }
            let s = score(index, models: models, inbound: inbound)
            if best == nil || s < best!.score {
                best = (index, s)
            }
        }
        return best?.index
    }

    /// 装置の台数シェア：容量（公称 WPH × Lv 倍率）÷ 同じ工程でノード nodeId を処理できる装置の容量合計
    /// （§4・§9-7 の異常の割り戻し用。そのロットを処理できる装置群の中でのシェア）
    private func capacityShare(_ index: Int, nodeId: String, models: [EquipmentModel?]) -> Double {
        guard let model = models[index] else { return 1 }
        var own = 0.0
        var total = 0.0
        for i in tools.indices {
            guard let other = models[i], other.process == model.process, other.supports(nodeId: nodeId) else { continue }
            let capacity = other.nominalWPH * Engine.levelMultiplier(tools[i].level)
            total += capacity
            if i == index { own = capacity }
        }
        return own > 0 && total > 0 ? own / total : 1
    }

    /// 搬送中ロットの行き先装置ごとの件数
    private func inboundCounts() -> [UUID: Int] {
        var counts: [UUID: Int] = [:]
        for id in lotReleaseOrder {
            if case .inTransit(_, let dest?)? = lots[id]?.location {
                counts[dest, default: 0] += 1
            }
        }
        return counts
    }

    // MARK: Step

    /// ゲーム内1分進める（§1.2 を P1 仮想搬送に適応）
    mutating func step() {
        let models = tools.map { Catalog.model(id: $0.modelId) }
        var routes: [String: RouteInfo] = [:]
        // 観測 EMA 用（ステップ内の増分を測る）
        let completedWafersBefore = stats.completedWafers
        let netYenBefore = stats.sumNetYen

        // 0. このステップ開始時点の稼働フラグ
        let busy = tools.map { tool in tool.ports.contains { $0.state == .processing } }

        // 1. 処理進行と完了時の歩留まり・検査効果
        for t in tools.indices {
            for p in tools[t].ports.indices where tools[t].ports[p].state == .processing {
                tools[t].ports[p].remainingGameMin -= 1
                let remaining = tools[t].ports[p].remainingGameMin
                guard remaining <= 0 else { continue }
                if let lotId = tools[t].ports[p].lotId, var lot = lots[lotId], let model = models[t] {
                    let route = Self.routeInfo(nodeId: lot.nodeId, lithoClass: lot.lithoClass, cache: &routes)
                    let process = lot.stepIndex < route.steps.count ? route.steps[lot.stepIndex] : model.process
                    let fBase = 1 - (1 - Engine.effectiveYieldFactor(model, level: tools[t].level)) * research.yieldDefectMultiplier
                    let passRoot = 1.0 / Double(max(route.passes[process] ?? 1, 1))
                    // 通常の欠陥（学習で縮む）は goodFraction に積む
                    lot.goodFraction *= pow(fBase, passRoot)
                    if let excursionToolId, tools[t].id == excursionToolId, excursionDefectMultiplier > 1 {
                        // 歩留まり異常（§4・§9-7）：工程全体の倍率を原因装置の台数シェアで割り戻し、欠陥側を拡大する。
                        // M-2（設計 §2.4.5）：異常の上乗せ分（fExc / fBase）は学習では縮まない独立の欠陥として
                        // excursionGoodFraction に分けて積む（両者の積は従来の goodFraction と同じ値）
                        let corrected = 1 + (excursionDefectMultiplier - 1) / capacityShare(t, nodeId: lot.nodeId, models: models)
                        let fExc = max(0.5, 1 - (1 - fBase) * corrected)
                        if fBase > 0 {
                            lot.excursionGoodFraction *= pow(fExc / fBase, passRoot)
                        }
                        lot.excursionHits += 1
                    }
                    if process == .inspection {
                        let dq = min(Engine.maxDetectionRate,
                                     model.detectionBase + Engine.detectionHeadroomBonus * (1 - tools[t].busyEMA))
                        lot.undetectedFraction *= pow(1 - dq, 1.0 / Double(max(route.passes[.inspection] ?? 1, 1)))
                    }
                    lot.stepIndex += 1
                    lots[lotId] = lot
                }
                tools[t].ports[p].state = .done
                tools[t].ports[p].remainingGameMin = 0
                tools[t].processingRemainderGameMin = remaining
                lastProgressGameMin = currentGameMin
            }
        }

        // 2. 処理開始（1台1ロット同時。最も若い待ちポートから）
        for t in tools.indices {
            guard models[t] != nil, !tools[t].ports.contains(where: { $0.state == .processing }),
                  let p = tools[t].ports.firstIndex(where: { $0.state == .waiting }) else { continue }
            tools[t].ports[p].state = .processing
            tools[t].ports[p].remainingGameMin = nextPassGameMin(t, models: models)
            tools[t].processingRemainderGameMin = 0
        }

        // 3〜6. 出発・搬送・ストッカー払い出し・投入（layout が nil なら仮想搬送、あれば直接リンク搬送）
        if layout == nil {
            stepVirtualTransport(models: models, routes: &routes)
        } else {
            stepLinkTransport(models: models, routes: &routes)
        }

        // 7. 統計（稼働率 EMA・待ち時間）
        currentGameMin += 1
        let alpha = 1 - exp(-1 / Self.busyEMATimeConstantGameMin)
        for t in tools.indices {
            tools[t].busyEMA += ((busy[t] ? 1 : 0) - tools[t].busyEMA) * alpha
            for port in tools[t].ports where port.state == .waiting {
                if let lotId = port.lotId {
                    lots[lotId]?.waitedGameMin += 1
                }
            }
        }

        // 8. 観測 EMA（スループット・純収入。1ステップの増分 × 60 を時/単位に直す）
        let rateAlpha = 1 - exp(-1 / Self.rateEMATimeConstantGameMin)
        throughputEMA += ((stats.completedWafers - completedWafersBefore) * 60 - throughputEMA) * rateAlpha
        incomeEMA += ((stats.sumNetYen - netYenBefore) * 60 - incomeEMA) * rateAlpha
    }

    // MARK: 仮想搬送（P1）

    /// 手順 3〜6 の仮想搬送（固定遅延）
    private mutating func stepVirtualTransport(models: [EquipmentModel?], routes: inout [String: RouteInfo]) {
        // 3. 出発（次工程の装置のうちスコア最小へ。出荷は常に出す）
        //    処理済みロットは行き先の空きを待たず即座に出発し、ポートを空ける（再入工程の循環待ちデッドロック回避）。
        //    収容は到着時に行う（手順4）。次工程を処理できる装置が無い場合のみ .done のまま留まる
        var inbound = inboundCounts()
        for t in tools.indices {
            for p in tools[t].ports.indices where tools[t].ports[p].state == .done {
                guard let lotId = tools[t].ports[p].lotId, var lot = lots[lotId] else { continue }
                let route = Self.routeInfo(nodeId: lot.nodeId, lithoClass: lot.lithoClass, cache: &routes)
                if lot.stepIndex >= route.steps.count {
                    lot.location = .inTransit(remainingGameMin: Self.virtualTransitGameMin, destinationToolId: nil)
                    lot.destinationToolId = nil
                } else if let dest = bestTool(process: route.steps[lot.stepIndex], nodeId: lot.nodeId,
                                              requireEmptyPort: false, models: models, inbound: inbound) {
                    let destId = tools[dest].id
                    lot.location = .inTransit(remainingGameMin: Self.virtualTransitGameMin, destinationToolId: destId)
                    lot.destinationToolId = destId
                    inbound[destId, default: 0] += 1
                } else {
                    continue   // 次工程を処理できる装置が無い：.done のままポートに留まる
                }
                lots[lotId] = lot
                tools[t].ports[p] = LoadPort(lotId: nil)
                lastProgressGameMin = currentGameMin
            }
        }

        // 4. 搬送・到着
        let transitIds = lotReleaseOrder.filter {
            if case .inTransit? = lots[$0]?.location { return true }
            return false
        }
        var shippedIds: Set<UUID> = []
        for lotId in transitIds {
            guard var lot = lots[lotId],
                  case .inTransit(let remainingBefore, let destId) = lot.location else { continue }
            let remaining = remainingBefore - 1
            lot.location = .inTransit(remainingGameMin: remaining, destinationToolId: destId)
            if remaining <= 0 {
                if let destId {
                    if let t = tools.firstIndex(where: { $0.id == destId }),
                       let p = tools[t].ports.firstIndex(where: { $0.state == .empty }) {
                        tools[t].ports[p] = LoadPort(lotId: lotId, state: .waiting, remainingGameMin: 0)
                        lot.location = .port(toolId: destId, portIndex: p)
                        lot.destinationToolId = nil
                        lastProgressGameMin = currentGameMin
                    } else if stocker.lotIds.count < stocker.capacity {
                        stocker.lotIds.append(lotId)
                        lot.location = .stocker
                        lot.destinationToolId = nil
                        lastProgressGameMin = currentGameMin
                    } else {
                        // 置き場が無い：次ステップで再試行
                        lot.location = .inTransit(remainingGameMin: 0, destinationToolId: destId)
                    }
                } else {
                    lastProgressGameMin = currentGameMin
                    settle(lot)
                    shippedIds.insert(lotId)
                    lots[lotId] = nil
                    continue
                }
            }
            lots[lotId] = lot
        }
        if !shippedIds.isEmpty {
            lotReleaseOrder.removeAll { shippedIds.contains($0) }
        }

        // 5. ストッカー払い出し（空きポートのある候補へ）
        inbound = inboundCounts()
        let stockedIds = stocker.lotIds
        for lotId in stockedIds {
            guard var lot = lots[lotId] else { continue }
            let route = Self.routeInfo(nodeId: lot.nodeId, lithoClass: lot.lithoClass, cache: &routes)
            guard lot.stepIndex < route.steps.count,
                  let dest = bestTool(process: route.steps[lot.stepIndex], nodeId: lot.nodeId,
                                      requireEmptyPort: true, models: models, inbound: inbound)
            else { continue }
            let destId = tools[dest].id
            lot.location = .inTransit(remainingGameMin: Self.virtualTransitGameMin, destinationToolId: destId)
            lot.destinationToolId = destId
            lots[lotId] = lot
            inbound[destId, default: 0] += 1
            stocker.lotIds.removeAll { $0 == lotId }
        }

        // 6. 投入（プル方式。先頭工程の装置に空きポートがあるときだけ、WIP 上限未満で1ロット。排出モードでは止める）
        if releasesEnabled && lots.count < wipCap {
            let route = Self.routeInfo(nodeId: releaseNodeId, lithoClass: releaseLithoClass, cache: &routes)
            if let first = route.steps.first {
                if let dest = bestTool(process: first, nodeId: releaseNodeId, requireEmptyPort: true,
                                       models: models, inbound: inbound) {
                    nextLotSerial += 1
                    let destId = tools[dest].id
                    let lot = Lot(
                        id: Self.lotId(serial: nextLotSerial),
                        nodeId: releaseNodeId,
                        productId: releaseProductId,
                        lithoClass: releaseLithoClass,
                        wafers: Self.lotWafers,
                        location: .inTransit(remainingGameMin: Self.virtualTransitGameMin, destinationToolId: destId),
                        destinationToolId: destId,
                        releasedAtGameMin: currentGameMin,
                        learningWafersAtRelease: learningWafersBase + stats.releasedWafers
                    )
                    lots[lot.id] = lot
                    lotReleaseOrder.append(lot.id)
                    stats.releasedWafers += Double(Self.lotWafers)
                    stats.releasedLots += 1
                }
            }
        }
    }

    // MARK: Direct transport

    /// Already dispatched loads keep their booked arrival when a link is edited.
    /// Old rail loads finish their remaining journey without occupying a carrier.
    private mutating func recoverLegacyTrips() {
        for id in lotReleaseOrder {
            guard var lot = lots[id] else { continue }
            let remaining: Double
            switch lot.location {
            case .rail(let index, let progress):
                remaining = max(0, ceil((Double(lot.path.count) - Double(max(0, index)) - progress) * Self.railCellGameMin))
                lot.path = []
            case .inTransit(let time, let target):
                if lot.linkOrigin != nil, case .tool(let dest)? = lot.destination, toolIndices[dest] != nil { continue }
                if lot.linkOrigin != nil, lot.destination == .shipping || lot.destination == .stocker { continue }
                remaining = max(0, time)
                if lot.destination == nil { lot.destination = target.map(LotDestination.tool) ?? .shipping }
            default: continue
            }
            if lot.destination == nil { lot.destination = lot.destinationToolId.map(LotDestination.tool) ?? .stocker }
            if case .tool(let target)? = lot.destination, toolIndices[target] == nil { lot.destination = .stocker }
            lot.destinationToolId = lot.destination?.toolId
            lot.location = .inTransit(remainingGameMin: remaining, destinationToolId: lot.destinationToolId)
            lots[id] = lot
        }
    }

    private func trip(from source: LinkNode, process: ProcessType?, nodeId: String,
                      models: [EquipmentModel?], inbound: [UUID: Int]) -> Trip? {
        var best: Trip?
        var bestScore = Double.infinity
        var fallback: Trip?
        for candidate in outgoing[source] ?? [] {
            if candidate.link.to == .stocker { fallback = candidate; continue }
            guard let process else {
                if candidate.link.to == .shipping { return candidate }
                continue
            }
            guard let t = candidate.toolIndex, let model = models[t],
                  model.process == process, model.supports(nodeId: nodeId) else { continue }
            let total = candidate.minutes + score(t, models: models, inbound: inbound)
            if total < bestScore { best = candidate; bestScore = total }
        }
        // Drop-off and collection require separate, directed stocker links.
        if let best { return best }
        guard let fallback, source != .stocker else { return nil }
        // Release only if the buffer also has a way to the required first process.
        if source == .entry {
            guard let process, (outgoing[.stocker] ?? []).contains(where: { trip in
                guard let index = trip.toolIndex, let model = models[index] else { return false }
                return model.process == process && model.supports(nodeId: nodeId)
            }) else { return nil }
        }
        return fallback
    }

    private struct Lane: Hashable {
        var from: LinkNode
        var to: LinkNode
    }

    private mutating func dispatch(_ lot: inout Lot, on trip: Trip,
                                   bookings: inout [Lane: [Double]], inbound: inout [UUID: Int]) {
        let lane = Lane(from: trip.link.from, to: trip.link.to)
        var times = bookings[lane] ?? []
        let capacity = max(1, trip.link.mode.capacity)
        // The latest C arrivals bound the next availability of C dedicated carriers.
        // A reservation has a finite deadline and releases the source port immediately.
        let delay = times.count < capacity ? 0 : times[times.count - capacity]
        let remaining = delay + trip.minutes
        times.append(remaining)
        times.sort()
        bookings[lane] = times
        let destination: LotDestination
        switch trip.link.to {
        case .tool(let id): destination = .tool(id); inbound[id, default: 0] += 1
        case .stocker: destination = .stocker
        case .shipping: destination = .shipping
        case .entry: return
        }
        lot.destination = destination
        lot.destinationToolId = destination.toolId
        lot.linkOrigin = trip.link.from
        lot.linkTravelMinutes = trip.minutes
        lot.linkMode = trip.link.mode
        lot.location = .inTransit(remainingGameMin: remaining, destinationToolId: destination.toolId)
        lastProgressGameMin = currentGameMin
    }

    private mutating func stepLinkTransport(models: [EquipmentModel?], routes: inout [String: RouteInfo]) {
        var inbound: [UUID: Int] = [:]
        var bookings: [Lane: [Double]] = [:]
        var shipped: Set<UUID> = []
        // Arrival queues are serviced in release order. Zero-time lots reserve no carrier.
        for id in lotReleaseOrder {
            guard var lot = lots[id], case .inTransit(let time, let target) = lot.location,
                  let destination = lot.destination else { continue }
            let remaining = max(0, time - 1)
            if time > 0 { lastProgressGameMin = currentGameMin }
            if remaining == 0 {
                switch destination {
                case .shipping:
                    settle(lot)
                    shipped.insert(id)
                    lots[id] = nil
                    continue
                case .stocker where stocker.lotIds.count < stocker.capacity:
                    stocker.lotIds.append(id)
                    lot.location = .stocker
                    lot.stockerHandlingUntilGameMin = currentGameMin + stocker.handlingGameMin
                case .tool(let toolId):
                    if let t = toolIndices[toolId], let p = tools[t].ports.firstIndex(where: { $0.state == .empty }) {
                        tools[t].ports[p] = LoadPort(lotId: id, state: .waiting, remainingGameMin: 0)
                        lot.location = .port(toolId: toolId, portIndex: p)
                    }
                default: break
                }
                if case .inTransit = lot.location {
                    lot.waitedGameMin += 1
                } else {
                    lot.linkOrigin = nil
                    lot.linkTravelMinutes = nil
                    lot.linkMode = nil
                    lot.destination = nil
                    lot.destinationToolId = nil
                    lots[id] = lot
                    lastProgressGameMin = currentGameMin
                    continue
                }
            } else if let from = lot.linkOrigin {
                bookings[Lane(from: from, to: destination.node), default: []].append(remaining)
            }
            if let target { inbound[target, default: 0] += 1 }
            lot.location = .inTransit(remainingGameMin: remaining, destinationToolId: target)
            lots[id] = lot
        }
        if !shipped.isEmpty { lotReleaseOrder.removeAll { shipped.contains($0) } }
        for lane in bookings.keys { bookings[lane]?.sort() }

        for t in tools.indices {
            for p in tools[t].ports.indices where tools[t].ports[p].state == .done {
                guard let id = tools[t].ports[p].lotId, var lot = lots[id] else { continue }
                let route = Self.routeInfo(nodeId: lot.nodeId, lithoClass: lot.lithoClass, cache: &routes)
                let process = route.steps.indices.contains(lot.stepIndex) ? route.steps[lot.stepIndex] : nil
                guard let next = trip(from: .tool(tools[t].id), process: process, nodeId: lot.nodeId,
                                      models: models, inbound: inbound) else { continue }
                dispatch(&lot, on: next, bookings: &bookings, inbound: &inbound)
                lots[id] = lot
                tools[t].ports[p] = LoadPort(lotId: nil)
            }
        }
        for id in stocker.lotIds {
            guard var lot = lots[id], currentGameMin >= lot.stockerHandlingUntilGameMin else { continue }
            let route = Self.routeInfo(nodeId: lot.nodeId, lithoClass: lot.lithoClass, cache: &routes)
            let process = route.steps.indices.contains(lot.stepIndex) ? route.steps[lot.stepIndex] : nil
            guard let next = trip(from: .stocker, process: process, nodeId: lot.nodeId,
                                  models: models, inbound: inbound) else { continue }
            dispatch(&lot, on: next, bookings: &bookings, inbound: &inbound)
            lots[id] = lot
            stocker.lotIds.removeAll { $0 == id }
        }

        guard releasesEnabled, lots.count < wipCap else { return }
        let route = Self.routeInfo(nodeId: releaseNodeId, lithoClass: releaseLithoClass, cache: &routes)
        guard let first = route.steps.first,
              let next = trip(from: .entry, process: first, nodeId: releaseNodeId,
                              models: models, inbound: inbound) else { return }
        nextLotSerial += 1
        var lot = Lot(id: Self.lotId(serial: nextLotSerial), nodeId: releaseNodeId, productId: releaseProductId,
                      lithoClass: releaseLithoClass, location: .entry, releasedAtGameMin: currentGameMin,
                      learningWafersAtRelease: learningWafersBase + stats.releasedWafers)
        dispatch(&lot, on: next, bookings: &bookings, inbound: &inbound)
        lots[lot.id] = lot
        lotReleaseOrder.append(lot.id)
        stats.releasedWafers += Double(Self.lotWafers)
        stats.releasedLots += 1
    }

    // MARK: 詰まり解消（§1.7）

    /// 「詰まりを解消」：レール上・搬送中のロットと処理済みポートのロットを、投入順に手運びでストッカーへ移す。
    /// ストッカーが満杯になったら残りは投入順に廃棄する。戻り値は (ストッカーへ移した数, 廃棄した数)
    mutating func resolveDeadlockByHandCarry() -> (moved: Int, scrapped: Int) {
        var moved = 0
        var scrappedIds: Set<UUID> = []
        for lotId in lotReleaseOrder {
            guard var lot = lots[lotId] else { continue }
            var port: (toolIndex: Int, portIndex: Int)?
            switch lot.location {
            case .rail, .inTransit:
                break
            case .port(let toolId, let portIndex):
                guard let t = tools.firstIndex(where: { $0.id == toolId }), portIndex < tools[t].ports.count,
                      tools[t].ports[portIndex].state == .done else { continue }
                port = (t, portIndex)
            case .entry, .stocker:
                continue
            }
            if let port = port {
                tools[port.toolIndex].ports[port.portIndex] = LoadPort(lotId: nil)
            }
            if stocker.lotIds.count < stocker.capacity {
                stocker.lotIds.append(lotId)
                lot.location = .stocker
                lot.stockerHandlingUntilGameMin = currentGameMin + stocker.handlingGameMin
                lot.path = []
                lot.linkOrigin = nil
                lot.linkTravelMinutes = nil
                lot.linkMode = nil
                lot.destination = nil
                lot.destinationToolId = nil
                lots[lotId] = lot
                moved += 1
            } else {
                lots[lotId] = nil
                scrappedIds.insert(lotId)
            }
        }
        if !scrappedIds.isEmpty {
            lotReleaseOrder.removeAll { scrappedIds.contains($0) }
        }
        lastProgressGameMin = currentGameMin
        return (moved, scrappedIds.count)
    }

    // MARK: 精算（§4。現行 Engine.tick と同じ式）

    static func settle(lotYield: Double, detectionRate: Double, node: NodeSpec, product: ProductSpec, priceYen: Double)
        -> (goodChips: Double, detectedDefectChips: Double, shippedDefectChips: Double,
            grossYen: Double, cogsYen: Double, penaltyYen: Double, netYen: Double) {
        let grossDies = Double(lotWafers) * Double(product.diesPerWafer)
        let goodDies = grossDies * lotYield
        let defectDies = grossDies - goodDies
        let detectedDies = defectDies * detectionRate
        let shippedDefectDies = defectDies - detectedDies
        let outputChips = goodDies + shippedDefectDies
        let defectMix = outputChips > 0 ? shippedDefectDies / outputChips : 0
        let sale = Engine.netSale(chips: outputChips, defectRate: defectMix, priceYen: priceYen,
                                  penaltyMultiplier: product.marketPenaltyMultiplier)
        let grossYen = outputChips * priceYen
        let cogsYen = grossYen * min(max(product.cogsRate + node.cogsAddition, 0), 0.95)
        return (goodDies, detectedDies, shippedDefectDies, grossYen, cogsYen, sale.penaltyYen,
                sale.revenueYen - cogsYen)
    }

    /// 出荷口に着いたロットを精算して統計に積む
    private mutating func settle(_ lot: Lot) {
        let node = Self.node(id: lot.nodeId)
        let product = Self.product(id: lot.productId)
        // 投入時点の学習曲線で、累積した装置欠陥を欠陥側にスケールする
        let learned = node.yieldMax - (node.yieldMax - node.yieldInit)
            * exp(-lot.learningWafersAtRelease / (node.learnWafers * research.learnWafersMultiplier))
        let scale = node.yieldInit < 1 ? (1 - learned) / (1 - node.yieldInit) : 0
        // M-2（設計 §2.4.5）：異常の欠陥（1 − e）は学習スケールを掛けない独立の欠陥として足す（派生値の式と同じ形）。
        // 異常が無ければ e = 1 で 1 − (1 − g) × scale と同じ値
        let g = lot.goodFraction
        let e = lot.excursionGoodFraction
        let rawYield = 1 - ((1 - g) * scale + g * (1 - e))
        // 市場イベント（汚染事故）の倍率は上限 0.99 で丸めた後に掛ける（倍率 0.9 なら最大でも 0.891）
        let lotYield = min(max(1 - (1 - rawYield) / product.yieldMultiplier, 0), 0.99) * eventYieldMultiplier
        let detectionRate = 1 - lot.undetectedFraction

        let r = Self.settle(lotYield: lotYield, detectionRate: detectionRate, node: node, product: product,
                            priceYen: settlementPriceYen)
        let settlement = LotSettlement(
            lotId: lot.id, wafers: lot.wafers, lotYield: lotYield, detectionRate: detectionRate,
            goodChips: r.goodChips, detectedDefectChips: r.detectedDefectChips,
            shippedDefectChips: r.shippedDefectChips, grossYen: r.grossYen, cogsYen: r.cogsYen,
            penaltyYen: r.penaltyYen, netYen: r.netYen
        )
        stats.completedLots += 1
        stats.completedWafers += Double(Self.lotWafers)
        stats.sumLotYield += lotYield
        stats.sumDetectionRate += detectionRate
        stats.sumGoodChips += r.goodChips
        stats.sumDetectedDefectChips += r.detectedDefectChips
        stats.sumShippedDefectChips += r.shippedDefectChips
        stats.sumNetYen += r.netYen
        stats.sumGrossYen += r.grossYen
        stats.sumCogsYen += r.cogsYen
        stats.sumPenaltyYen += r.penaltyYen
        if stats.firstCompletions.count < Self.firstCompletionsLimit {
            stats.firstCompletions.append(settlement)
        }

        // 観測 EMA（ロット単位）。最初の完了ロットでは 0 からのバイアスを避けてその値で初期化する
        let cycleTime = currentGameMin - lot.releasedAtGameMin
        if stats.completedLots == 1 {
            yieldEMA = lotYield
            detectionEMA = detectionRate
            cycleTimeEMA = cycleTime
        } else {
            yieldEMA += (lotYield - yieldEMA) * Self.lotEMAAlpha
            detectionEMA += (detectionRate - detectionEMA) * Self.lotEMAAlpha
            cycleTimeEMA += (cycleTime - cycleTimeEMA) * Self.lotEMAAlpha
        }
    }
}
