import Foundation

// MARK: - 1.0 シミュレーションコア（ロット単位の離散シミュレーション）
// 設計書 design/redesign-1.0.md §1・§2.2・§4。P1 では搬送をレールではなく固定遅延（仮想搬送）で表す。
// 処理済みロットは行き先の空きを待たず即座に出発し、ポートを空ける（実ファブの AMHS と同様。再入工程の循環待ちデッドロック回避）。
// 収容は到着時に行う（空きポート → ストッカー → 搬送中のまま再試行）。
// 投入はプル方式：先頭工程の装置に空きポートがあり、WIP 上限未満のときだけ1ロット投入する。
// GameState は読むだけで、シミュレーション状態は SimCore 自身が保持する。乱数は使わない。
// P2: layout を与えるとレール搬送モード（Layout.swift の RailGraph による BFS 経路）になる。
// レール搬送はフロー型搬送（design/deadlock-fix-plan-2026-12-06.md 第3章）：レールは塞ぐ資源ではなく、
// 1セル3分で必ず進む非ブロッキングの搬送路。待ちは行き先装置の前の列（経路の最終セルで progress 1）だけに集め、
// 列から空きポートへは投入の古い順に入れる。出発・払い出し・投入は経路のある（閉塞していない）次工程の装置の
// うちスコア（経路セル数×3分＋予想待ち）最小へ向かい、計量・ドライブスルー・ストッカー迂回・循環ループは使わない。
// ロットが待つ相手は装置のポートにいるロットだけなので、待ちの連鎖は長さ2で止まり循環待ちは起きない（設計 §4）。
// 旧方式（1セル1ロットのブロッキング）と撤去した調整の経緯は設計 §1.4 にまとめてある。
// layout が nil なら従来の仮想搬送のまま（P1 の検証値はこの分岐に依存する）。
// P3: SimSnapshot でセーブ（Fab.sim）と相互変換する。EMA 等の観測専用フィールドはシミュレーションの判断に使わない。

// MARK: - エンティティ

struct GridPoint: Codable, Equatable, Hashable {
    var x: Int
    var y: Int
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
    var origin: GridPoint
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
        origin = GridPoint(x: 0, y: 0)
        rotation = 0
        mirrored = false
        let portCount = Catalog.model(id: instance.modelId)?.simLoadPortCount ?? 2
        ports = Array(repeating: LoadPort(lotId: nil), count: portCount)
    }
}

enum LotLocation: Codable, Equatable {
    case entry
    case stocker
    /// destinationToolId が nil なら出荷口行き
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
    /// レール上の経路（出発時に確定。始点・終点のセルを含む）
    var path: [GridPoint] = []
    /// レール搬送の行き先
    var destination: LotDestination? = nil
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
        stockerHandlingUntilGameMin = try container.decodeIfPresent(Double.self, forKey: .stockerHandlingUntilGameMin) ?? 0
    }
}

/// レール搬送の行き先（P2）
enum LotDestination: Codable, Equatable {
    case tool(UUID)
    case stocker
    case shipping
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

struct Stocker: Codable, Equatable {
    var origin: GridPoint = GridPoint(x: 0, y: 0)
    var capacity: Int = 40
    var lotIds: [UUID] = []
    var handlingGameMin: Double = 10
}

struct EntryPort: Codable, Equatable {
    var origin: GridPoint = GridPoint(x: 0, y: 0)
}

struct ShippingPort: Codable, Equatable {
    var origin: GridPoint = GridPoint(x: 0, y: 0)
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

    // MARK: レール搬送（P2）

    /// 1セルの通過時間（ゲーム分、§1.6）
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

    /// レール上で停止しているロットのセル（詰まりのハイライト用）
    var deadlockCells: [GridPoint] {
        var result: [GridPoint] = []
        for id in lotReleaseOrder {
            guard let lot = lots[id], case .rail(let index, let progress) = lot.location,
                  progress >= 0.999, index < lot.path.count else { continue }
            result.append(lot.path[index])
        }
        return result
    }

    private var railGraph: RailGraph?
    private var toolPortCells: [UUID: [GridPoint]] = [:]
    private var entryPortCells: [GridPoint] = []
    private var stockerPortCells: [GridPoint] = []
    private var shippingPortCells: [GridPoint] = []
    /// 経路キャッシュ（レイアウトは SimCore の中では変わらない）。空配列 = 経路なし
    private var railPathCache: [RailPathKey: [GridPoint]] = [:]
    /// R0 経路の点検を済ませたか（SimCore を作った後の最初の step で 1 回だけ走らせる。保存しない）
    private var railRoutesChecked = false

    init(state: GameState) {
        self.init(state: state, tools: state.fab.equipment.map { ToolInstance(instance: $0) }, layout: nil)
    }

    /// tools は配置済みの装置。layout が nil なら仮想搬送、あればレール搬送。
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
            stocker.origin = layout.stocker.origin
            stocker.capacity = layout.stocker.capacity
            let graph = RailGraph(layout: layout)
            railGraph = graph
            for tool in tools {
                toolPortCells[tool.id] = graph.portCells(footprint: layout.cells(of: tool))
            }
            entryPortCells = graph.portCells(footprint: layout.entryCells())
            stockerPortCells = graph.portCells(footprint: layout.stockerCells())
            shippingPortCells = graph.portCells(footprint: layout.shippingCells())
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

    /// WIP 上限の運転点（付録 C.5）。仮想搬送は 200、レール搬送はレールセル数 ＋ 5 を [30, 200] に収める
    /// （16×16 テンプレートはレール 40 セル → 45）
    static func operatingWipCap(layout: FloorLayout?) -> Int {
        guard let layout = layout else { return 200 }
        return min(200, max(30, layout.rails.count + 5))
    }

    /// 新規ゲーム開始時のプリシードにかけるウォームアップ（ゲーム分、P6先行分）。
    /// 創業時点で「既に流れていた仕掛かり」として進めた状態から始め、最初の売上体験を近づける。
    /// 2026-12-06 デッドロック修正トラック（案B）でレール搬送をフロー型に差し替えた後の実測：
    /// 空のラインでは初回ロット完了まで 4,678 ゲーム分（一直線テンプレート・レール 48 セル）。
    /// W と開始後の初回完了 tick（dt 0.25）は W=3,500 → 478 tick、W=4,000 → 304 tick で、
    /// 補間で開始後の初回完了が約 330 tick（400 tick 以内の売上発生に間に合う）になる 3,900 分を採った。
    /// 空ライン初回完了（4,678 分）未満なので、ウォームアップ中にロットは完了しない。
    /// この値はテンプレートと搬送方式の実測に合わせて調整する（経緯は design/deadlock-fix-plan-2026-12-06.md §7.1）
    static let initialWarmUpGameMinutes = 3_900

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

        // 3〜6. 出発・搬送・ストッカー払い出し・投入（layout が nil なら仮想搬送、あればレール搬送）
        if layout == nil {
            stepVirtualTransport(models: models, routes: &routes)
        } else {
            stepRailTransport(models: models, routes: &routes)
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

    // MARK: レール搬送（P2・フロー型搬送）

    /// 経路の端点（ポートセル群）
    private enum RailEndpoint: Hashable {
        case entry, stocker, shipping
        case tool(Int)
        case cell(GridPoint)
    }

    private struct RailPathKey: Hashable {
        var from: RailEndpoint
        var to: RailEndpoint
    }

    private struct RailCandidate {
        var index: Int
        var path: [GridPoint]
        /// 経路セル数 × 3分 ＋ 予想待ち（P1 の score()）。候補同士の順位付けに使う
        var score: Double
    }

    /// 経路の進み（progress）がセルを通り終えたとみなす下限（1/3 を 3 回足した丸め誤差を吸収する）
    private static let railCellDoneThreshold = 1 - 1e-9

    private static func toolId(of destination: LotDestination) -> UUID? {
        if case .tool(let id) = destination { return id }
        return nil
    }

    private func railPorts(_ endpoint: RailEndpoint) -> [GridPoint] {
        switch endpoint {
        case .entry: return entryPortCells
        case .stocker: return stockerPortCells
        case .shipping: return shippingPortCells
        case .tool(let index): return toolPortCells[tools[index].id] ?? []
        case .cell(let point): return [point]
        }
    }

    /// BFS 最短経路（キャッシュつき）。経路が無ければ nil
    private mutating func railPath(from: RailEndpoint, to: RailEndpoint) -> [GridPoint]? {
        let key = RailPathKey(from: from, to: to)
        if let cached = railPathCache[key] {
            return cached.isEmpty ? nil : cached
        }
        let path = railGraph?.shortestPath(from: railPorts(from), to: Set(railPorts(to))) ?? []
        railPathCache[key] = path
        return path.isEmpty ? nil : path
    }

    /// レール上で装置へ向かうロット数（装置ごと。列に並んでいるロットを含む）と、ストッカーへ向かうロット数
    private func railInbound() -> (tools: [UUID: Int], stocker: Int) {
        var counts: [UUID: Int] = [:]
        var stockerCount = 0
        for id in lotReleaseOrder {
            guard let lot = lots[id], case .rail = lot.location else { continue }
            switch lot.destination {
            case .tool(let toolId)?: counts[toolId, default: 0] += 1
            case .stocker?: stockerCount += 1
            case .shipping?, nil: break
            }
        }
        return (counts, stockerCount)
    }

    private func hasTools(process: ProcessType, nodeId: String, models: [EquipmentModel?]) -> Bool {
        models.contains { model in
            guard let model = model else { return false }
            return model.process == process && model.supports(nodeId: nodeId)
        }
    }

    /// 閉塞した装置：この step の出発フェーズで処理済みロットの行き先が見つからず（noDestinationTools）、
    /// 全ポートが処理済みのもの。候補から外し、その列のロットは付け替える（設計 §3.3）。
    /// noDestinationTools は所属を調べるだけで、反復しない
    private func isBlocked(_ index: Int, noDestinationTools: Set<Int>) -> Bool {
        noDestinationTools.contains(index) && tools[index].ports.allSatisfy { $0.state == .done }
    }

    /// 工程 process・ノード nodeId を処理でき、from から経路があり、閉塞していない装置（tool index 順）
    private mutating func railCandidates(process: ProcessType, nodeId: String, from: RailEndpoint,
                                         noDestinationTools: Set<Int>,
                                         models: [EquipmentModel?], inbound: [UUID: Int]) -> [RailCandidate] {
        var result: [RailCandidate] = []
        for index in tools.indices {
            guard let model = models[index], model.process == process, model.supports(nodeId: nodeId) else { continue }
            guard !isBlocked(index, noDestinationTools: noDestinationTools) else { continue }
            guard let path = railPath(from: from, to: .tool(index)) else { continue }
            let wait = score(index, models: models, inbound: inbound)
            result.append(RailCandidate(index: index, path: path,
                                        score: Double(path.count) * Self.railCellGameMin + wait))
        }
        return result
    }

    /// スコア（経路セル数 × 3分 ＋ 予想待ち）最小の候補（同点は tool index 順）。
    /// 予想待ちのみの順位付けも試したが定常スループットは同等（7.90 WPH）だったため、近い装置が選ばれる合計に戻した
    /// （成膜の台間偏り 88.8% / 98.2% は残課題）
    private static func bestCandidate(_ candidates: [RailCandidate]) -> RailCandidate? {
        var best: RailCandidate?
        for candidate in candidates {
            if let current = best, candidate.score >= current.score { continue }
            best = candidate
        }
        return best
    }

    /// cell が行き先 destination のポートセルか（経路の終点の点検用）。
    /// 装置が tools に無ければ toolPortCells に無いので false
    private func railCell(_ cell: GridPoint, isPortOf destination: LotDestination) -> Bool {
        switch destination {
        case .tool(let id): return toolPortCells[id]?.contains(cell) ?? false
        case .stocker: return stockerPortCells.contains(cell)
        case .shipping: return shippingPortCells.contains(cell)
        }
    }

    /// R0 の点検：path[index...] の各セルがレールにあり、隣同士が RailGraph.exits でつながり、
    /// 終点が行き先（tools にある装置・ストッカー・出荷口）のポートセルであること
    private func railRouteIsValid(_ lot: Lot, from index: Int) -> Bool {
        guard let graph = railGraph, index >= 0, index < lot.path.count,
              let destination = lot.destination else { return false }
        for i in index..<lot.path.count {
            guard graph.cells[lot.path[i]] != nil else { return false }
            if i + 1 < lot.path.count {
                let next = lot.path[i + 1]
                guard graph.exits(of: lot.path[i]).contains(where: { $0.to == next }) else { return false }
            }
        }
        return railCell(lot.path[lot.path.count - 1], isPortOf: destination)
    }

    /// 付け替え（設計 §3.3）：現在セル cell から、手順 3 と同じ選び方（出荷が残っていなければ出荷口、
    /// 次工程があれば経路のある閉塞していない候補のうちスコア最小）で経路を引き直す。候補が無ければ
    /// ストッカーへの経路があればストッカーへ（満杯ならポートセルで待つだけで他を塞がないので空きは問わない）。
    /// どちらも無ければ何もせず false（呼び出し側は列のまま待たせる）。progress は新しい経路の先頭セルでの進み
    @discardableResult
    private mutating func rerouteRailLot(_ lotId: UUID, from cell: GridPoint, progress: Double,
                                         noDestinationTools: Set<Int>, models: [EquipmentModel?],
                                         routes: inout [String: RouteInfo]) -> Bool {
        guard var lot = lots[lotId] else { return false }
        let route = Self.routeInfo(nodeId: lot.nodeId, lithoClass: lot.lithoClass, cache: &routes)
        var choice: (path: [GridPoint], destination: LotDestination)?
        if lot.stepIndex >= route.steps.count {
            if let path = railPath(from: .cell(cell), to: .shipping) {
                choice = (path: path, destination: .shipping)
            }
        } else {
            let inbound = railInbound().tools
            let candidates = railCandidates(process: route.steps[lot.stepIndex], nodeId: lot.nodeId,
                                            from: .cell(cell), noDestinationTools: noDestinationTools,
                                            models: models, inbound: inbound)
            if let best = Self.bestCandidate(candidates) {
                choice = (path: best.path, destination: .tool(tools[best.index].id))
            }
        }
        if choice == nil, let path = railPath(from: .cell(cell), to: .stocker) {
            choice = (path: path, destination: .stocker)
        }
        guard let chosen = choice else { return false }
        lot.path = chosen.path
        lot.location = .rail(cellIndex: 0, progress: progress)
        lot.destination = chosen.destination
        lot.destinationToolId = Self.toolId(of: chosen.destination)
        lots[lotId] = lot
        return true
    }

    /// R0 経路の点検（設計 §3.3）。SimCore を作った後の最初の step で 1 回だけ走る。
    /// 経路が崩れたレール上のロット（セーブ復元・レールの描き替え・装置の撤去の直後）を現在セルから付け替える。
    /// 現在セル自体がレールで無ければストッカーへ手運びし、満杯なら廃棄する（reconciledSnapshot と同じ扱い）。
    /// 付け替え先も無ければ、現在セルを最終セルとする列（progress 1）のまま待たせる
    private mutating func checkRailRoutes(models: [EquipmentModel?], routes: inout [String: RouteInfo]) {
        var scrappedIds: Set<UUID> = []
        for lotId in lotReleaseOrder {
            guard var lot = lots[lotId], case .rail(let index, let progress) = lot.location else { continue }
            if railRouteIsValid(lot, from: index) { continue }
            if index >= 0, index < lot.path.count, railGraph?.cells[lot.path[index]] != nil {
                let cell = lot.path[index]
                if !rerouteRailLot(lotId, from: cell, progress: progress, noDestinationTools: [],
                                   models: models, routes: &routes) {
                    lot.path = [cell]
                    lot.location = .rail(cellIndex: 0, progress: 1)
                    lots[lotId] = lot
                }
                continue
            }
            // 現在セルがレールで無い：ストッカーへ手運び（満杯なら廃棄）
            if stocker.lotIds.count < stocker.capacity {
                stocker.lotIds.append(lotId)
                lot.location = .stocker
                lot.stockerHandlingUntilGameMin = currentGameMin + stocker.handlingGameMin
                lot.path = []
                lot.destination = nil
                lot.destinationToolId = nil
                lots[lotId] = lot
            } else {
                lots[lotId] = nil
                scrappedIds.insert(lotId)
            }
        }
        if !scrappedIds.isEmpty {
            lotReleaseOrder.removeAll { scrappedIds.contains($0) }
        }
    }

    /// 出発間隔のルール用：経路の先頭セル（index 0）にいて、まだそのセルを通り終えていない（progress < 1）
    /// ロットの先頭セル。所属を調べるだけで、反復しない
    private func railDepartingCells() -> Set<GridPoint> {
        var cells = Set<GridPoint>()
        for id in lotReleaseOrder {
            guard let lot = lots[id], case .rail(let index, let progress) = lot.location,
                  index == 0, progress < Self.railCellDoneThreshold, let first = lot.path.first else { continue }
            cells.insert(first)
        }
        return cells
    }

    /// 手順 3〜6 のレール搬送（フロー型搬送、design/deadlock-fix-plan-2026-12-06.md 第3章）。
    /// レールは 1 セル 1 ロットで塞ぐ資源ではなく、1 セル 3 分で必ず進む非ブロッキングの搬送路として扱う。
    /// 待ちは行き先装置の前の列（経路の最終セルで progress 1）だけに集め、列のロットは他のロットを塞がない。
    /// 待ちの相手は「装置のポートにいるロット」だけで、ポートのロットは時間と静的な行き先の有無しか待たないので、
    /// 待ちの連鎖は 列 → 待機ポート → 処理中 の長さ 2 で止まり、循環待ちは起きない（設計 §4）。
    /// R0：SimCore を作った後の最初の step だけ、レール上のロットの経路を点検して崩れたものを付け替える。
    /// 3 出発：処理済みロットは、出荷が残っていなければ出荷口（無ければ空きのあるストッカー）、次工程があれば
    ///   経路のある閉塞していない候補のうちスコア最小へ、先頭セルの空きを見ずに出発する。経路のある候補が無く
    ///   工程の装置自体はあればストッカーへ。行き先が決まらなかった装置は noDestinationTools に入れる。
    /// 4 移動：最終セルより手前は前のセルの占有を見ずに進む。最終セルを通り終えたら、出荷口行きは精算、
    ///   ストッカー行きは空きがあれば収容（満杯ならポートセルで待つ）、装置行きはその装置の列に入る。
    ///   列は投入の古い順（lotReleaseOrder）に空きポートの小さい index から入れる。行き先が閉塞した装置なら付け替える。
    /// 5 払い出し：取り扱い時間の過ぎたロットを計量なしで出す。6 投入：WIP 上限未満で 1 ロット。
    ///   5・6 とも出発間隔のルール（同じ先頭セルから出てまだ index 0 にいるロットがいれば出さない）で 3 分に 1 ロット。
    /// 判断に使う反復は tools の index 順・lotReleaseOrder 順・stocker.lotIds 順だけで、乱数は使わない。
    private mutating func stepRailTransport(models: [EquipmentModel?], routes: inout [String: RouteInfo]) {
        // R0. 経路の点検（SimCore を作った後の最初の step だけ）
        if !railRoutesChecked {
            railRoutesChecked = true
            checkRailRoutes(models: models, routes: &routes)
        }

        // この step の出発フェーズで処理済みロットの行き先が見つからなかった装置（保存しない。毎 step 作り直す）
        var noDestinationTools: Set<Int> = []

        // 3. 出発（装置の index 順、ポートの index 順）。行き先が決まれば無条件で出発する
        let inboundState = railInbound()
        var inbound = inboundState.tools
        var stockerInbound = inboundState.stocker
        for t in tools.indices {
            for p in tools[t].ports.indices where tools[t].ports[p].state == .done {
                guard let lotId = tools[t].ports[p].lotId, var lot = lots[lotId] else { continue }
                let route = Self.routeInfo(nodeId: lot.nodeId, lithoClass: lot.lithoClass, cache: &routes)
                let stockerHasRoom = stocker.lotIds.count + stockerInbound < stocker.capacity
                var choice: (path: [GridPoint], destination: LotDestination)?
                if lot.stepIndex >= route.steps.count {
                    if let path = railPath(from: .tool(t), to: .shipping) {
                        choice = (path: path, destination: .shipping)
                    } else if stockerHasRoom, let path = railPath(from: .tool(t), to: .stocker) {
                        choice = (path: path, destination: .stocker)
                    }
                } else {
                    let process = route.steps[lot.stepIndex]
                    let candidates = railCandidates(process: process, nodeId: lot.nodeId, from: .tool(t),
                                                    noDestinationTools: noDestinationTools,
                                                    models: models, inbound: inbound)
                    if let best = Self.bestCandidate(candidates) {
                        choice = (path: best.path, destination: .tool(tools[best.index].id))
                    } else if hasTools(process: process, nodeId: lot.nodeId, models: models), stockerHasRoom,
                              let detour = railPath(from: .tool(t), to: .stocker) {
                        // 経路のある装置は無いが装置自体はある：ストッカーへ退避
                        choice = (path: detour, destination: .stocker)
                    }
                }
                guard let chosen = choice else {
                    // 行き先なし：.done のままポートに留まる
                    noDestinationTools.insert(t)
                    continue
                }
                lot.location = .rail(cellIndex: 0, progress: 0)
                lot.path = chosen.path
                lot.destination = chosen.destination
                lot.destinationToolId = Self.toolId(of: chosen.destination)
                lots[lotId] = lot
                tools[t].ports[p] = LoadPort(lotId: nil)
                switch chosen.destination {
                case .tool(let id): inbound[id, default: 0] += 1
                case .stocker: stockerInbound += 1
                case .shipping: break
                }
                lastProgressGameMin = currentGameMin
            }
        }

        // 4a. 移動・到着（投入順に 1 セル/3 分。前のセルの占有は見ない）
        let railIds = lotReleaseOrder.filter {
            if case .rail? = lots[$0]?.location { return true }
            return false
        }
        var shippedIds: Set<UUID> = []
        for lotId in railIds {
            guard var lot = lots[lotId], case .rail(let index, let progressBefore) = lot.location,
                  index >= 0, index < lot.path.count else { continue }
            let progress = progressBefore + 1 / Self.railCellGameMin
            let last = lot.path.count - 1
            if index < last {
                if progress < Self.railCellDoneThreshold {
                    lot.location = .rail(cellIndex: index, progress: progress)
                } else {
                    lot.location = .rail(cellIndex: index + 1, progress: max(0, progress - 1))
                }
                lots[lotId] = lot
                continue
            }
            // 最終セルも 3 分かけて通る
            if progress < Self.railCellDoneThreshold {
                lot.location = .rail(cellIndex: index, progress: progress)
                lots[lotId] = lot
                continue
            }
            let cell = lot.path[index]
            lot.location = .rail(cellIndex: index, progress: 1)
            guard let destination = lot.destination, railCell(cell, isPortOf: destination) else {
                // 行き先なし、または終点が行き先のポートでない（通常は起きない）：付け替え、できなければ待つ
                lots[lotId] = lot
                if !rerouteRailLot(lotId, from: cell, progress: 0, noDestinationTools: noDestinationTools,
                                   models: models, routes: &routes) {
                    lots[lotId]?.waitedGameMin += 1
                }
                continue
            }
            switch destination {
            case .shipping:
                lastProgressGameMin = currentGameMin
                settle(lot)
                shippedIds.insert(lotId)
                lots[lotId] = nil
                continue
            case .stocker:
                if stocker.lotIds.count < stocker.capacity {
                    stocker.lotIds.append(lotId)
                    lot.location = .stocker
                    lot.stockerHandlingUntilGameMin = currentGameMin + stocker.handlingGameMin
                    lot.path = []
                    lot.destination = nil
                    lot.destinationToolId = nil
                    lastProgressGameMin = currentGameMin
                } else {
                    // ストッカーが満杯：ポートセルで待つ（他のロットを塞がない）
                    lot.waitedGameMin += 1
                }
            case .tool:
                // 装置前の列に入る（ポートへは 4b で投入の古い順に入れる）
                break
            }
            lots[lotId] = lot
        }
        if !shippedIds.isEmpty {
            lotReleaseOrder.removeAll { shippedIds.contains($0) }
        }

        // 4b. 列からポートへ（投入の古い順に、行き先装置の空きポートの小さい index から）
        var toolIndexById: [UUID: Int] = [:]
        for t in tools.indices where toolIndexById[tools[t].id] == nil {
            toolIndexById[tools[t].id] = t
        }
        for lotId in lotReleaseOrder {
            guard var lot = lots[lotId], case .rail(let index, let progress) = lot.location,
                  index >= 0, index == lot.path.count - 1, progress >= Self.railCellDoneThreshold,
                  case .tool(let destId)? = lot.destination, let t = toolIndexById[destId],
                  railCell(lot.path[index], isPortOf: .tool(destId)) else { continue }
            if let p = tools[t].ports.firstIndex(where: { $0.state == .empty }) {
                tools[t].ports[p] = LoadPort(lotId: lotId, state: .waiting, remainingGameMin: 0)
                lot.location = .port(toolId: destId, portIndex: p)
                lot.path = []
                lot.destination = nil
                lot.destinationToolId = nil
                lots[lotId] = lot
                lastProgressGameMin = currentGameMin
            } else if isBlocked(t, noDestinationTools: noDestinationTools),
                      rerouteRailLot(lotId, from: lot.path[index], progress: 0,
                                     noDestinationTools: noDestinationTools, models: models, routes: &routes) {
                // 行き先が閉塞した装置：付け替えた
            } else {
                lots[lotId]?.waitedGameMin += 1
            }
        }

        // 5. ストッカー払い出し（stocker.lotIds の順。取り扱い時間の経過後、計量なしで、
        //    出荷が残っていなければ出荷口、次工程があれば経路のある閉塞していない候補のうちスコア最小へ）
        inbound = railInbound().tools
        var departingCells = railDepartingCells()
        let stockedIds = stocker.lotIds
        for lotId in stockedIds {
            guard var lot = lots[lotId], currentGameMin >= lot.stockerHandlingUntilGameMin else { continue }
            let route = Self.routeInfo(nodeId: lot.nodeId, lithoClass: lot.lithoClass, cache: &routes)
            var choice: (path: [GridPoint], destination: LotDestination)?
            if lot.stepIndex >= route.steps.count {
                if let path = railPath(from: .stocker, to: .shipping) {
                    choice = (path: path, destination: .shipping)
                }
            } else {
                let candidates = railCandidates(process: route.steps[lot.stepIndex], nodeId: lot.nodeId, from: .stocker,
                                                noDestinationTools: noDestinationTools,
                                                models: models, inbound: inbound)
                if let best = Self.bestCandidate(candidates) {
                    choice = (path: best.path, destination: .tool(tools[best.index].id))
                }
            }
            // 出発間隔：同じ先頭セルから出てまだ index 0 にいるロットがいれば、この step は出さない
            guard let chosen = choice, let first = chosen.path.first, !departingCells.contains(first) else { continue }
            lot.location = .rail(cellIndex: 0, progress: 0)
            lot.path = chosen.path
            lot.destination = chosen.destination
            lot.destinationToolId = Self.toolId(of: chosen.destination)
            lots[lotId] = lot
            departingCells.insert(first)
            if let id = Self.toolId(of: chosen.destination) {
                inbound[id, default: 0] += 1
            }
            stocker.lotIds.removeAll { $0 == lotId }
        }

        // 6. 投入（WIP 上限未満で、先頭工程の装置のうち投入口から経路がある閉塞していない候補のスコア最小へ 1 ロット。
        //    出発間隔のルールで投入口ポートセルから 3 分に 1 ロットまで。排出モードでは止める）
        if releasesEnabled && lots.count < wipCap {
            inbound = railInbound().tools
            let route = Self.routeInfo(nodeId: releaseNodeId, lithoClass: releaseLithoClass, cache: &routes)
            if let firstStep = route.steps.first {
                let candidates = railCandidates(process: firstStep, nodeId: releaseNodeId, from: .entry,
                                                noDestinationTools: noDestinationTools,
                                                models: models, inbound: inbound)
                if let best = Self.bestCandidate(candidates), let first = best.path.first,
                   !departingCells.contains(first) {
                    nextLotSerial += 1
                    let destId = tools[best.index].id
                    let lot = Lot(
                        id: Self.lotId(serial: nextLotSerial),
                        nodeId: releaseNodeId,
                        productId: releaseProductId,
                        lithoClass: releaseLithoClass,
                        wafers: Self.lotWafers,
                        location: .rail(cellIndex: 0, progress: 0),
                        destinationToolId: destId,
                        releasedAtGameMin: currentGameMin,
                        learningWafersAtRelease: learningWafersBase + stats.releasedWafers,
                        path: best.path,
                        destination: .tool(destId)
                    )
                    lots[lot.id] = lot
                    lotReleaseOrder.append(lot.id)
                    stats.releasedWafers += Double(Self.lotWafers)
                    stats.releasedLots += 1
                }
            }
        }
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
