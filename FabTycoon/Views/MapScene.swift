import SwiftUI
import UIKit  // P5 スプライトの存在確認（UIImage）とメタデータ（NSDataAsset）、触覚、2本指パンの認識器

// MARK: - R1 マップ（全画面フロア＋モードレス直接操作）
// 設計書 design/simcity-rebuild.md §1・§2・§5.1・付録A・付録B。描画コアは旧 FloorGridView から移植。
// 描画は Canvas 1枚に集約し、データは state.fab.layout / placed / sim から FloorDrawData に詰めて渡す。
// 操作はモードレス（タップ選択・長押し持ち上げ・ゴースト配置）。モードはレール敷設（store.railMode）だけ。
// ゴースト表示中・レールモード中もシミュレーションは止めない。

/// フロア北側の施設帯の建物（§1.3）
enum FacilityKind: Hashable { case office, research, library }

/// ゴースト配置の依頼（建設ドロワー・ToolCard の「次工程」から。購入は確定時に課金、倉庫は無料で設置）。
/// fromToolId は初期位置の手がかり（line-build U5）：その装置の下流の置き場の候補にゴーストを出す。
/// nil なら 1 つ前の工程の装置（無ければ投入口）を起点に同じ探索をする
enum PlacementRequest: Equatable {
    case purchase(modelId: String, fromToolId: UUID? = nil)
    case stored(toolId: UUID)
}

/// カメラ移動の依頼（問題リスト・施設ショートカットから）。nonce を変えれば同じ対象でも再度動く
struct MapFocusRequest: Equatable {
    var toolId: UUID? = nil
    var point: GridPoint? = nil
    var nonce: Int
}

/// セル座標 ⇄ 画面座標の変換
struct FloorGridGeometry {
    static let baseCellSize: CGFloat = 24
    static let margin: CGFloat = 8

    let cellSize: CGFloat
    let offset: CGSize

    init(zoom: CGFloat, pan: CGSize) {
        cellSize = Self.baseCellSize * zoom
        offset = CGSize(width: pan.width + Self.margin, height: pan.height + Self.margin)
    }

    /// セルの左上（画面座標）
    func point(_ cell: GridPoint) -> CGPoint {
        CGPoint(x: CGFloat(cell.x) * cellSize + offset.width, y: CGFloat(cell.y) * cellSize + offset.height)
    }

    /// セルの中心（画面座標）
    func center(_ cell: GridPoint) -> CGPoint {
        let p = point(cell)
        return CGPoint(x: p.x + cellSize / 2, y: p.y + cellSize / 2)
    }

    /// origin を左上とする矩形（画面座標）
    func rect(origin: GridPoint, width: Int, depth: Int) -> CGRect {
        let p = point(origin)
        return CGRect(x: p.x, y: p.y, width: CGFloat(width) * cellSize, height: CGFloat(depth) * cellSize)
    }

    /// 画面座標を含むセル
    func cell(at location: CGPoint) -> GridPoint {
        let x = (location.x - offset.width) / cellSize
        let y = (location.y - offset.height) / cellSize
        return GridPoint(x: Int(x.rounded(.down)), y: Int(y.rounded(.down)))
    }

    /// セル単位の座標（セルの左上が整数）→ 画面座標（つなぐドラッグのつまみ・ゴム紐用、trackDRAG S1）
    func point(unit: CGPoint) -> CGPoint {
        CGPoint(x: unit.x * cellSize + offset.width, y: unit.y * cellSize + offset.height)
    }

    /// 画面座標 → セル単位の座標
    func unit(_ location: CGPoint) -> CGPoint {
        CGPoint(x: (location.x - offset.width) / cellSize, y: (location.y - offset.height) / cellSize)
    }
}

/// レール上ロットの表示補間用。sim の currentGameMin が最後に変化した時刻を覚える
final class FloorSimClock {
    private var lastGameMin: Double = -1
    private var changedAt: Double = 0

    /// 最後に sim が進んでからの実秒（進んだらリセット）
    func elapsed(gameMin: Double, now: Double) -> Double {
        if gameMin != lastGameMin {
            lastGameMin = gameMin
            changedAt = now
        }
        return max(0, now - changedAt)
    }
}

/// P5 スプライトのメタデータ（design/redesign-1.0.md §5.1、`sprites/<modelId>.json` 相当）。
/// 実体は Assets.xcassets の `eq_<id>_meta` データセットに同梱した JSON。
/// 登録のある機種だけスプライト描画し、無い機種は従来のベクタ描画にフォールバックする。
struct EquipmentSpriteMeta: Decodable {
    struct Footprint: Decodable { let width: Int; let depth: Int }
    struct PixelSize: Decodable { let width: Int; let height: Int }
    struct Body: Decodable {
        let image: String
        let drawScale: Double
        let anchor: String
        let pixelSize: PixelSize
    }
    struct Layer: Decodable {
        struct RectInBody: Decodable { let x: Double; let y: Double; let width: Double; let height: Double }
        struct Animation: Decodable { let type: String; let periodSec: Double; let squashY: Double; let activeWhen: String }
        let name: String
        let image: String
        let rectInBody: RectInBody
        let animation: Animation
    }
    struct Front: Decodable { let body: Body; let layers: [Layer] }
    struct Orientations: Decodable { let front: Front }
    let modelId: String
    let footprint: Footprint
    let orientations: Orientations
}

enum EquipmentSprites {
    private static var cache: [String: EquipmentSpriteMeta?] = [:]

    /// メタデータが同梱され、かつ本体画像が実在する機種だけを返す（第2ゲートで初期7機種に拡大）
    static func meta(modelId: String) -> EquipmentSpriteMeta? {
        if let hit = cache[modelId] { return hit }
        var result: EquipmentSpriteMeta?
        if let asset = NSDataAsset(name: "eq_\(modelId.lowercased())_meta"),
           let decoded = try? JSONDecoder().decode(EquipmentSpriteMeta.self, from: asset.data),
           UIImage(named: decoded.orientations.front.body.image) != nil {
            result = decoded
        }
        cache[modelId] = result
        return result
    }
}

/// 描画1回分のデータ（state の更新ごとに作り直す。フレームごとには作らない）
struct FloorDrawData {
    struct RailItem {
        let point: GridPoint
        let direction: RailDirection
        /// セル中心から伸ばす腕（出口＋このセルへ入ってくる隣接レールの側）
        let arms: [RailDirection]
    }

    struct ToolItem {
        let tool: ToolInstance
        let process: ProcessType?
        let isStandby: Bool
        let lamp: Color
        /// ポートにいるロット数
        let portLots: Int
        /// ルートで工程が最初に現れる順位（①〜）。工程順バッジ用（β1 実機FB対応）
        let stepRank: Int?
        /// 入力・出力ポートのどちらかがレールにつながっていない
        let isUnconnected: Bool
        /// 稼働率（busyEMA × 100）。123 オーバーレイ用
        let busyPercent: Int
        /// この装置を行き先にしているロット数。123 オーバーレイ用
        let waitingLots: Int
    }

    let layout: FloorLayout
    let rails: [RailItem]
    let tools: [ToolItem]
    let railLots: [Lot]
    let stockerLots: Int
    let entryLots: Int
    let gameMin: Double
    let bottleneckToolId: UUID?
    /// レールセルごとの混雑度（熱色レール用）
    let congestion: [GridPoint: Int]
    /// 装置前の列にいるロット → 描くセル（Engine.railQueueSlots。deadlock-fix-plan §5.1）
    let queueSlots: [UUID: GridPoint]
    /// レール上ロットの品質帯（FOUP の赤帯／緑帯用）
    let lotBands: [UUID: LotQualityBand]
    let stockerCapacity: Int
    /// 仕掛かり数と上限（123 オーバーレイ用）
    let wipCount: Int
    let wipCap: Int
    /// ノード切替の排出中プレート用（切替先の名前と、旧ノードのロットの残数）
    let nodeSwitchTargetName: String?
    let nodeSwitchRemainingWIP: Int
    /// 歩留まり異常中（検査装置の「！」用。ヒント段階に関わらず出す）
    let excursionActive: Bool
    /// ライン寸断の矢印（前工程の出口 → 次工程の入口）
    let lineBreaks: [(from: GridPoint, to: GridPoint)]
    /// シミュレーションが詰まっている（ビネット用）
    let isDeadlocked: Bool
    /// 追跡中の FOUP（黄輪郭用）
    let trackedLotId: UUID?
    /// 本線のセル（投入口 → 出荷口の最短経路。map-declutter §3.2）。経路が無ければ nil＝全セルを本線として描く
    let mainLine: Set<GridPoint>?
    /// 買い足した区画の背骨の本線側／戻り側（line-build 第2段c。LinePlanner.spineSides がレイアウトから再導出する）。
    /// 分類できない区画のセルはどちらにも入らず、mainLine の判定のまま
    let spineMain: Set<GridPoint>
    let spineReturn: Set<GridPoint>

    static let idleLamp = Color.white

    init(state: GameState, layout: FloorLayout, problems: [LayoutProblem], trackedLotId: UUID? = nil) {
        self.layout = layout
        let sim = state.fab.sim
        let nodeId = state.fab.currentNodeId

        // レール：出口と、隣から入ってくる側に腕を描く
        let graph = RailGraph(layout: layout)
        var rails: [RailItem] = []
        for cell in layout.rails {
            var arms = graph.exits(of: cell.point).map { $0.direction }
            if !arms.contains(cell.direction) { arms.append(cell.direction) }
            for d in RailDirection.ordered where !arms.contains(d) {
                let neighbor = cell.point.moved(d)
                if graph.exits(of: neighbor).contains(where: { $0.to == cell.point }) {
                    arms.append(d)
                }
            }
            rails.append(RailItem(point: cell.point, direction: cell.direction, arms: arms))
        }
        self.rails = rails

        var unconnected = Set<UUID>()
        for problem in problems {
            switch problem {
            case .unconnectedInput(let toolId, _), .unconnectedOutput(let toolId, _):
                unconnected.insert(toolId)
            case .lineBreak:
                break
            }
        }

        // 配置は placed、ポート・稼働率は sim の装置を正とする
        let node = Catalog.node(id: nodeId) ?? Catalog.defaultNode
        let stepRanks = RouteStepOrder.ranks(node: node, lithoClass: Engine.topLithoClass(state: state))
        let simTools = Dictionary((sim?.tools ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let lotsById = Dictionary((sim?.lots ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // 原因装置の赤ランプはヒント段階連動（設計書 §3.1・§7-13、案 A）：
        // ヒント 3 段階目まで進み、かつ現ノードで稼働する Q3 があるときだけ赤にする。
        // Q1/Q2 だけでは原因を特定できない＝検査グレードの価値を出すため。満たさなければ通常のランプ決定に任せる
        let hasActiveQ3 = Engine.installedTools(state: state).contains { placed in
            guard placed.modelId == "Q3", let model = Catalog.model(id: placed.modelId) else { return false }
            return Engine.isActive(model, nodeId: nodeId)
        }
        let causeToolId = (state.activeExcursion?.hintsRevealed ?? 0) >= 3 && hasActiveQ3
            ? state.activeExcursion?.causeToolId
            : nil
        var waitingByTool: [UUID: Int] = [:]
        for lot in sim?.lots ?? [] {
            if let dest = lot.destinationToolId { waitingByTool[dest, default: 0] += 1 }
        }
        var tools: [ToolItem] = []
        var bottleneck: (id: UUID, busy: Double)?
        for placedTool in Engine.installedTools(state: state) {
            var tool = placedTool
            if let simTool = simTools[placedTool.id] {
                tool.ports = simTool.ports
                tool.busyEMA = simTool.busyEMA
            }
            let model = Catalog.model(id: tool.modelId)
            let isStandby = model.map { !Engine.isActive($0, nodeId: nodeId) } ?? true
            let states = tool.ports.map { $0.state }
            let stuckDone = tool.ports.contains { port in
                guard port.state == .done, let lotId = port.lotId else { return false }
                return lotsById[lotId]?.destination == nil
            }
            let lamp: Color
            if let causeToolId, causeToolId == tool.id {
                lamp = .red
            } else if unconnected.contains(tool.id) || isStandby {
                lamp = .gray
            } else if stuckDone {
                lamp = .blue
            } else if states.contains(.processing) {
                lamp = .green
            } else if states.contains(.waiting) || states.contains(.done) {
                lamp = .yellow
            } else {
                lamp = Self.idleLamp
            }
            if !isStandby, states.contains(.waiting), tool.busyEMA > 0,
               tool.busyEMA > (bottleneck?.busy ?? 0) {
                bottleneck = (tool.id, tool.busyEMA)
            }
            tools.append(ToolItem(tool: tool, process: model?.process, isStandby: isStandby, lamp: lamp,
                                  portLots: tool.ports.filter { $0.lotId != nil }.count,
                                  stepRank: model.flatMap { stepRanks[$0.process] },
                                  isUnconnected: unconnected.contains(tool.id),
                                  busyPercent: Int(tool.busyEMA * 100),
                                  waitingLots: waitingByTool[tool.id] ?? 0))
        }
        self.tools = tools
        bottleneckToolId = bottleneck?.id

        var railLots: [Lot] = []
        var entryLots = 0
        for lot in sim?.lots ?? [] {
            switch lot.location {
            case .rail:
                railLots.append(lot)
            case .entry:
                entryLots += 1
            case .stocker, .inTransit, .port:
                break
            }
        }
        self.railLots = railLots
        self.entryLots = entryLots
        stockerLots = sim?.stocker.lotIds.count ?? 0
        gameMin = sim?.currentGameMin ?? 0

        congestion = Engine.railCongestion(state: state)
        queueSlots = Engine.railQueueSlots(state: state)
        var lotBands: [UUID: LotQualityBand] = [:]
        for lot in railLots {
            lotBands[lot.id] = Engine.lotQualityBand(state: state, lot: lot)
        }
        self.lotBands = lotBands
        stockerCapacity = sim?.stocker.capacity ?? 40
        wipCount = sim?.lots.count ?? 0
        wipCap = sim?.wipCap ?? 0
        if let pendingNodeId = state.fab.nodeSwitch.pendingNodeId {
            nodeSwitchTargetName = Catalog.node(id: pendingNodeId)?.displayName
            nodeSwitchRemainingWIP = (sim?.lots ?? []).filter { $0.nodeId != pendingNodeId }.count
        } else {
            nodeSwitchTargetName = nil
            nodeSwitchRemainingWIP = 0
        }
        excursionActive = state.activeExcursion != nil
        lineBreaks = problems.compactMap { problem in
            guard case .lineBreak = problem else { return nil }
            return Engine.lineBreakAnchors(state: state, problem: problem)
        }
        isDeadlocked = Engine.isSimDeadlocked(state: state)
        self.trackedLotId = trackedLotId
        mainLine = MapScene.mainLineCells(layout: layout).map { Set($0) }
        let spine = LinePlanner.spineSides(in: layout)
        spineMain = spine.main
        spineReturn = spine.returns
    }

    /// 本線として描くセルか（本線が求まらない時は全セル）。
    /// 背骨の分類を最短経路の判定より優先する（第2段c）：戻り側は本線にせず、本線側は最短経路に無くても本線にする
    func isMainLine(_ point: GridPoint) -> Bool {
        if spineReturn.contains(point) { return false }
        if spineMain.contains(point) { return true }
        return mainLine?.contains(point) ?? true
    }
}

/// 編集中のプレビュー（ゴースト・なぞったレール・売地看板・ポート候補・持ち上げ元）
struct FloorEditOverlay {
    var ghostOrigin: GridPoint?
    var ghostSize: (width: Int, depth: Int) = (0, 0)
    var ghostValid = false
    var strokeCells: [GridPoint] = []
    /// 自動レールの計画のうち、背骨の戻り側のセル（第2段c）。strokeCells には入れず、弱く描く。
    /// 手動レールのなぞりでは常に空
    var plannedReturnCells: [GridPoint] = []
    /// 未開区画で、ゴーストを置くと計画が立つセル（第2段c「どこなら付くか」）。床の高さに薄く塗る
    var attachableCells: [GridPoint] = []
    var blockedCells: [GridPoint] = []
    var eraseCells: [GridPoint] = []
    /// 売地看板を出す区画（購入済み区画に辺で接する未購入区画。常時表示）
    var addableParcels: [ParcelCoord] = []
    /// レールモード中だけ：装置外周のポート候補セル
    var portCells: [GridPoint] = []
    /// 持ち上げ中の装置（元位置を点線で残す）
    var liftedToolId: UUID?
    /// 配置直後フラッシュの対象（配置から 1 秒以内だけ。§3.2）
    var placementFlashToolId: UUID?
    /// 配置からの経過秒（描画時に毎フレーム補正する）
    var placementFlashPhase: Double = 0
    /// ゴーストの工程と工程順の番号（line-build U4：配置中はゴーストにも番号を出す）
    var ghostProcess: ProcessType?
    var ghostStepRank: Int?
    /// ゴーストが計画レール込みでもつながらない（プラグを出す。line-build U4・§4.5）
    var ghostUnconnected = false
    // つなぐドラッグ（trackDRAG S1、design/connect-drag-plan-2026-12-07.md §2.1・§2.3）
    /// 計画レール（判定の色で描く。確定できない計画も最初の候補があれば赤で描く）
    var connectCells: [GridPoint] = []
    var connectTone: ConnectTone = .ok
    /// 間引き中で、指の下の終点とは別の（直前の）計画を薄く描いている
    var connectStale = false
    /// 終点の強調（装置ならフットプリント、レールならそのセル）と、その色（nil は判定前の強調色）
    var connectEndRect: (origin: GridPoint, width: Int, depth: Int)?
    var connectEndTone: ConnectTone?
    /// 終点の脇の札（判定のアイコンと総額）
    var connectTag: ConnectTag?
    /// つまみ（セル単位の座標。セルの左上が整数）
    var connectKnob: CGPoint?
    /// 未接続の装置のつまみ（シボ条件(2)。選択なしで常時出す。選択中の装置は connectKnob 側で出すので含めない）
    var unconnectedKnobs: [CGPoint] = []
    /// ゴム紐：つまみから指まで（セル単位）。終点が決まっている間は nil
    var connectRubberFrom: CGPoint?
    var connectRubberTo: CGPoint?
}

/// つなぐ計画の判定の色（trackDRAG S1 §2.3）：ok は今の計画レールの青、note は黄、blocked は赤
enum ConnectTone {
    case ok, note, blocked
}

/// つなぐドラッグの終点の脇に出す札（アイコン・短い文字のどちらか、または両方）
struct ConnectTag {
    var tone: ConnectTone
    var systemImage: String?
    var text: String?
}

/// フロア外の飾りに使う値（施設帯のライブ表示・売地看板の値段・出荷口と投入口の表示）。state の更新ごとに作る
struct MapDecor {
    var subsidyAvailable = false
    var researchActive = false
    var researchUnseen = false
    var unreadGlossary = 0
    var parcelCostYen: Double = 0
    var cashYen: Double = 0
    /// 出荷口の在庫比（0〜1）。在庫バーの色は HUD と同じ（90% 以上は橙、100% は赤。ui-redesign §3.11）
    var inventoryRatio: Double = 0
    /// 出荷口の吹き出し（クイックチップ 4「売却」の条件）
    var sellAvailable = false
    /// 研究棟の吹き出し（クイックチップ 6「研究」の条件）
    var researchAvailable = false
    /// 事務所屋上の旗の進捗（GameStore.goal。目標ストリップと同じ値）
    var goalProgress: Double = 0
    var goalAllDone = false
    /// 投入口のプレートに出すノード名（「28nm」）
    var nodeName = ""
}

/// 描画の文脈（map-declutter §3.1・U2）。ズーム帯・選択の状態・ミッション中か・建設中かを 1 つにまとめて drawFloor へ渡す。
/// 表示を常時・選択時・問題時の 3 層に分ける条件は、すべてこの値と FloorDrawData／MapDecor から書く
struct MapDrawContext {
    /// ズーム帯（§3.1）。全景 zoom < 0.8／標準 0.8〜1.5／拡大 1.5 以上（ダブルタップの段 0.97・1.5・2.0 と揃える）
    enum ZoomBand { case overview, standard, closeup }

    var zoomBand: ZoomBand = .standard
    /// 選択中の装置（ToolCard と同じ真実）
    var selectedToolId: UUID?
    /// 追跡中の FOUP（LotCard）
    var trackedLotId: UUID?
    /// 表示中の下部カード
    var activeCard: MapCard?
    /// ミッション中（store.goal が .mission）。初めての人の手がかり（工程順・施設名・IN/OUT と律速の脈動）を出す
    var isMission = false
    /// レールモード中
    var isRailMode = false
    /// 建設中（レールモード、またはゴースト表示中）
    var isBuilding = false
    /// 123 オーバーレイ ON
    var showNumbers = false
    /// 律速の装置が最後に替わった時刻（timeIntervalSinceReferenceDate）
    var bottleneckChangedAt: Double = -1000

    static let overviewBelow: CGFloat = 0.8
    static let closeupFrom: CGFloat = 1.5
    /// 律速が替わってから脈動させる秒数（§3.2）
    static let bottleneckPulseSeconds: Double = 3

    static func zoomBand(zoom: CGFloat) -> ZoomBand {
        if zoom < overviewBelow { return .overview }
        return zoom < closeupFrom ? .standard : .closeup
    }

    var isCloseup: Bool { zoomBand == .closeup }
    var isOverview: Bool { zoomBand == .overview }

    /// 律速を脈動させるか：ミッション中、または律速が替わってから 3 秒（§3.2・E11）
    func bottleneckPulses(now: Double) -> Bool {
        isMission || now - bottleneckChangedAt < Self.bottleneckPulseSeconds
    }

    /// 投入口のカード（面 1・面 2）を表示中
    var showsEntryCard: Bool {
        switch activeCard {
        case .entry?, .nodeSwitch?: return true
        default: return false
        }
    }

    var showsStockerCard: Bool { activeCard == .stocker }
    var showsShippingCard: Bool { activeCard == .shipping }

    /// RailCard の対象セル
    var railCardCell: GridPoint? {
        if case .rail(let cell)? = activeCard { return cell }
        return nil
    }
}

struct MapScene: View {
    @EnvironmentObject private var store: GameStore
    /// 選択中の装置（ToolCard・問題リストと共通の真実）
    @Binding var selectedToolId: UUID?
    /// 建設ドロワーからのゴースト配置依頼（確定・キャンセルで nil に戻す）
    @Binding var placement: PlacementRequest?
    /// カメラ移動の依頼（処理したら nil に戻す）
    @Binding var focusRequest: MapFocusRequest?
    /// 装置の持ち上げ依頼（ToolCard の「移動」から。処理したら nil に戻す）
    @Binding var moveRequest: UUID?
    /// 123 オーバーレイ（数値ラベル）の表示（§3.5）
    let showNumbers: Bool
    var onOpenFacility: (FacilityKind) -> Void
    var onOpenEntry: () -> Void
    var onOpenShipping: () -> Void
    /// レール上の FOUP をタップ → 追跡開始（LotCard、§4.5）
    var onTrackLot: (UUID) -> Void
    /// 混雑したレールセルをタップ → RailCard
    var onOpenRailCard: (GridPoint) -> Void
    /// ストッカーをタップ → StockerCard
    var onOpenStockerCard: () -> Void
    /// 追跡中の FOUP が画面外にある間はその方向の矢印（↑↗→↘↓↙←↖）、画面内・追跡なしは nil（§4.5）。値が変わったときだけ呼ぶ
    var onTrackedLotDirection: (String?) -> Void
    /// ドックの枠（グローバル座標。ContentView が測る）。配置バー・レールバーはここに出す（ui-redesign §3.10）。
    /// .zero なら画面下端から dockHeight の位置に出す
    var bottomBarFrame: CGRect
    /// 目標ストリップの枠（グローバル座標。ContentView が測る）。初期画角と装置フォーカスの「見える範囲」の上端に使う
    /// （map-declutter §3.5・U1）。.zero なら topChromeHeight＋margin で代える
    var topChromeFrame: CGRect

    /// レールモードの初回案内（「なぞって敷く・2本指で移動」）を出したか（UserDefaults。セーブには入れない）
    @AppStorage("railCoachShown") private var railCoachShown = false
    @State private var railCoachVisible = false
    /// 配置バーの自動レールの入切（line-build U4。UserDefaults に保存、セーブには入れない。既定は入、§8-1）
    @AppStorage("autoRailEnabled") private var autoRailEnabled = true

    @State private var zoom: CGFloat = 1
    @State private var zoomAtGestureStart: CGFloat?
    @State private var panOffset: CGSize = .zero
    @State private var panAtDragStart: CGSize?
    @State private var panAtTwoFingerStart: CGSize?
    @State private var canvasSize: CGSize = .zero
    /// キャンバスの左上（グローバル座標）。ContentView が測った枠をキャンバス座標へ直すのに使う
    @State private var canvasOrigin: CGPoint = .zero
    @State private var didFit = false
    /// 初期画角を、上下の UI の枠が測れる前の代替値で決めたときのカメラ。
    /// 枠が測れた時点でカメラがこのままなら（まだ触られていなければ）1 回だけ測った値で決め直す（map-declutter U1）
    @State private var provisionalFit: (zoom: CGFloat, pan: CGSize)?
    /// 律速の装置が最後に替わった時刻（脈動は替わってから 3 秒だけ。map-declutter §3.2）
    @State private var bottleneckChangedAt: Double = -1000
    @State private var simClock = FloorSimClock()
    /// 初回の fitIfNeeded による zoom 変更はミッション段1（眺める）に数えない
    @State private var ignoreNextZoomChange = false

    @State private var message: String?
    // 1本指のタッチ（パン／持ち上げ／ゴースト移動／なぞりのどれになるかを最初に決める）
    @State private var touch: TouchTrack?
    @State private var touchSeq = 0
    /// 長押しで持ち上げた指を離したときのタップを無視する
    @State private var suppressNextTap = false
    // 装置ゴースト（購入・倉庫は placement、持ち上げ移動は movingToolId）
    @State private var movingToolId: UUID?
    @State private var ghostOrigin: GridPoint?
    @State private var ghostRotation = 0
    // レール
    @State private var railTool: RailTool = .draw
    @State private var railStroke: [GridPoint] = []
    /// 2本指操作が入ったら、そのタッチのなぞりは捨てる
    @State private var strokeCancelled = false
    /// 手動レールの下書き（trackDRAG S2 §3.1）：なぞったストロークの列。課金は確定ボタンの時だけ。
    /// セル単位では持たず、毎回 LinePlanner.draftRailCells で今のレイアウトから作り直す
    @State private var railDraft: [RailDraftStroke] = []
    /// draftRailCells の結果を 1 件だけ持つ（キーは下書き・なぞり中のストローク・layoutRevision）
    @State private var railDraftCache = RailDraftCache()
    // 区画
    @State private var pendingParcel: ParcelCoord?
    // つなぐドラッグ（trackDRAG S1 §2.1）。ドラッグ中は connectHover、離した後の下書きは connectDraft
    @State private var connectHover: ConnectHover?
    @State private var connectDraft: ConnectDraft?

    /// つなぐドラッグ中の状態：指の下で決まった終点と、その計画（間引き中は直前の計画を薄く）
    private struct ConnectHover {
        var to: LinePlanner.ConnectEnd?
        var plan: LinePlanner.ConnectPlan?
        var stale = false
        /// 指の位置（画面座標。ゴム紐に使う）
        var finger: CGPoint
    }

    /// 離した後の下書き（課金はまだ。確定ボタンで初めて課金する）
    private struct ConnectDraft {
        var plan: LinePlanner.ConnectPlan
        /// 仮 state のライン WPH の From→To（離した時に 1 回だけ計算。確定できる判定の時だけ）
        var preview: RailPlanPreview?
        /// 下書きを作った時のレイアウトの版（確定の直前に変わっていたら計画を作り直す）
        var layoutRevision: Int
    }

    /// 手動レールの下書きの 1 ストローク（trackDRAG S2）。erased は消しゴムが上を通って下書きから外したセル
    private struct RailDraftStroke: Equatable {
        var points: [GridPoint]
        var erased: Set<GridPoint> = []
    }

    /// 下書きの敷くセル（LinePlanner.draftRailCells の結果）
    private typealias RailDraftResult = (cells: [RailCell], blocked: [GridPoint], newCount: Int)

    /// draftRailCells の結果のキャッシュ（参照型にして、body の評価中に書いても再描画を起こさない）
    private final class RailDraftCache {
        struct Key: Equatable {
            var strokes: [RailDraftStroke]
            var pending: [GridPoint]
            var layoutRevision: Int
        }
        var key: Key?
        var value: RailDraftResult = ([], [], 0)
    }

    /// つまみの直径と当たり判定の半径（pt、§2.1）
    static let connectKnobDiameter: CGFloat = 24
    static let connectKnobHitRadius: CGFloat = 22
    /// 間引き（§2.4）：直前の計算がこれを超えていたら、同じ終点に connectSettleSeconds 留まってから計算する
    static let connectThrottleSeconds: Double = 0.05
    static let connectSettleSeconds: Double = 0.1

    static let zoomRange: ClosedRange<CGFloat> = 0.3...2.0
    /// ダブルタップで循環するズーム段階（§2.1）
    static let doubleTapZoomSteps: [CGFloat] = [0.97, 1.5, 2.0]
    /// 同時に描く FOUP の上限
    static let maxDrawnLots = 80
    /// 長押しで持ち上げるまでの秒数（§2.1）
    static let liftDuration: Double = 0.35
    /// この距離（pt）を超えて動いたらパン／なぞりとみなす（長押しは不成立）
    static let touchSlop: CGFloat = 6
    /// 施設帯の行数（区画の北端から y = −3〜−1）
    static let facilityBandRows = 3
    static let facilityOrder: [FacilityKind] = [.office, .research, .library]
    /// 上端 HUD と下端ドックの高さ（ui-redesign §1.2・§3.1）。初期表示の収め方とモードバー・ツールバーの位置に使う
    static let hudHeight: CGFloat = 64
    static let dockHeight: CGFloat = 64
    /// HUD 直下の目標ストリップの高さ（ui-redesign §3.2。GoalStrip.height と揃える）
    static let goalStripHeight: CGFloat = 40
    /// 上端の常時表示（HUD＋目標ストリップ）の高さ
    static var topChromeHeight: CGFloat { hudHeight + goalStripHeight }

    /// いまの操作状態（GameStore.mapMode へ書き出す。ContentView がクイックチップを隠す判定に使う）
    private var currentMapMode: MapMode {
        if store.railMode { return .rail }
        if ghostActive { return .placing }
        return connectDraft != nil ? .connecting : .normal
    }

    /// レールモードの道具（パンは2本指に寄せたので「移動」は無い）
    enum RailTool: Hashable {
        case draw
        case erase
    }

    private enum TouchMode: Equatable {
        case undecided
        case pan
        case pinch
        case stroke
        /// 表示中のゴーストを掴んで動かす（grab = 掴んだセルのゴースト原点からのずれ）
        case ghost(grab: GridPoint)
        /// 長押しで持ち上げた装置を動かす
        case lift(grab: GridPoint)
        /// つまみ（または下書きの終点の印）から始めた、つなぐドラッグ（trackDRAG S1 §2.1）
        case connect(from: LinePlanner.ConnectEnd)
    }

    private struct TouchTrack: Equatable {
        let id: Int
        /// 始点。onEnded が来ないまま（取り消し）次のタッチが来ても、始点が変わるので作り直せる
        let start: CGPoint
        var mode: TouchMode
    }

    private typealias GhostStatus = (tool: ToolInstance, origin: GridPoint, error: String?)

    /// 購入ゴーストの仮 id（未購入の ToolInstance をゴースト中ずっと同じ id で扱う）
    private static let purchaseProbeId = UUID()

    /// 選択枠の対象。selectedToolId と常に同じ（旧 FloorGridView の選択枠描画をそのまま使う）
    private var highlightedToolId: UUID? { selectedToolId }

    private var ghostActive: Bool { placement != nil || movingToolId != nil }

    init(selectedToolId: Binding<UUID?>,
         placement: Binding<PlacementRequest?>,
         focusRequest: Binding<MapFocusRequest?>,
         moveRequest: Binding<UUID?>,
         showNumbers: Bool = false,
         onOpenFacility: @escaping (FacilityKind) -> Void,
         onOpenEntry: @escaping () -> Void,
         onOpenShipping: @escaping () -> Void,
         onTrackLot: @escaping (UUID) -> Void = { _ in },
         onOpenRailCard: @escaping (GridPoint) -> Void = { _ in },
         onOpenStockerCard: @escaping () -> Void = {},
         onTrackedLotDirection: @escaping (String?) -> Void = { _ in },
         bottomBarFrame: CGRect = .zero,
         topChromeFrame: CGRect = .zero) {
        _selectedToolId = selectedToolId
        _placement = placement
        _focusRequest = focusRequest
        _moveRequest = moveRequest
        self.showNumbers = showNumbers
        self.onOpenFacility = onOpenFacility
        self.onOpenEntry = onOpenEntry
        self.onOpenShipping = onOpenShipping
        self.onTrackLot = onTrackLot
        self.onOpenRailCard = onOpenRailCard
        self.onOpenStockerCard = onOpenStockerCard
        self.onTrackedLotDirection = onTrackedLotDirection
        self.bottomBarFrame = bottomBarFrame
        self.topChromeFrame = topChromeFrame
    }

    var body: some View {
        let state = store.state
        let trackedDirection = trackedLotDirection(state: state)
        Group {
            if let layout = state.fab.layout {
                let data = FloorDrawData(state: state, layout: layout, problems: store.layoutProblems,
                                         trackedLotId: store.trackedLotId)
                floorCanvas(layout: layout, data: data, decor: decor(state: state))
            } else {
                Text("フロアのデータがありません")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: selectedToolId) { _, newId in
            // 持ち上げた装置ではカメラを動かさない（指の下からずれるため）
            if let newId, newId != movingToolId {
                focus(on: newId)
            }
        }
        .onChange(of: placement) { _, request in
            beginPlacement(request)
        }
        .onChange(of: focusRequest) { _, request in
            handleFocusRequest(request)
        }
        .onChange(of: moveRequest) { _, toolId in
            handleMoveRequest(toolId)
        }
        .onChange(of: store.railMode) { _, isOn in
            railModeChanged(isOn)
        }
        .onChange(of: currentMapMode, initial: true) { _, mode in
            if store.mapMode != mode { store.mapMode = mode }
        }
        .onChange(of: trackedDirection, initial: true) { _, direction in
            // body は tick・パン・ズームごとに再評価されるが、通知は矢印が変わったときだけ
            onTrackedLotDirection(direction)
        }
        .onChange(of: zoom) { _, _ in
            // ミッション段1「フロアを眺めよう」はズーム変更で達成（§4.6）
            if ignoreNextZoomChange {
                ignoreNextZoomChange = false
                return
            }
            if store.state.stats.tutorialStep == 0 {
                store.advanceTutorial()
            }
        }
        .onChange(of: topChromeFrame) { _, _ in
            refitIfProvisional()
        }
        .onChange(of: bottomBarFrame) { _, _ in
            refitIfProvisional()
        }
        .alert(
            "区画を購入",
            isPresented: Binding(
                get: { pendingParcel != nil },
                set: { if !$0 { pendingParcel = nil } }
            ),
            presenting: pendingParcel
        ) { coord in
            Button("購入 \(MoneyFormat.yen(Engine.expansionCostYen(state: store.state)))") {
                // 配置中・レールモード以外の失敗はバナーへ（ui-redesign §3.12）
                if !store.buyParcel(coord: coord) {
                    store.enqueue(.info(Copy.noCash, isError: true))
                }
                pendingParcel = nil
            }
            Button(Copy.cancel, role: .cancel) {
                pendingParcel = nil
            }
        }
    }

    /// 画面に出す短い文言（ui-redesign §3.12）。同じ語を複数の場所で使い回す
    private enum Copy {
        static let noCash = "資金不足"
        static let stockerFull = "ストッカー満杯"
        static let cannotPlace = "置けない"
        static let cannotBuy = "購入できない"
        static let cancel = "キャンセル"
        static let forSale = "売地"
        // つなぐドラッグ（trackDRAG S1 §2.3）。新しい語は「経路なし」だけ。ほかは既存の語
        static let noRoute = "経路なし"
        static let unconnected = "未接続"
        static let noDestination = "行き先なし"
        static let cannotLay = "敷けない"
        static let done = "完了"
    }

    /// レールモードの初回案内を出す秒数
    static let railCoachSeconds: Double = 4

    // MARK: キャンバス

    private func floorCanvas(layout: FloorLayout, data: FloorDrawData, decor: MapDecor) -> some View {
        let geometry = FloorGridGeometry(zoom: zoom, pan: panOffset)
        let overlay = editOverlay(layout: layout, data: data)
        let clock = simClock
        let inventoryChips = store.state.fab.inventoryChips
        let showNumbers = self.showNumbers
        let flashAt = store.placementFeedback?.at.timeIntervalSinceReferenceDate
        let isMission: Bool = {
            if case .mission = store.goal { return true }
            return false
        }()
        let drawContext = MapDrawContext(zoomBand: MapDrawContext.zoomBand(zoom: zoom),
                                         selectedToolId: selectedToolId,
                                         trackedLotId: store.trackedLotId,
                                         activeCard: store.activeCard,
                                         isMission: isMission,
                                         isRailMode: store.railMode,
                                         isBuilding: store.railMode || ghostActive || connectDraft != nil
                                            || connectHover != nil,
                                         showNumbers: showNumbers,
                                         bottleneckChangedAt: bottleneckChangedAt)
        // R2 の点滅・脈動（未接続プラグ・ストッカー満杯・ビネット・配置フラッシュ）も止めない
        let animatingR2 = data.isDeadlocked || data.stockerLots >= data.stockerCapacity
            || data.tools.contains { $0.isUnconnected } || overlay.placementFlashToolId != nil
            || overlay.ghostUnconnected
        // map-declutter U6：止めた動き（平常時の IN/OUT の脈動・律速の脈動・出荷口の吹き出しの上下）は条件から外し、
        // 残る動き（FOUP と本線の流れドット、研究棟の煙、ミッション中の脈動、律速が替わった直後の脈動、問題時の点滅）だけで判定する
        let bottleneckPulsing = data.bottleneckToolId != nil
            && drawContext.bottleneckPulses(now: Date().timeIntervalSinceReferenceDate)
        let paused = data.railLots.isEmpty && !decor.researchActive && !animatingR2
            && !isMission && !bottleneckPulsing
        return GeometryReader { geo in
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: paused)) { timeline in
                Canvas { context, size in
                    let now = timeline.date.timeIntervalSinceReferenceDate
                    let elapsed = clock.elapsed(gameMin: data.gameMin, now: now)
                    // 配置フラッシュの経過秒は state 更新間隔（0.25 秒）より細かく要るのでフレームごとに補正する
                    var frameOverlay = overlay
                    if frameOverlay.placementFlashToolId != nil, let flashAt {
                        frameOverlay.placementFlashPhase = now - flashAt
                        if frameOverlay.placementFlashPhase > 1 { frameOverlay.placementFlashToolId = nil }
                    }
                    drawFloor(context, size: size, data: data, overlay: frameOverlay, decor: decor, geometry: geometry,
                              now: now, simElapsed: elapsed, showNumbers: showNumbers, inventoryChips: inventoryChips,
                              ctx: drawContext)
                }
            }
            .contentShape(Rectangle())
            // ダブルタップを先に付ける（単発タップはダブルタップ不成立を待ってから届く）
            .onTapGesture(count: 2) { location in
                handleDoubleTap(at: location)
            }
            .onTapGesture { location in
                handleTap(at: location, geometry: geometry, layout: layout)
            }
            .simultaneousGesture(touchGesture(geometry: geometry, layout: layout))
            .simultaneousGesture(magnifyGesture)
            .background(
                TwoFingerPanCatcher(isEnabled: store.railMode,
                                    onChanged: { twoFingerPanChanged($0) },
                                    onEnded: { twoFingerPanEnded() })
            )
            .overlay(alignment: .top) {
                // 配置バー・レールバー・つなぐの下書きのバーはドックの位置（画面下端、高さ 64pt）に出す（ui-redesign §3.10）
                if store.railMode || ghostActive || connectDraft != nil {
                    bottomBarLayer(layout: layout, canvasFrame: geo.frame(in: .global), size: geo.size)
                }
            }
            .onAppear {
                canvasSize = geo.size
                canvasOrigin = geo.frame(in: .global).origin
                fitIfNeeded(layout: layout)
                if placement != nil && ghostOrigin == nil {
                    beginPlacement(placement)
                }
            }
            .onChange(of: geo.size) { _, newSize in
                canvasSize = newSize
                canvasOrigin = geo.frame(in: .global).origin
                fitIfNeeded(layout: layout)
            }
            .onChange(of: data.bottleneckToolId) { _, _ in
                // 律速の装置が替わったら 3 秒だけ脈動させる（map-declutter §3.2・E11）
                bottleneckChangedAt = Date().timeIntervalSinceReferenceDate
            }
        }
    }

    private func decor(state: GameState) -> MapDecor {
        var decor = MapDecor()
        decor.subsidyAvailable = Engine.canApplySubsidy(state: state)
        decor.researchActive = state.research.inProgressId != nil
        decor.researchUnseen = state.research.hasUnseenCompletion
        // 図鑑の NEW（GlossaryView と同じ：解放済みかつ未読）
        decor.unreadGlossary = Engine.glossaryEntries(state: state).filter { $0.unlocked && !$0.isRead }.count
        decor.parcelCostYen = Engine.expansionCostYen(state: state)
        decor.cashYen = state.cashYen
        // ui-redesign §3.11：出荷口の在庫バーと吹き出し、研究棟の吹き出し、事務所の旗、投入口のノード名。
        // 吹き出しの条件はクイックチップ 4・6 と同じ（GameStore.quickActions と揃えること）
        let fab = state.fab
        decor.inventoryRatio = Engine.inventoryCap > 0 ? min(max(fab.inventoryChips / Engine.inventoryCap, 0), 1) : 0
        decor.sellAvailable = !fab.autoSellEnabled && fab.inventoryChips >= 1
        decor.researchAvailable = state.research.hasUnseenCompletion
            || (state.research.inProgressId == nil
                && Catalog.research.contains { Engine.canStartResearch(state: state, researchId: $0.id) })
        switch store.goal {
        case .mission(let step):
            decor.goalProgress = Double(step) / Double(MissionText.steps.count)
        case .milestone(_, _, let progress):
            decor.goalProgress = progress
        case .allDone:
            decor.goalProgress = 1
            decor.goalAllDone = true
        }
        decor.nodeName = Engine.currentNode(state: state).displayName
        return decor
    }

    // MARK: ジェスチャ

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                // 2本指が入ったら：なぞりは捨て、長押しの持ち上げも成立させない
                if store.railMode && !strokeCancelled {
                    strokeCancelled = true
                    railStroke = []
                }
                if touch?.mode == .undecided {
                    touch?.mode = .pinch
                }
                let base = zoomAtGestureStart ?? zoom
                if zoomAtGestureStart == nil {
                    zoomAtGestureStart = zoom
                }
                zoom = min(max(base * value.magnification, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
            }
            .onEnded { _ in
                zoomAtGestureStart = nil
            }
    }

    /// 1本指のタッチ。始点で役割を決める：レールモードならなぞり、ゴーストの上ならゴースト移動、
    /// それ以外は「未定」→ 動けばパン／0.35 秒動かず装置の上なら持ち上げ（§2.1）。
    /// ゴーストの確定はしない（確定は浮動ツールバーのボタンだけ。β1 実機FB対応）
    private func touchGesture(geometry: FloorGridGeometry, layout: FloorLayout) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if touch?.start != value.startLocation {
                    beginTouch(at: value.startLocation, geometry: geometry, layout: layout)
                }
                guard let current = touch else { return }
                let moved = hypot(value.translation.width, value.translation.height)
                switch current.mode {
                case .undecided, .pan:
                    guard current.mode == .pan || moved > Self.touchSlop else { return }
                    if current.mode == .undecided {
                        touch?.mode = .pan
                    }
                    let start = panAtDragStart ?? panOffset
                    if panAtDragStart == nil {
                        panAtDragStart = panOffset
                    }
                    panOffset = CGSize(width: start.width + value.translation.width,
                                       height: start.height + value.translation.height)
                case .pinch:
                    break
                case .stroke:
                    guard !strokeCancelled, !railStroke.isEmpty || moved > Self.touchSlop else { return }
                    if railStroke.isEmpty {
                        extendStroke(to: geometry.cell(at: value.startLocation))
                    }
                    extendStroke(to: geometry.cell(at: value.location))
                case .ghost(let grab):
                    guard moved > Self.touchSlop else { return }
                    let cell = geometry.cell(at: value.location)
                    updateGhost(to: GridPoint(x: cell.x - grab.x, y: cell.y - grab.y), layout: layout)
                case .lift(let grab):
                    let cell = geometry.cell(at: value.location)
                    updateGhost(to: GridPoint(x: cell.x - grab.x, y: cell.y - grab.y), layout: layout)
                case .connect(let from):
                    connectHover?.finger = value.location
                    updateConnectTarget(from: from, cell: geometry.cell(at: value.location), layout: layout)
                }
            }
            .onEnded { _ in
                if touch?.mode == .stroke, !strokeCancelled, !railStroke.isEmpty {
                    commitStroke(layout: layout)
                }
                if case .connect(let from)? = touch?.mode {
                    finishConnectDrag(from: from)
                }
                railStroke = []
                strokeCancelled = false
                touch = nil
                panAtDragStart = nil
            }
    }

    private func beginTouch(at location: CGPoint, geometry: FloorGridGeometry, layout: FloorLayout) {
        touchSeq += 1
        suppressNextTap = false
        // 前のタッチが取り消しで終わっていた場合の後始末
        panAtDragStart = nil
        railStroke = []
        connectHover = nil
        let cell = geometry.cell(at: location)
        var mode = TouchMode.undecided
        if store.railMode {
            mode = .stroke
            strokeCancelled = false
        } else if let ghost = ghostStatus(layout: layout) {
            // ゴーストとその周囲 1 セルを掴めば動かせる（指のブレ吸収）。それ以外はパン
            let size = FloorLayout.footprintSize(modelId: ghost.tool.modelId, rotation: ghostRotation)
            let dx = cell.x - ghost.origin.x
            let dy = cell.y - ghost.origin.y
            if (-1...size.width).contains(dx) && (-1...size.depth).contains(dy) {
                mode = .ghost(grab: GridPoint(x: min(max(dx, 0), size.width - 1), y: min(max(dy, 0), size.depth - 1)))
            }
        } else if let from = connectGrab(at: location, geometry: geometry, layout: layout) {
            // つまみ（下書き中は終点の印）から始めたタッチだけを、つなぐドラッグにする（§2.1。長押しの持ち上げは予約しない）。
            // 下書きの終点を引き直す時は、離すまで今の下書きを残して見せる
            mode = .connect(from: from)
            suppressNextTap = true
            connectHover = ConnectHover(to: connectDraft?.plan.to, plan: connectDraft?.plan, stale: false,
                                        finger: location)
        }
        touch = TouchTrack(id: touchSeq, start: location, mode: mode)
        if mode == .undecided && !ghostActive && connectDraft == nil {
            let id = touchSeq
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.liftDuration) {
                liftIfStill(touchId: id, at: location)
            }
        }
    }

    /// 長押し成立：同じタッチがまだ動いていなければ、指の下の装置を持ち上げてゴーストにする（§2.4）
    private func liftIfStill(touchId: Int, at location: CGPoint) {
        guard let current = touch, current.id == touchId, current.mode == .undecided,
              !store.railMode, !ghostActive, connectDraft == nil, let layout = store.state.fab.layout else { return }
        let cell = FloorGridGeometry(zoom: zoom, pan: panOffset).cell(at: location)
        // 長押しは装置の上でだけ。空き床は何もしない（誤爆防止）
        guard let tool = store.state.fab.placed.first(where: { layout.cells(of: $0).contains(cell) }) else { return }
        touch?.mode = .lift(grab: GridPoint(x: cell.x - tool.origin.x, y: cell.y - tool.origin.y))
        beginLift(toolId: tool.id)
        suppressNextTap = true
    }

    /// 装置を持ち上げてゴーストにする（長押しと「移動」依頼で共通）。持ち上げられなければ false
    @discardableResult
    private func beginLift(toolId: UUID) -> Bool {
        guard !store.railMode, !ghostActive,
              let tool = store.state.fab.placed.first(where: { $0.id == toolId }) else { return false }
        cancelConnect()
        movingToolId = tool.id
        // 現在位置・回転からゴーストを出す（指を離さずドラッグでそのまま動かせる）
        ghostRotation = tool.rotation
        ghostOrigin = tool.origin
        message = nil
        selectedToolId = tool.id
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        return true
    }

    /// レールモードの2本指パン（UIKit の認識器から）
    private func twoFingerPanChanged(_ translation: CGSize) {
        if !strokeCancelled {
            strokeCancelled = true
            railStroke = []
        }
        let start = panAtTwoFingerStart ?? panOffset
        if panAtTwoFingerStart == nil {
            panAtTwoFingerStart = panOffset
        }
        panOffset = CGSize(width: start.width + translation.width, height: start.height + translation.height)
    }

    private func twoFingerPanEnded() {
        panAtTwoFingerStart = nil
    }

    /// なぞったセル列を伸ばす（離れたセルへは Manhattan で補完）
    private func extendStroke(to cell: GridPoint) {
        guard let last = railStroke.last else {
            railStroke = [cell]
            return
        }
        var cursor = last
        var added = 0
        while cursor != cell && added < 200 {
            if cursor.x != cell.x {
                cursor = GridPoint(x: cursor.x + (cell.x > cursor.x ? 1 : -1), y: cursor.y)
            } else {
                cursor = GridPoint(x: cursor.x, y: cursor.y + (cell.y > cursor.y ? 1 : -1))
            }
            railStroke.append(cursor)
            added += 1
        }
    }

    // MARK: タップ

    /// 投入口・出荷口・ストッカーのタップ判定の最小の一辺（画面座標、ui-redesign §3.11）
    static let minHitSide: CGFloat = 44

    /// 矩形を中心から最低 minHitSide 四方に広げる
    static func expandedHitRect(_ rect: CGRect) -> CGRect {
        let width = max(rect.width, minHitSide)
        let height = max(rect.height, minHitSide)
        return CGRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height)
    }

    /// タップのヒットテスト（§2.1）：施設帯 → 投入口／出荷口 → 売地 → 装置 → FOUP →
    /// 投入口・出荷口・ストッカー（44pt に広げた判定、ui-redesign §3.11）→ 混雑レール → それ以外は選択解除
    private func handleTap(at location: CGPoint, geometry: FloorGridGeometry, layout: FloorLayout) {
        let cell = geometry.cell(at: location)
        if suppressNextTap {
            suppressNextTap = false
            return
        }
        message = nil
        // つなぐの下書き中：マップのタップでは何もしない（キャンセル・確定はバー、終点の引き直しは印のドラッグ）
        if connectDraft != nil { return }
        if store.railMode {
            railTap(cell, layout: layout)
            return
        }
        if ghostActive {
            // ゴースト表示中：タップはゴーストの移動だけ（ゴースト自身のタップは無視）
            if let ghost = ghostStatus(layout: layout) {
                let size = FloorLayout.footprintSize(modelId: ghost.tool.modelId, rotation: ghostRotation)
                if FloorLayout.cells(origin: ghost.origin, size: size).contains(cell) { return }
            }
            updateGhost(to: cell, layout: layout)
            return
        }
        if let kind = Self.facility(at: cell, layout: layout) {
            onOpenFacility(kind)
            return
        }
        if layout.entryCells().contains(cell) {
            onOpenEntry()
            return
        }
        if layout.shippingCells().contains(cell) {
            onOpenShipping()
            return
        }
        let coord = layout.parcel(of: cell)
        if layout.canAddParcel(coord) {
            pendingParcel = coord
            return
        }
        if let hitTool = store.state.fab.placed.first(where: { layout.cells(of: $0).contains(cell) }) {
            selectedToolId = hitTool.id
            return
        }
        // FOUP：レール上ロットのいるセル → LotCard（追跡、§4.5）。
        // 装置前の列のロットは、列の位置（railQueueSlots のセル）でも当たる（deadlock-fix-plan §5.1）
        let queueSlots = Engine.railQueueSlots(state: store.state)
        if let lot = store.state.fab.sim?.lots.first(where: { lot in
            guard case .rail(let cellIndex, _) = lot.location, lot.path.indices.contains(cellIndex) else { return false }
            return lot.path[cellIndex] == cell || queueSlots[lot.id] == cell
        }) {
            selectedToolId = nil
            onTrackLot(lot.id)
            return
        }
        // 投入口・出荷口・ストッカー：小さく見えるズームでも押せるよう、中心から最低 44pt 四方で判定する
        // （装置・FOUP の後、レールの前。ui-redesign §3.11）
        let entryRect = geometry.rect(origin: layout.entry.origin, width: FloorLayout.entrySize.width,
                                      depth: FloorLayout.entrySize.depth)
        if Self.expandedHitRect(entryRect).contains(location) {
            onOpenEntry()
            return
        }
        let shippingRect = geometry.rect(origin: layout.shipping.origin, width: FloorLayout.shippingSize.width,
                                         depth: FloorLayout.shippingSize.depth)
        if Self.expandedHitRect(shippingRect).contains(location) {
            onOpenShipping()
            return
        }
        let stockerRect = geometry.rect(origin: layout.stocker.origin, width: FloorLayout.stockerSize.width,
                                        depth: FloorLayout.stockerSize.depth)
        if layout.stockerCells().contains(cell) || Self.expandedHitRect(stockerRect).contains(location) {
            selectedToolId = nil
            onOpenStockerCard()
            return
        }
        // 混雑しているレールセル（停止ロット 2 個以上）→ RailCard（§2.5・§3.1）
        if layout.railIndex[cell] != nil, (Engine.railCongestion(state: store.state)[cell] ?? 0) >= 2 {
            selectedToolId = nil
            onOpenRailCard(cell)
            return
        }
        // 空き床・それ以外のレール
        selectedToolId = nil
        // MapCardContainer のカードはマップの空いた場所のタップで閉じる（ui-redesign §3 冒頭）。
        // 建設ドロワーは表示中もマップを触れる（ゴースト配置の前段）ので閉じない
        switch store.activeCard {
        case .manage?, .goal?, .entry?, .nodeSwitch?, .shipping?, .research?, .subsidy?, .defect?,
             .problems?, .rail?, .stocker?:
            store.activeCard = nil
        default:
            break
        }
    }

    /// レールモードの1セルタップ（敷設は空きセルのみ。既存レールの向きは変えない）。
    /// 敷くタップは 1 セルのストロークとして下書きに足す（課金は確定の時。trackDRAG S2 §3.1）
    private func railTap(_ cell: GridPoint, layout: FloorLayout) {
        switch railTool {
        case .erase:
            // 消しゴムは今のまま即時に撤去・全額返金（取消の対象外）。下書きのセルなら下書きから外す
            eraseFromDraft([cell])
            if layout.railIndex[cell] != nil && !store.removeRail(at: cell) {
                message = Copy.stockerFull
            }
        case .draw:
            // 既存レールと下書きのセルは何もしない（誤タップで無言の向き変更が起きていたため）。空きなら東向きで下書きへ
            if layout.railIndex[cell] != nil
                || railDraftResult(layout: layout, includePending: false).cells.contains(where: { $0.point == cell }) {
                return
            } else if layout.railPlacementError(at: cell, among: store.state.fab.placed) == nil {
                railDraft.append(RailDraftStroke(points: [cell]))
            }
        }
    }

    /// ダブルタップ：そのセルを画面中央にしてズームを 1 段進める（0.97 → 1.5 → 2.0 → 0.97）
    private func handleDoubleTap(at location: CGPoint) {
        guard canvasSize.width > 0 else { return }
        let cell = FloorGridGeometry(zoom: zoom, pan: panOffset).cell(at: location)
        let next = Self.doubleTapZoomSteps.first { $0 > zoom + 0.01 } ?? Self.doubleTapZoomSteps[0]
        zoom = min(max(next, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
        center(on: cell)
    }

    // MARK: レール

    /// なぞったセル列から敷くセルを決める。純粋な計画ロジックは LinePlanner.plannedRailCells へ移した
    /// （line-build U1：自動レールと共通にし、HeadlessCheck から検証できるよう Foundation だけのファイルに置く）
    static func plannedRailCells(stroke: [GridPoint], layout: FloorLayout) -> [RailCell] {
        LinePlanner.plannedRailCells(stroke: stroke, layout: layout)
    }

    /// 下書きの敷くセル・敷けないセル・新設セル数（trackDRAG S2 §3.1）。includePending なら、
    /// なぞり中の敷くストロークも下書きの最後に足した形で返す（なぞり中のプレビュー用）
    private func railDraftResult(layout: FloorLayout, includePending: Bool) -> RailDraftResult {
        let pending = includePending && railTool == .draw && railStroke.count >= 2 ? railStroke : []
        let key = RailDraftCache.Key(strokes: railDraft, pending: pending, layoutRevision: store.layoutRevision)
        if railDraftCache.key == key { return railDraftCache.value }
        var strokes = railDraft.map { $0.points }
        var erased = railDraft.map { $0.erased }
        if !pending.isEmpty {
            strokes.append(pending)
            erased.append([])
        }
        let value = LinePlanner.draftRailCells(strokes: strokes, layout: layout, tools: store.state.fab.placed,
                                               erased: erased)
        railDraftCache.key = key
        railDraftCache.value = value
        return value
    }

    /// 下書きの総額（新設セル × 200 万円）
    private func railDraftTotalYen(_ result: RailDraftResult) -> Double {
        Double(result.newCount) * Engine.railCellCostYen
    }

    /// 消しゴムが通ったセルを下書きから外す（お金は動かない）。全部のセルを外したストロークは捨てる
    private func eraseFromDraft(_ points: [GridPoint]) {
        guard !railDraft.isEmpty, !points.isEmpty else { return }
        let erasedPoints = Set(points)
        var changed = false
        for index in railDraft.indices {
            let hit = erasedPoints.intersection(railDraft[index].points)
            if !hit.isSubset(of: railDraft[index].erased) {
                railDraft[index].erased.formUnion(hit)
                changed = true
            }
        }
        if changed {
            railDraft.removeAll { Set($0.points).isSubset(of: $0.erased) }
        }
    }

    /// 消しゴムのなぞりの上にある下書きのセル（なぞり中の表示用）
    private func draftEraseTargets(layout: FloorLayout) -> [GridPoint] {
        guard !railDraft.isEmpty, !railStroke.isEmpty else { return [] }
        let stroke = Set(railStroke)
        let existing = layout.railIndex
        return railDraftResult(layout: layout, includePending: false).cells
            .map { $0.point }
            .filter { stroke.contains($0) && existing[$0] == nil }
    }

    /// なぞりの中で撤去対象になる既存レールのセル（重複なし）
    private func eraseTargets(layout: FloorLayout) -> [GridPoint] {
        let existing = layout.railIndex
        var seen = Set<GridPoint>()
        var result: [GridPoint] = []
        for point in railStroke where existing[point] != nil && !seen.contains(point) {
            seen.insert(point)
            result.append(point)
        }
        return result
    }

    private func commitStroke(layout: FloorLayout) {
        defer { railStroke = [] }
        guard !railStroke.isEmpty else { return }
        if railTool == .erase {
            // 消しゴムは今のまま即時に撤去・全額返金で、取消（↶）の対象にしない（trackDRAG S2 §3.1・§3.3）。
            // 下書きのセルの上を通ったら、そのセルを下書きから外す（お金は動かない）
            eraseFromDraft(railStroke)
            var failed = 0
            for point in eraseTargets(layout: layout) {
                if !store.removeRail(at: point) {
                    failed += 1
                }
            }
            if failed > 0 {
                message = "×\(failed) \(Copy.stockerFull)"
            }
            return
        }
        // 敷くストロークは下書きに足すだけ（課金は確定ボタンの時。1 セルだけのなぞりは今までどおり何もしない）
        guard railStroke.count >= 2 else { return }
        railDraft.append(RailDraftStroke(points: railStroke))
        message = nil
    }

    /// 下書きを確定する（trackDRAG S2 §3.2）。総額が所持金を超えれば 1 セルも敷かない（一部だけ敷く挙動は廃止）
    private func confirmRailDraft(layout: FloorLayout) {
        let draft = railDraftResult(layout: layout, includePending: false)
        guard !draft.cells.isEmpty else { return }
        switch store.commitRailPlan(rails: draft.cells, kind: .manualRails) {
        case .railsOnly, .built:
            railDraft = []
            message = nil
        case .insufficientCash:
            message = Copy.noCash
        case .failed:
            message = Copy.cannotLay
        }
    }

    /// レールバーの ↶（trackDRAG S2 §3.3）：下書きにストロークがあれば最後のストロークを外す（お金は動かない）。
    /// 下書きが空なら確定済みのスタックの末尾を戻す（つなぐ・配置・手動レールのどれでも。常設の丸ボタンと同じ）
    private func undoRailStep() {
        if !railDraft.isEmpty {
            railDraft.removeLast()
            message = nil
            return
        }
        let refundYen = store.topBuildUndoPlan?.refundYen ?? 0
        switch store.undoTopBuild() {
        case nil:
            message = nil
            if refundYen > 0 {
                store.enqueue(.info("+" + MoneyFormat.yen(refundYen), isError: false))
            }
        case .stockerFull?:
            message = Copy.stockerFull
        case .blocked?:
            // 戻せない段は GameStore が捨てる。理由は出さない（段数が減るだけ。§5-6）
            break
        }
    }

    private func railModeChanged(_ isOn: Bool) {
        railStroke = []
        strokeCancelled = false
        // 下書きはレールモードに入る時も抜ける時も捨てる（課金していないので何も失わない。§3.2）
        railDraft = []
        railTool = .draw
        message = nil
        // 初めてレールモードに入った時だけ、バーの上に操作の案内を 4 秒出す（ui-redesign §3.10）
        if isOn && !railCoachShown {
            railCoachShown = true
            withAnimation { railCoachVisible = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.railCoachSeconds) {
                withAnimation { railCoachVisible = false }
            }
        } else if !isOn {
            railCoachVisible = false
        }
        if isOn && ghostActive {
            cancelGhost()
        }
        // つなぐの下書きはレールモードに入ったら捨てる（課金していないので何も失わない）
        if isOn {
            cancelConnect()
        }
    }

    /// レールモードのポート候補：装置外周（4近傍）のうち、既にレールがあるセル（RailGraph.portCells）と、
    /// レールを敷けるセル（購入済み・装置／固定設備と重ならない）
    private func portCandidates(layout: FloorLayout, data: FloorDrawData) -> [GridPoint] {
        let graph = RailGraph(layout: layout)
        let rails = layout.railIndex
        var occupied = layout.facilityCells()
        for item in data.tools {
            occupied.formUnion(layout.cells(of: item.tool))
        }
        var result = Set<GridPoint>()
        for item in data.tools {
            let footprint = layout.cells(of: item.tool)
            result.formUnion(graph.portCells(footprint: footprint))
            for cell in footprint {
                for d in RailDirection.ordered {
                    let next = cell.moved(d)
                    if rails[next] == nil, !occupied.contains(next), layout.isPurchased(cell: next) {
                        result.insert(next)
                    }
                }
            }
        }
        return Array(result)
    }

    // MARK: ゴースト（購入・倉庫・持ち上げ移動で共通）

    /// ゴーストの対象装置（購入なら未購入の仮インスタンス、倉庫なら倉庫の装置、持ち上げなら配置済みの装置）
    private func ghostTarget() -> ToolInstance? {
        let fab = store.state.fab
        switch placement {
        case .purchase(let modelId, _):
            return ToolInstance(instance: EquipmentInstance(id: Self.purchaseProbeId, modelId: modelId, level: 1))
        case .stored(let toolId):
            return fab.storedEquipment.first(where: { $0.id == toolId }).map { ToolInstance(instance: $0) }
        case nil:
            guard let movingToolId else { return nil }
            return fab.placed.first(where: { $0.id == movingToolId })
        }
    }

    /// ゴーストの中身を GameStore の建設対象に直したもの（line-build U2・U3）
    private var buildTarget: BuildTarget? {
        switch placement {
        case .purchase(let modelId, _):
            return .purchase(modelId: modelId)
        case .stored(let toolId):
            return .stored(toolId: toolId)
        case nil:
            return movingToolId.map { BuildTarget.move(toolId: $0) }
        }
    }

    /// ゴーストをドラッグ中（掴んで動かしている・持ち上げて動かしている）。この間は計画・プレビューを作り直さない（§8-4）
    private var isDraggingGhost: Bool {
        switch touch?.mode {
        case .ghost?, .lift?: return true
        default: return false
        }
    }

    /// ゴーストの位置に置けるか（区画・重なりだけ。資金・ロックは見ない）。計画とプレビューはこの時だけ作る
    private func ghostFootprintPlaceable(_ ghost: GhostStatus, layout: FloorLayout) -> Bool {
        layout.toolPlacementError(ghost.tool, origin: ghost.origin, rotation: ghostRotation,
                                  among: store.state.fab.placed) == nil
    }

    /// 自動レールの計画（line-build U1・U4）。自動レールが切・ドラッグ中・置けない位置・つながっている位置では空
    private func ghostRails(layout: FloorLayout, ghost: GhostStatus) -> [RailCell] {
        guard autoRailEnabled, !isDraggingGhost, let target = buildTarget,
              ghostFootprintPlaceable(ghost, layout: layout) else { return [] }
        return store.detourPlan(target: target, origin: ghost.origin, rotation: ghostRotation).rails
    }

    /// 自動レールの計画が背骨の時の、戻り側のセル（第2段c）。条件は ghostRails と同じで、計画のキャッシュも共用
    private func ghostReturnCells(layout: FloorLayout, ghost: GhostStatus) -> Set<GridPoint> {
        guard autoRailEnabled, !isDraggingGhost, let target = buildTarget,
              ghostFootprintPlaceable(ghost, layout: layout) else { return [] }
        return store.detourPlanDetail(target: target, origin: ghost.origin, rotation: ghostRotation).spineReturnCells
    }

    /// 「どこなら付くか」（第2段c）：ゴーストのフットプリントが未開区画 1 つに収まる時だけ、その区画で計画が立つセル。
    /// レールのある区画・初期フロアの区画・区画をまたぐゴースト・自動レールが切の時は空（表示を変えない）。
    /// ゴーストの位置によらない集合なので、ドラッグ中もそのまま出す（GameStore がキャッシュする）
    private func ghostAttachableCells(layout: FloorLayout, ghost: GhostStatus) -> Set<GridPoint> {
        guard autoRailEnabled, let target = buildTarget else { return [] }
        let size = FloorLayout.footprintSize(modelId: ghost.tool.modelId, rotation: ghostRotation)
        let footprint = FloorLayout.cells(origin: ghost.origin, size: size)
        guard let parcel = LinePlanner.untouchedParcel(of: footprint, layout: layout) else { return [] }
        return store.attachableCells(target: target, rotation: ghostRotation, parcel: parcel)
    }

    /// ライブプレビュー（line-build U2・U4）。ドラッグ中は作り直さず、直前の値（薄く出す）を返す
    private func ghostPreview(layout: FloorLayout, ghost: GhostStatus, rails: [RailCell]) -> (preview: BuildPreview?, stale: Bool) {
        if isDraggingGhost { return (store.lastBuildPreview, true) }
        guard let target = buildTarget, ghostFootprintPlaceable(ghost, layout: layout) else { return (nil, false) }
        return (store.buildPreview(target: target, origin: ghost.origin, rotation: ghostRotation, rails: rails), false)
    }

    /// ゴーストの対象装置と確定できない理由（ゴーストが無ければ nil）。
    /// 購入は資金・ロック・配置をまとめて Engine.buyBlockReason で、倉庫・移動は配置可否だけを見る
    private func ghostStatus(layout: FloorLayout) -> GhostStatus? {
        guard let origin = ghostOrigin, let tool = ghostTarget() else { return nil }
        let error: String?
        if case .purchase(let modelId, _) = placement {
            error = Engine.buyBlockReason(state: store.state, modelId: modelId, origin: origin, rotation: ghostRotation)
                .map(Self.buyBlockText)
        } else {
            error = layout.toolPlacementError(tool, origin: origin, rotation: ghostRotation, among: store.state.fab.placed)
        }
        return (tool, origin, error)
    }

    static func buyBlockText(_ reason: BuyBlockReason) -> String {
        // ロック理由と置けない理由は Models の文をそのまま使う（§1.3-3）。View 側の 2 種は §3.12 の語で短く
        switch reason {
        case .unknownModel:
            return Copy.cannotBuy
        case .locked(let reasons):
            return reasons.joined(separator: "／")
        case .insufficientCash:
            return Copy.noCash
        case .cannotPlace(let message):
            return message
        }
    }

    /// タップ／ドラッグでゴーストを動かす。近傍に置けるセルがあればスナップし、
    /// 無ければ指の位置そのまま（赤ゴーストで「置けない」ことが分かる）
    private func updateGhost(to raw: GridPoint, layout: FloorLayout) {
        guard let tool = ghostTarget() else { return }
        message = nil
        ghostOrigin = layout.snappedOrigin(for: tool, near: raw, rotation: ghostRotation,
                                           among: store.state.fab.placed) ?? raw
    }

    /// 配置依頼が来たらゴーストを出す。位置は置き場の候補（line-build U5：上流の装置の下流でつながる空き、
    /// 無ければ迂回レールが付く最寄りの空き）で、候補が無ければ今までどおり画面中央のセル（§2.2）。
    /// 候補が画面の見える範囲の外ならカメラを寄せる。nil になったら畳む（持ち上げ中は残す）
    private func beginPlacement(_ request: PlacementRequest?) {
        guard let request else {
            if movingToolId == nil {
                ghostOrigin = nil
                ghostRotation = 0
            }
            return
        }
        movingToolId = nil
        ghostOrigin = nil
        ghostRotation = 0
        message = nil
        cancelConnect()
        if store.railMode {
            store.railMode = false
        }
        if case .stored(let toolId) = request,
           !store.state.fab.storedEquipment.contains(where: { $0.id == toolId }) {
            placement = nil
            return
        }
        guard let layout = store.state.fab.layout, canvasSize.width > 0, let tool = ghostTarget() else { return }
        var fromToolId: UUID?
        if case .purchase(_, let from) = request { fromToolId = from }
        if let suggestion = LinePlanner.suggestedPlacement(state: store.state, tool: tool, fromToolId: fromToolId) {
            ghostRotation = suggestion.rotation
            ghostOrigin = suggestion.origin
            let size = FloorLayout.footprintSize(modelId: tool.modelId, rotation: suggestion.rotation)
            let top = visibleTopEdge
            let bottom = max(dockTopEdge, top + 1)
            focus(origin: suggestion.origin, width: size.width, depth: size.depth,
                  within: CGRect(x: 0, y: top, width: canvasSize.width, height: bottom - top))
            return
        }
        let center = FloorGridGeometry(zoom: zoom, pan: panOffset)
            .cell(at: CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2))
        let size = FloorLayout.footprintSize(modelId: tool.modelId, rotation: ghostRotation)
        updateGhost(to: GridPoint(x: center.x - size.width / 2, y: center.y - size.depth / 2), layout: layout)
    }

    /// 確定ボタン（購入して置く／倉庫から置く／移動）。line-build U3：計画レールと装置をまとめて確定する
    /// （GameStore.buildAndConnect。総額を先に確かめ、途中で失敗したら何も変えない）。自動レールが切なら計画レールは空で、
    /// 従来の buyAndPlace／placeStoredTool／movePlacedTool と同じ Engine の関数だけが呼ばれる
    private func confirmPlacement(layout: FloorLayout) {
        guard let ghost = ghostStatus(layout: layout), ghost.error == nil, let target = buildTarget else {
            message = Copy.cannotPlace
            return
        }
        let rails = ghostRails(layout: layout, ghost: ghost)
        switch store.buildAndConnect(target: target, origin: ghost.origin, rotation: ghostRotation, rails: rails) {
        case .built(let toolId):
            let wasMove = placement == nil
            finishGhost()
            if !wasMove {
                placement = nil
                selectedToolId = toolId
            }
        case .railsOnly:
            // 装置の確定（buildAndConnect）では来ない。レールだけの確定（trackDRAG S0 の commitRailPlan）の結果
            finishGhost()
        case .insufficientCash:
            message = Copy.noCash
        case .failed:
            switch target {
            case .purchase: message = Copy.cannotBuy
            case .stored: message = Copy.cannotPlace
            case .move: message = "移動できない"
            }
        }
    }

    private func finishGhost() {
        movingToolId = nil
        ghostOrigin = nil
        ghostRotation = 0
        message = nil
    }

    private func cancelGhost() {
        finishGhost()
        placement = nil
    }

    private func editOverlay(layout: FloorLayout, data: FloorDrawData) -> FloorEditOverlay {
        var overlay = FloorEditOverlay()
        overlay.addableParcels = Self.addableParcels(layout: layout)
        if let ghost = ghostStatus(layout: layout) {
            overlay.ghostOrigin = ghost.origin
            overlay.ghostSize = FloorLayout.footprintSize(modelId: ghost.tool.modelId, rotation: ghostRotation)
            overlay.ghostValid = ghost.error == nil
            // line-build U4：ゴーストの番号、計画レール（なぞりのプレビューと同じ描き方）、未接続のプラグ
            if let process = Catalog.model(id: ghost.tool.modelId)?.process {
                overlay.ghostProcess = process
                overlay.ghostStepRank = LinePlanner.stepRanks(state: store.state)[process]
            }
            if !store.railMode {
                let rails = ghostRails(layout: layout, ghost: ghost)
                // 第2段c：背骨の戻り側は strokeCells から分けて持ち、弱く描く（本線側は今までどおり）
                let returnCells = ghostReturnCells(layout: layout, ghost: ghost)
                overlay.strokeCells = rails.map { $0.point }.filter { !returnCells.contains($0) }
                overlay.plannedReturnCells = rails.map { $0.point }.filter { returnCells.contains($0) }
                // 第2段c：未開区画では、計画が立つセルを床に薄く塗る
                overlay.attachableCells = Array(ghostAttachableCells(layout: layout, ghost: ghost))
                if !isDraggingGhost, let preview = ghostPreview(layout: layout, ghost: ghost, rails: rails).preview {
                    overlay.ghostUnconnected = !preview.connected
                }
            }
        }
        overlay.liftedToolId = placement == nil ? movingToolId : nil
        // 配置直後フラッシュ（§3.2）：配置から 1 秒以内だけ対象を渡す
        if let feedback = store.placementFeedback {
            let phase = Date().timeIntervalSince(feedback.at)
            if phase <= 1 {
                overlay.placementFlashToolId = feedback.toolId
                overlay.placementFlashPhase = max(phase, 0)
            }
        }
        if store.railMode {
            // 下書き（trackDRAG S2）は道具によらず計画レールの描き方で出す。敷くなぞり中はそのストロークも足す
            let draft = railDraftResult(layout: layout, includePending: true)
            overlay.strokeCells = draft.cells.map { $0.point }
            overlay.blockedCells = draft.blocked
            if railTool == .erase {
                overlay.eraseCells = eraseTargets(layout: layout) + draftEraseTargets(layout: layout)
            }
            overlay.portCells = portCandidates(layout: layout, data: data)
        }
        if !store.railMode && !ghostActive {
            applyConnectOverlay(&overlay, layout: layout)
        }
        return overlay
    }

    // MARK: つなぐドラッグ（trackDRAG S1、design/connect-drag-plan-2026-12-07.md §2）

    /// 装置のつまみの位置（セル単位）：フットプリントの東辺の中央から半セル外。そのセルが未購入なら南・西・北の順
    private func connectKnobUnit(tool: ToolInstance, layout: FloorLayout) -> CGPoint? {
        let size = FloorLayout.footprintSize(modelId: tool.modelId, rotation: tool.rotation)
        let x0 = CGFloat(tool.origin.x)
        let y0 = CGFloat(tool.origin.y)
        let w = CGFloat(size.width)
        let d = CGFloat(size.depth)
        let candidates = [
            CGPoint(x: x0 + w + 0.5, y: y0 + d / 2),
            CGPoint(x: x0 + w / 2, y: y0 + d + 0.5),
            CGPoint(x: x0 - 0.5, y: y0 + d / 2),
            CGPoint(x: x0 + w / 2, y: y0 - 0.5),
        ]
        return candidates.first { unit in
            layout.isPurchased(cell: GridPoint(x: Int(unit.x.rounded(.down)), y: Int(unit.y.rounded(.down))))
        }
    }

    /// 始点の印の位置（セル単位）：装置はつまみ、レールはセルの中心
    private func connectStartUnit(_ end: LinePlanner.ConnectEnd, layout: FloorLayout) -> CGPoint? {
        switch end {
        case .tool(let id):
            guard let tool = store.state.fab.placed.first(where: { $0.id == id }) else { return nil }
            return connectKnobUnit(tool: tool, layout: layout)
        case .rail(let point):
            return CGPoint(x: CGFloat(point.x) + 0.5, y: CGFloat(point.y) + 0.5)
        }
    }

    /// つまみ（§2.1）：通常モードで、選択中の装置（ToolCard が出ている）か、開いているレールカードのセルにだけ出す
    private func connectKnob(layout: FloorLayout) -> (end: LinePlanner.ConnectEnd, unit: CGPoint)? {
        guard !store.railMode, !ghostActive, connectDraft == nil else { return nil }
        if let id = selectedToolId {
            guard let tool = store.state.fab.placed.first(where: { $0.id == id }),
                  let unit = connectKnobUnit(tool: tool, layout: layout) else { return nil }
            return (.tool(id), unit)
        }
        if case .rail(let cell)? = store.activeCard,
           let start = LinePlanner.resolveConnectEnd(at: cell, role: .start, from: nil, layout: layout,
                                                     tools: store.state.fab.placed),
           let unit = connectStartUnit(start, layout: layout) {
            return (start, unit)
        }
        return nil
    }

    /// 未接続の装置のつまみ（シボ条件(2)）：layoutProblems の入口・出口の未接続から対象を導く（FloorDrawData のグレーのランプ・
    /// 切断プラグと同じ集合）。選択中の装置は connectKnob で出すので除く。並びは placed の順
    private func unconnectedToolKnobs(layout: FloorLayout) -> [(end: LinePlanner.ConnectEnd, unit: CGPoint)] {
        guard !store.railMode, !ghostActive, connectDraft == nil else { return [] }
        var unconnected = Set<UUID>()
        for problem in store.layoutProblems {
            switch problem {
            case .unconnectedInput(let toolId, _), .unconnectedOutput(let toolId, _):
                unconnected.insert(toolId)
            case .lineBreak:
                break
            }
        }
        guard !unconnected.isEmpty else { return [] }
        var knobs: [(end: LinePlanner.ConnectEnd, unit: CGPoint)] = []
        for tool in store.state.fab.placed where unconnected.contains(tool.id) && tool.id != selectedToolId {
            if let unit = connectKnobUnit(tool: tool, layout: layout) {
                knobs.append((.tool(tool.id), unit))
            }
        }
        return knobs
    }

    /// 終点の強調の矩形（装置はフットプリント、レールはそのセル）
    private func connectEndRect(_ end: LinePlanner.ConnectEnd, layout: FloorLayout)
        -> (origin: GridPoint, width: Int, depth: Int)? {
        switch end {
        case .tool(let id):
            guard let tool = store.state.fab.placed.first(where: { $0.id == id }) else { return nil }
            let size = FloorLayout.footprintSize(modelId: tool.modelId, rotation: tool.rotation)
            return (tool.origin, size.width, size.depth)
        case .rail(let point):
            return (point, 1, 1)
        }
    }

    /// タッチの始点がつまみ（下書き中は終点の印）の当たり判定に入っていれば、つなぐドラッグの始点
    private func connectGrab(at location: CGPoint, geometry: FloorGridGeometry,
                             layout: FloorLayout) -> LinePlanner.ConnectEnd? {
        if let draft = connectDraft {
            guard let end = connectEndRect(draft.plan.to, layout: layout) else { return nil }
            let rect = geometry.rect(origin: end.origin, width: end.width, depth: end.depth)
            return Self.expandedHitRect(rect).contains(location) ? draft.plan.from : nil
        }
        if let knob = connectKnob(layout: layout) {
            let center = geometry.point(unit: knob.unit)
            if hypot(location.x - center.x, location.y - center.y) <= Self.connectKnobHitRadius {
                return knob.end
            }
        }
        // 未接続の装置のつまみ（シボ条件(2)）：同じ当たり判定。掴んでも選択は変えない
        for knob in unconnectedToolKnobs(layout: layout) {
            let center = geometry.point(unit: knob.unit)
            if hypot(location.x - center.x, location.y - center.y) <= Self.connectKnobHitRadius {
                return knob.end
            }
        }
        return nil
    }

    /// ドラッグ中：指のセルから終点を決め、終点が前回と変わった時だけ計画する（§2.4）。
    /// 直前の計算が 50ms を超えていたら、同じ終点に 100ms 留まってから計算する（待つ間は直前の計画を薄く描く）
    private func updateConnectTarget(from: LinePlanner.ConnectEnd, cell: GridPoint, layout: FloorLayout) {
        let end = LinePlanner.resolveConnectEnd(at: cell, role: .end, from: from, layout: layout,
                                                tools: store.state.fab.placed)
        guard var hover = connectHover, hover.to != end else { return }
        hover.to = end
        guard let end, end != from else {
            hover.plan = nil
            hover.stale = false
            connectHover = hover
            return
        }
        if store.hasConnectionPlan(from: from, to: end) || store.lastConnectPlanSeconds <= Self.connectThrottleSeconds {
            hover.plan = store.connectionPlan(from: from, to: end)
            hover.stale = false
        } else {
            hover.stale = hover.plan != nil
            let touchId = touch?.id
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.connectSettleSeconds) {
                guard let current = touch, current.id == touchId, current.mode == .connect(from: from),
                      var latest = connectHover, latest.to == end else { return }
                latest.plan = store.connectionPlan(from: from, to: end)
                latest.stale = false
                connectHover = latest
            }
        }
        connectHover = hover
    }

    /// 離した時（§2.1）：終点なし・始点と同じなら何もしない（下書きがあればそのまま）。終点があれば下書きにする
    private func finishConnectDrag(from: LinePlanner.ConnectEnd) {
        let hover = connectHover
        connectHover = nil
        guard let to = hover?.to, to != from else { return }
        connectDraft = makeConnectDraft(store.connectionPlan(from: from, to: to))
        message = nil
    }

    private func makeConnectDraft(_ plan: LinePlanner.ConnectPlan) -> ConnectDraft {
        // ライン WPH の From→To は確定できる判定の時だけ、離した時に 1 回だけ計算する（§2.4）
        let preview = plan.canCommit ? store.railPlanPreview(rails: plan.rails) : nil
        return ConnectDraft(plan: plan, preview: preview, layoutRevision: store.layoutRevision)
    }

    /// 下書きの確定（§2.1）：確定の直前に今の state で判定し直し、赤に変わっていたら確定せず下書きを作り直す。
    /// 通れば store.commitRailPlan(kind: .connect)。成功したら通常モードへ（選択はそのまま）
    private func confirmConnection() {
        guard let draft = connectDraft else { return }
        let plan = draft.plan
        if plan.verdict == .notNeeded {
            cancelConnect()
            return
        }
        if store.layoutRevision != draft.layoutRevision {
            // 下書きの後にレイアウトが変わった：計画が変わるなら作り直して見せる（確定はしない）
            let fresh = store.connectionPlan(from: plan.from, to: plan.to)
            if fresh != plan {
                connectDraft = makeConnectDraft(fresh)
                return
            }
        }
        if case .blocked = store.evaluateConnection(rails: plan.rails, from: plan.from, to: plan.to) {
            connectDraft = makeConnectDraft(store.connectionPlan(from: plan.from, to: plan.to))
            return
        }
        switch store.commitRailPlan(rails: plan.rails, kind: .connect) {
        case .railsOnly, .built:
            connectDraft = nil
            message = nil
        case .insufficientCash:
            message = Copy.noCash
        case .failed:
            message = Copy.cannotLay
        }
    }

    /// 下書き・ドラッグを捨てる（課金は一度もしていない）
    private func cancelConnect() {
        connectDraft = nil
        connectHover = nil
        if case .connect? = touch?.mode { touch?.mode = .pan }
    }

    /// 判定の色（§2.3）
    static func connectTone(_ verdict: LinePlanner.ConnectVerdict) -> ConnectTone {
        switch verdict {
        case .notNeeded, .flows: return .ok
        case .flowsWithNote: return .note
        case .blocked: return .blocked
        }
    }

    static func connectColor(_ tone: ConnectTone) -> Color {
        switch tone {
        case .ok: return .blue
        case .note: return .yellow
        case .blocked: return .red
        }
    }

    /// 工程順バッジと同じ丸数字（1〜20。それ以外は数字のまま）
    static func circledRank(_ rank: Int) -> String {
        guard (1...20).contains(rank), let scalar = Unicode.Scalar(UInt32(0x2460 + rank - 1)) else { return "\(rank)" }
        return String(Character(scalar))
    }

    /// 終点の脇の札（§2.3 の表）。文字は「経路なし」以外は既存の語、ほかはアイコンと数字
    private func connectTag(_ plan: LinePlanner.ConnectPlan) -> ConnectTag? {
        switch plan.verdict {
        case .notNeeded:
            return ConnectTag(tone: .ok, systemImage: "checkmark", text: nil)
        case .flows:
            return ConnectTag(tone: .ok, systemImage: nil,
                              text: MoneyFormat.yen(Double(plan.newCellCount) * Engine.railCellCostYen))
        case .flowsWithNote(.outOfOrder(let fromRank, let toRank)):
            return ConnectTag(tone: .note, systemImage: nil,
                              text: "\(Self.circledRank(fromRank))→\(Self.circledRank(toRank))")
        case .flowsWithNote(.viaStocker):
            return ConnectTag(tone: .note, systemImage: "archivebox", text: nil)
        case .blocked(.noRoute):
            return ConnectTag(tone: .blocked, systemImage: nil, text: Copy.noRoute)
        case .blocked(.unconnected):
            return ConnectTag(tone: .blocked, systemImage: "powerplug", text: Copy.unconnected)
        case .blocked(.noDestination):
            return ConnectTag(tone: .blocked, systemImage: nil, text: Copy.noDestination)
        case .blocked(.invalidEnd):
            // 終点の印を赤にするだけ（文字なし）
            return nil
        }
    }

    /// つなぐドラッグの描画の値（ドラッグ中・下書き・つまみ）
    private func applyConnectOverlay(_ overlay: inout FloorEditOverlay, layout: FloorLayout) {
        if case .connect(let from)? = touch?.mode, let hover = connectHover {
            let start = connectStartUnit(from, layout: layout)
            overlay.connectKnob = start
            if let to = hover.to {
                overlay.connectEndRect = connectEndRect(to, layout: layout)
                if let plan = hover.plan {
                    overlay.connectCells = plan.rails.map { $0.point }
                    overlay.connectTone = Self.connectTone(plan.verdict)
                    overlay.connectStale = hover.stale
                    if !hover.stale && plan.to == to {
                        overlay.connectEndTone = Self.connectTone(plan.verdict)
                        overlay.connectTag = connectTag(plan)
                    }
                }
            } else {
                // 終点が決まっていない間は、つまみから指までのゴム紐
                overlay.connectRubberFrom = start
                overlay.connectRubberTo = FloorGridGeometry(zoom: zoom, pan: panOffset).unit(hover.finger)
            }
        } else if let draft = connectDraft {
            overlay.connectCells = draft.plan.rails.map { $0.point }
            overlay.connectTone = Self.connectTone(draft.plan.verdict)
            overlay.connectEndRect = connectEndRect(draft.plan.to, layout: layout)
            overlay.connectEndTone = Self.connectTone(draft.plan.verdict)
            overlay.connectTag = connectTag(draft.plan)
            overlay.connectKnob = connectStartUnit(draft.plan.from, layout: layout)
        } else {
            if let knob = connectKnob(layout: layout) {
                overlay.connectKnob = knob.unit
            }
            overlay.unconnectedKnobs = unconnectedToolKnobs(layout: layout).map { $0.unit }
        }
    }

    // MARK: 施設帯・売地（位置は layout.parcels から View 側で導出。FloorLayout には何も足さない）

    /// 購入済み区画に辺で接する未購入区画（売地看板の対象）
    static func addableParcels(layout: FloorLayout) -> [ParcelCoord] {
        var result: [ParcelCoord] = []
        for y in 0...FloorLayout.maxParcel {
            for x in 0...FloorLayout.maxParcel {
                let coord = ParcelCoord(x: x, y: y)
                if layout.canAddParcel(coord) {
                    result.append(coord)
                }
            }
        }
        return result
    }

    /// 施設帯の左上セルと幅（区画の外接矩形の北側 3 行。区画を北へ買い足すと帯も北へ逃げる）
    static func facilityBand(layout: FloorLayout) -> (origin: GridPoint, width: Int) {
        let size = FloorLayout.parcelSize
        let xs = layout.parcels.map { $0.x }
        let ys = layout.parcels.map { $0.y }
        let minX = (xs.min() ?? 0) * size
        let maxX = ((xs.max() ?? 0) + 1) * size
        let minY = (ys.min() ?? 0) * size
        return (GridPoint(x: minX, y: minY - facilityBandRows), maxX - minX)
    }

    /// 帯の幅を 3 等分したときの i 番目の列範囲（帯の左端からの相対）
    static func facilitySpan(_ index: Int, width: Int) -> Range<Int> {
        (width * index / 3)..<(width * (index + 1) / 3)
    }

    /// セルが施設帯の建物なら、その種類
    static func facility(at cell: GridPoint, layout: FloorLayout) -> FacilityKind? {
        let band = facilityBand(layout: layout)
        guard (band.origin.y..<band.origin.y + facilityBandRows).contains(cell.y) else { return nil }
        let dx = cell.x - band.origin.x
        for (i, kind) in facilityOrder.enumerated() where facilitySpan(i, width: band.width).contains(dx) {
            return kind
        }
        return nil
    }

    /// 建物の中心セル（ドックの施設ショートカットで MapFocusRequest.point に使う）
    static func facilityCenter(_ kind: FacilityKind, layout: FloorLayout) -> GridPoint {
        let band = facilityBand(layout: layout)
        let index = facilityOrder.firstIndex(of: kind) ?? 0
        let span = facilitySpan(index, width: band.width)
        return GridPoint(x: band.origin.x + (span.lowerBound + span.upperBound) / 2, y: band.origin.y + 1)
    }

    // MARK: カメラ

    /// 初期ズームの範囲（map-declutter §3.5）。下限は区画を買い足して外接矩形が広がった時、上限は大画面用
    static let initialZoomRange: ClosedRange<CGFloat> = 0.8...1.2
    /// 見える範囲の下端：ドックの上端からクイックチップ 1 段分（44pt＋間隔 8pt）上（§3.5）
    static let quickChipRowReserve: CGFloat = 44 + 8
    /// 下部カード（ToolCard の畳んだ高さ）とドックの間の間隔（ContentView の .padding(.bottom, 8)）
    static let bottomCardGap: CGFloat = 8

    /// 上の常時 UI（目標ストリップ）の下端（キャンバス座標）。未計測なら topChromeHeight＋margin（§3.5）
    private var visibleTopEdge: CGFloat {
        topChromeFrame == .zero
            ? Self.topChromeHeight + FloorGridGeometry.margin
            : topChromeFrame.maxY - canvasOrigin.y
    }

    /// ドックの上端（キャンバス座標）。未計測なら画面下端から dockHeight
    private var dockTopEdge: CGFloat {
        bottomBarFrame == .zero
            ? canvasSize.height - Self.dockHeight
            : bottomBarFrame.minY - canvasOrigin.y
    }

    /// 初回表示（map-declutter §3.5・U1）：購入区画の外接矩形の列数で画面幅に合わせ（zoom0 を [0.8, 1.2] に収める）、
    /// 横は購入区画の中心、縦は施設帯の上端と購入区画の下端の中点を「見える範囲」（目標ストリップの下端〜
    /// ドックの上端からチップ 1 段分上）の縦中央に置く。施設帯〜床の下端が収まらない時は本線の重心を縦中央に置く
    private func fitIfNeeded(layout: FloorLayout) {
        guard !didFit, canvasSize.width > 0, canvasSize.height > 0 else { return }
        didFit = true
        applyInitialFit(layout: layout)
    }

    private func applyInitialFit(layout: FloorLayout) {
        let size = FloorLayout.parcelSize
        let xs = layout.parcels.map { $0.x }
        let ys = layout.parcels.map { $0.y }
        let minX = (xs.min() ?? 0) * size
        let maxX = ((xs.max() ?? 0) + 1) * size
        let maxY = ((ys.max() ?? 0) + 1) * size
        let bandTop = Self.facilityBand(layout: layout).origin.y
        let columns = CGFloat(max(maxX - minX, 1))
        let margin = FloorGridGeometry.margin
        let base = FloorGridGeometry.baseCellSize
        let widthFit = (canvasSize.width - margin * 2) / (columns * base)
        let initial = min(max(widthFit, Self.initialZoomRange.lowerBound), Self.initialZoomRange.upperBound)
        let fitted = min(max(initial, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
        // ミッション段 1 に数えない扱いは今のまま。決め直しで zoom が変わらない時に、
        // 前回の fit で立てた印を onChange(of: zoom) が消す前に上書きしないよう、立てるだけにする
        if fitted != zoom { ignoreNextZoomChange = true }
        zoom = fitted
        let cs = base * fitted

        let top = visibleTopEdge
        let bottom = max(dockTopEdge - Self.quickChipRowReserve, top + 1)
        let visibleCenterY = (top + bottom) / 2
        let centerX = CGFloat(minX + maxX) / 2
        let centerY: CGFloat
        if CGFloat(maxY - bandTop) * cs <= bottom - top {
            centerY = CGFloat(bandTop + maxY) / 2
        } else if let line = Self.mainLineCells(layout: layout), !line.isEmpty {
            // 本線の重心（セル中心の平均）。施設帯は上に切れてよい（§3.5）
            centerY = line.reduce(CGFloat(0)) { $0 + CGFloat($1.y) + 0.5 } / CGFloat(line.count)
        } else {
            centerY = CGFloat(bandTop + maxY) / 2
        }
        let pan = CGSize(width: canvasSize.width / 2 - margin - centerX * cs,
                         height: visibleCenterY - margin - centerY * cs)
        panOffset = pan
        // 上下の UI の枠が未計測なら代替値で決めたので、測れた時に決め直せるよう覚えておく
        if topChromeFrame == .zero || bottomBarFrame == .zero {
            provisionalFit = (zoom: fitted, pan: pan)
        } else {
            provisionalFit = nil
        }
    }

    /// 初期画角を代替値で決めたあと、上下の UI の枠が測れたら 1 回だけ決め直す。
    /// プレイヤーがすでにパン・ズームしていたら（カメラが決めた時のままでなければ）何もしない
    private func refitIfProvisional() {
        guard let fit = provisionalFit else { return }
        guard fit.zoom == zoom, fit.pan == panOffset, let layout = store.state.fab.layout else {
            provisionalFit = nil
            return
        }
        applyInitialFit(layout: layout)
    }

    /// 本線のセル（map-declutter §3.2）：投入口のポートセルから、レールの進行方向に辿って出荷口のポートセルに着くまでの
    /// 最短経路。経路が無い（寸断中・ポートが無い）なら nil（呼び出し側で全セルを本線扱いにする）
    static func mainLineCells(layout: FloorLayout) -> [GridPoint]? {
        let graph = RailGraph(layout: layout)
        let starts = graph.portCells(footprint: layout.entryCells())
        let goals = Set(graph.portCells(footprint: layout.shippingCells()))
        guard !starts.isEmpty, !goals.isEmpty else { return nil }
        return graph.shortestPath(from: starts, to: goals)
    }

    /// 装置が「見える範囲」（目標ストリップの下端〜ToolCard の上端）の外なら、その範囲の中央へパンする（map-declutter §3.3・U4）
    private func focus(on toolId: UUID) {
        guard let tool = store.state.fab.placed.first(where: { $0.id == toolId }) else { return }
        let size = FloorLayout.footprintSize(modelId: tool.modelId, rotation: tool.rotation)
        guard canvasSize.width > 0 else { return }
        let top = visibleTopEdge
        let cardTop = dockTopEdge - Self.bottomCardGap - ToolCard.compactHeight
        let visible = CGRect(x: 0, y: top, width: canvasSize.width, height: max(cardTop - top, 1))
        focus(origin: tool.origin, width: size.width, depth: size.depth, within: visible)
    }

    private func focus(origin: GridPoint, width: Int, depth: Int, within area: CGRect? = nil) {
        guard canvasSize.width > 0 else { return }
        let geometry = FloorGridGeometry(zoom: zoom, pan: panOffset)
        let rect = geometry.rect(origin: origin, width: width, depth: depth)
        let bounds = area ?? CGRect(origin: .zero, size: canvasSize)
        guard !bounds.contains(rect) else { return }
        panOffset = CGSize(width: panOffset.width + bounds.midX - rect.midX,
                           height: panOffset.height + bounds.midY - rect.midY)
    }

    /// セルを画面中央に置く（ダブルタップズーム用）
    private func center(on cell: GridPoint) {
        guard canvasSize.width > 0 else { return }
        let cs = FloorGridGeometry.baseCellSize * zoom
        let margin = FloorGridGeometry.margin
        panOffset = CGSize(width: canvasSize.width / 2 - margin - (CGFloat(cell.x) + 0.5) * cs,
                           height: canvasSize.height / 2 - margin - (CGFloat(cell.y) + 0.5) * cs)
    }

    // MARK: 追跡中 FOUP の方向矢印（§4.5）

    /// 8 方位の矢印（東から反時計回り、45° ごと）
    static let directionArrows = ["→", "↗", "↑", "↖", "←", "↙", "↓", "↘"]

    /// 追跡中ロットが見えているセル範囲の外にあるなら、画面中央から見た方向の矢印。
    /// 範囲内・追跡なし・ロットが見つからない（出荷済み・仮想搬送中）・キャンバス未確定なら nil
    private func trackedLotDirection(state: GameState) -> String? {
        guard let lotId = store.trackedLotId, let layout = state.fab.layout,
              canvasSize.width > 0, canvasSize.height > 0,
              let cell = Self.lotAnchorCell(state: state, layout: layout, lotId: lotId) else { return nil }
        let geometry = FloorGridGeometry(zoom: zoom, pan: panOffset)
        let topLeft = geometry.cell(at: .zero)
        let bottomRight = geometry.cell(at: CGPoint(x: canvasSize.width, y: canvasSize.height))
        if (topLeft.x...bottomRight.x).contains(cell.x) && (topLeft.y...bottomRight.y).contains(cell.y) {
            return nil
        }
        let target = geometry.center(cell)
        // 画面座標は y が下向きなので、角度は上向きを正にして求める
        let angle = atan2(-(target.y - canvasSize.height / 2), target.x - canvasSize.width / 2)
        let sector = Int((angle / (.pi / 4)).rounded())
        return Self.directionArrows[(sector % 8 + 8) % 8]
    }

    /// ロットの代表セル：レール上は path[cellIndex]（装置前の列のロットは railQueueSlots のセル）、
    /// ポート内は装置の原点、ストッカー／投入口はそのエリアの原点
    static func lotAnchorCell(state: GameState, layout: FloorLayout, lotId: UUID) -> GridPoint? {
        guard let lot = state.fab.sim?.lots.first(where: { $0.id == lotId }) else { return nil }
        switch lot.location {
        case .rail(let cellIndex, _):
            guard lot.path.indices.contains(cellIndex) else { return nil }
            return Engine.railQueueSlots(state: state)[lot.id] ?? lot.path[cellIndex]
        case .port(let toolId, _):
            return state.fab.placed.first(where: { $0.id == toolId })?.origin
        case .stocker:
            return layout.stocker.origin
        case .entry:
            return layout.entry.origin
        case .inTransit:
            // 仮想搬送（layout なしの旧モード）はフロア上に位置を持たない
            return nil
        }
    }

    private func handleFocusRequest(_ request: MapFocusRequest?) {
        guard let request else { return }
        if let toolId = request.toolId {
            selectedToolId = toolId
            focus(on: toolId)
        } else if let point = request.point {
            focus(origin: point, width: 1, depth: 1)
        }
        focusRequest = nil
    }

    /// 「移動」依頼：長押しと同じ持ち上げを始める（対象が無ければ何もせず依頼だけ消す）
    private func handleMoveRequest(_ toolId: UUID?) {
        guard let toolId else { return }
        beginLift(toolId: toolId)
        moveRequest = nil
    }

    // MARK: 配置バー・レールバー（ドックの位置、ui-redesign §3.10）

    /// ドックの位置（画面下端、高さ 64pt）に配置バーかレールバーを出し、その上に 1 行の通知（エラー・案内）を積む
    @ViewBuilder
    private func bottomBarLayer(layout: FloorLayout, canvasFrame: CGRect, size: CGSize) -> some View {
        // ContentView が測ったドックの枠をキャンバスの座標へ。未計測なら画面下端
        let barBottom = bottomBarFrame == .zero
            ? size.height
            : min(max(bottomBarFrame.maxY - canvasFrame.minY, Self.dockHeight), size.height)
        VStack(spacing: 6) {
            Spacer(minLength: 0)
            if store.railMode {
                if railCoachVisible {
                    barNotice("なぞって敷く・2本指で移動", isError: false)
                }
                railNotice(layout: layout)
                railBar(layout: layout)
            } else if let ghost = ghostStatus(layout: layout) {
                // line-build U4：確定ボタンは総額（装置＋計画レールの新設セル）、バーの上の 1 行はプレビュー
                let rails = ghostRails(layout: layout, ghost: ghost)
                let shown = ghostPreview(layout: layout, ghost: ghost, rails: rails)
                let totalYen = placementTotalYen(rails: rails)
                if let error = ghost.error {
                    barNotice(error, isError: true)
                } else if let message {
                    barNotice(message, isError: true)
                } else if totalYen > store.state.cashYen {
                    barNotice(Copy.noCash, isError: true)
                } else if let preview = shown.preview {
                    previewNotice(preview, stale: shown.stale)
                }
                placementBar(layout: layout, ghost: ghost, totalYen: totalYen)
            } else if let draft = connectDraft {
                // つなぐの下書き（trackDRAG S1 §2.1）：バーの上の 1 行は、確定できる判定なら From→To、赤なら理由
                connectNotice(draft)
                connectBar(draft)
            }
        }
        .frame(width: size.width, height: barBottom)
    }

    /// 下書きの総額（新設セル × 200 万円）
    private func connectTotalYen(_ plan: LinePlanner.ConnectPlan) -> Double {
        Double(plan.newCellCount) * Engine.railCellCostYen
    }

    /// 下書きのバーの上の 1 行（§2.1・§2.3）：失敗 → 赤の理由 → 資金不足 → ライン WPH の From→To
    @ViewBuilder
    private func connectNotice(_ draft: ConnectDraft) -> some View {
        let plan = draft.plan
        if let message {
            barNotice(message, isError: true)
        } else if case .blocked(let block) = plan.verdict {
            switch block {
            case .noRoute:
                barNotice(Copy.noRoute, isError: true)
            case .unconnected:
                Label(Copy.unconnected, systemImage: "powerplug")
                    .font(.caption.bold())
                    .foregroundStyle(Color.red)
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.horizontal, 12)
            case .noDestination:
                barNotice(Copy.noDestination, isError: true)
            case .invalidEnd:
                EmptyView()
            }
        } else if plan.canCommit && connectTotalYen(plan) > store.state.cashYen {
            barNotice(Copy.noCash, isError: true)
        } else if let preview = draft.preview {
            FromTo(from: preview.lineWPHBefore, to: preview.lineWPHAfter, systemImage: "speedometer", label: "ライン")
                .font(.caption.bold())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(.horizontal, 12)
                .transition(.opacity)
        }
    }

    /// 下書きのバー（§2.1）：キャンセル（56×52）／確定（残り全幅、文字は総額）。
    /// 赤の判定と所持金不足では押せない。もう流れている（notNeeded）時は ✓ だけで閉じる
    private func connectBar(_ draft: ConnectDraft) -> some View {
        let plan = draft.plan
        let totalYen = connectTotalYen(plan)
        let notNeeded = plan.verdict == .notNeeded
        let canConfirm = notNeeded || (plan.canCommit && totalYen <= store.state.cashYen)
        return HStack(spacing: 8) {
            barIconButton("xmark", label: Copy.cancel, width: 56, height: 52) {
                cancelConnect()
                message = nil
            }
            Button {
                confirmConnection()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark")
                    if !notNeeded {
                        Text(MoneyFormat.yen(totalYen))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                }
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(RoundedRectangle(cornerRadius: 12)
                    .fill(canConfirm ? Color.accentColor : Color.gray.opacity(0.5)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canConfirm)
            .accessibilityLabel(Text(notNeeded ? Copy.done : MoneyFormat.yen(totalYen)))
            .padding(.leading, 8)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .frame(height: Self.dockHeight)
        .background(.ultraThinMaterial)
    }

    /// バーの上の 1 行（置けない理由・失敗・初回案内）
    private func barNotice(_ text: String, isError: Bool) -> some View {
        Label(text, systemImage: isError ? "exclamationmark.circle" : "hand.draw")
            .font(.caption.bold())
            .foregroundStyle(isError ? Color.red : Color.primary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
            .padding(.horizontal, 12)
            .transition(.opacity)
    }

    /// バーの上の 1 行（line-build U4・§4.4・§4.5）：つながる時は From→To（ライン WPH・工程歩留まり、検査なら検出率）、
    /// つながらない時はプラグ＋「未接続」。文字は増やさずアイコン＋数値だけ。ドラッグ中は直前の値を薄く出す
    private func previewNotice(_ preview: BuildPreview, stale: Bool) -> some View {
        let percent: (Double) -> String = { MoneyFormat.percent($0) }
        return Group {
            if preview.connected {
                HStack(spacing: 12) {
                    FromTo(from: preview.lineWPHBefore, to: preview.lineWPHAfter, systemImage: "speedometer",
                           label: "ライン")
                    FromTo(from: preview.yieldBefore, to: preview.yieldAfter, systemImage: "checkmark.seal.fill",
                           format: percent)
                    if let before = preview.detectionBefore, let after = preview.detectionAfter {
                        FromTo(from: before, to: after, systemImage: "magnifyingglass", format: percent)
                    }
                }
            } else {
                Label("未接続", systemImage: "powerplug")
                    .foregroundStyle(Color.orange)
            }
        }
        .font(.caption.bold())
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .padding(.horizontal, 12)
        .opacity(stale ? 0.5 : 1)
        .transition(.opacity)
    }

    /// 確定の総額：購入は装置代、倉庫・移動は 0 に、計画レールの新設セルの敷設費を足す
    private func placementTotalYen(rails: [RailCell]) -> Double {
        guard let target = buildTarget else { return 0 }
        let cost = store.buildCost(target: target, rails: rails)
        return cost.toolYen + cost.railYen
    }

    /// 配置バー：キャンセル（56×52）、回転（56×52）、自動レールの入切（44×52、line-build U4）、
    /// 間隔 16、確定（残り全幅、高さ 52、prominent。文字は総額）
    private func placementBar(layout: FloorLayout, ghost: GhostStatus, totalYen: Double) -> some View {
        let canConfirm = ghost.error == nil && totalYen <= store.state.cashYen
        return HStack(spacing: 8) {
            barIconButton("xmark", label: Copy.cancel, width: 56, height: 52) {
                cancelGhost()
            }
            barIconButton("rotate.right", label: "回転", width: 56, height: 52) {
                ghostRotation = (ghostRotation + 90) % 360
            }
            // 自動レールの入切（アイコン 1 つ。入の時は塗り。切なら装置だけ置ける＝従来どおり）
            barIconButton("point.topleft.down.to.point.bottomright.curvepath", label: "自動レール",
                          width: 44, height: 52, isSelected: autoRailEnabled) {
                autoRailEnabled.toggle()
            }
            // 確定はこのボタンだけ（β1 実機FB対応）。キャンセルとは 16pt 離す
            Button {
                confirmPlacement(layout: layout)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark")
                    Text(confirmTitle(totalYen: totalYen))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(RoundedRectangle(cornerRadius: 12)
                    .fill(canConfirm ? Color.accentColor : Color.gray.opacity(0.5)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canConfirm)
            .padding(.leading, 8)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .frame(height: Self.dockHeight)
        .background(.ultraThinMaterial)
    }

    /// 確定ボタンの文字（ui-redesign §3.12、line-build U4）：購入は総額（装置＋計画レール）。
    /// 倉庫からは「置く」、移動は「移動」で、計画レールが付く時だけその敷設費（課金前に額が見える。§5.3-1）
    private func confirmTitle(totalYen: Double) -> String {
        switch placement {
        case .purchase:
            return MoneyFormat.yen(totalYen)
        case .stored:
            return totalYen > 0 ? MoneyFormat.yen(totalYen) : "置く"
        case nil:
            return totalYen > 0 ? MoneyFormat.yen(totalYen) : "移動"
        }
    }

    /// バーのアイコンボタン（角丸の地つき。小さい controlSize は使わず、寸法を直接指定する）
    private func barIconButton(_ systemImage: String, label: String, width: CGFloat, height: CGFloat,
                               isSelected: Bool = false, isProminent: Bool = false,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.title3.weight(.semibold))
                .foregroundStyle(isProminent || isSelected ? Color.white : Color.primary)
                .frame(width: width, height: height)
                .background(RoundedRectangle(cornerRadius: 12).fill(
                    isProminent || isSelected ? Color.accentColor : Color(.tertiarySystemFill)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// レールバー（trackDRAG S2 §3.2）：敷く／消す（各 56×44）、↶（44×44）、✕（44×44、下書きがある時だけ）、
    /// ✓（最小 88×44、prominent。下書きが無ければ完了、あれば総額で確定）。説明文は出さない
    private func railBar(layout: FloorLayout) -> some View {
        let draft = railDraftResult(layout: layout, includePending: false)
        let totalYen = railDraftTotalYen(draft)
        let hasDraft = !railDraft.isEmpty
        let canCommit = !draft.cells.isEmpty && totalYen <= store.state.cashYen
        let stackCount = store.buildStack.count
        let canUndo = hasDraft || stackCount > 0
        return HStack(spacing: 8) {
            HStack(spacing: 4) {
                barIconButton("pencil", label: "敷く", width: 56, height: 44, isSelected: railTool == .draw) {
                    railTool = .draw
                }
                barIconButton("eraser", label: "消す", width: 56, height: 44, isSelected: railTool == .erase) {
                    railTool = .erase
                }
            }
            Spacer(minLength: 0)
            // ↶：下書きの最後のストローク → 確定済みのスタックの末尾（§3.3）。下書きが空の時は段数のバッジ
            barIconButton("arrow.uturn.backward", label: hasDraft || stackCount == 0 ? "戻す" : "戻す \(stackCount)",
                          width: 44, height: 44) {
                undoRailStep()
            }
            .overlay(alignment: .topTrailing) {
                if !hasDraft && stackCount > 0 {
                    Text("\(stackCount)")
                        .font(.caption2.bold().monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 16, minHeight: 16)
                        .background(Capsule().fill(Color.accentColor))
                        .offset(x: 4, y: -4)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .disabled(!canUndo)
            .opacity(canUndo ? 1 : 0.4)
            if hasDraft {
                barIconButton("xmark", label: Copy.cancel, width: 44, height: 44) {
                    railDraft = []
                    message = nil
                }
            }
            if hasDraft {
                Button {
                    confirmRailDraft(layout: layout)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark")
                        Text(MoneyFormat.yen(totalYen))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                    .font(.headline)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .frame(minWidth: 88, minHeight: 44)
                    .background(RoundedRectangle(cornerRadius: 12)
                        .fill(canCommit ? Color.accentColor : Color.gray.opacity(0.5)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canCommit)
            } else {
                barIconButton("checkmark", label: Copy.done, width: 88, height: 44, isProminent: true) {
                    store.railMode = false
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .frame(height: Self.dockHeight)
        .background(.ultraThinMaterial)
    }

    /// レールバーの上の 1 行（trackDRAG S2 §3.2）。なぞり中は数字（敷く：下書き全体の「+新設セル数 総額」、
    /// 消す：「−撤去数 +返金」）、それ以外は 失敗の語 → 資金不足 → 敷けない ×n の順に 1 つだけ
    @ViewBuilder
    private func railNotice(layout: FloorLayout) -> some View {
        if !railStroke.isEmpty {
            railPreviewText(layout: layout)
        } else if let message {
            barNotice(message, isError: true)
        } else if !railDraft.isEmpty {
            let draft = railDraftResult(layout: layout, includePending: false)
            if railDraftTotalYen(draft) > store.state.cashYen {
                barNotice(Copy.noCash, isError: true)
            } else if !draft.blocked.isEmpty {
                barNotice("\(Copy.cannotLay) ×\(draft.blocked.count)", isError: true)
            }
        }
    }

    /// なぞり中の数字：敷設中は下書き全体の「+3 600万円」（資金不足は赤）、消去中「−2 +400万円」
    private func railPreviewText(layout: FloorLayout) -> some View {
        let text: String
        var isError = false
        switch railTool {
        case .draw:
            let draft = railDraftResult(layout: layout, includePending: true)
            let cost = railDraftTotalYen(draft)
            text = "+\(draft.newCount) \(MoneyFormat.yen(cost))"
            isError = cost > store.state.cashYen
        case .erase:
            let targets = eraseTargets(layout: layout)
            let refund = Engine.railRefundYen(state: store.state, points: targets)
            text = "−\(targets.count) +\(MoneyFormat.yen(refund))"
        }
        return Text(text)
            .font(.subheadline.bold().monospacedDigit())
            .foregroundStyle(isError ? Color.red : Color.primary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
            .padding(.horizontal, 12)
    }

    // MARK: 描画

    private func drawFloor(_ context: GraphicsContext, size: CGSize, data: FloorDrawData, overlay: FloorEditOverlay,
                           decor: MapDecor, geometry g: FloorGridGeometry, now: Double, simElapsed: Double,
                           showNumbers: Bool, inventoryChips: Double, ctx: MapDrawContext) {
        let bounds = CGRect(origin: .zero, size: size)
        let cs = g.cellSize
        let layout = data.layout
        let parcelSize = FloorLayout.parcelSize

        // 1. 外側（未購入より暗い）
        context.fill(Path(bounds), with: .color(Color(white: 0.16)))

        // 施設帯の地面（区画の外接矩形の北側 3 行。§1.3・付録B 段1）。
        // フロアとの境の縁石（A4）は削除（map-declutter §3.4：地面の色の差で境が分かる）
        let band = Self.facilityBand(layout: layout)
        let bandRect = g.rect(origin: band.origin, width: band.width, depth: Self.facilityBandRows)
        if bandRect.intersects(bounds) {
            context.fill(Path(bandRect.insetBy(dx: 1, dy: 1)),
                         with: .color(Color(red: 0.33, green: 0.40, blue: 0.31)))
        }

        // 2. 区画（map-declutter §3.2：市松は薄く常時、孔のドット（A7）は拡大時だけ、グリッド線（A8）は建設時と拡大時だけ）
        let showsPerfDots = ctx.isCloseup
        let showsGridLines = ctx.isBuilding || ctx.isCloseup
        var gridLines = Path()
        var parcelBorders = Path()
        var cellTints = Path()
        var perfDots = Path()
        for py in 0...FloorLayout.maxParcel {
            for px in 0...FloorLayout.maxParcel {
                let coord = ParcelCoord(x: px, y: py)
                let rect = g.rect(origin: GridPoint(x: px * parcelSize, y: py * parcelSize), width: parcelSize, depth: parcelSize)
                guard rect.intersects(bounds) else { continue }
                if layout.parcels.contains(coord) {
                    context.fill(Path(rect), with: .color(Color(white: 0.95)))
                    // クリーンルーム床（P5環境・第2ゲート）: パネルの市松＋グレーチング孔を手続き描画（アセット0KB）
                    for cy in 0..<parcelSize {
                        for cx in 0..<parcelSize {
                            let cellRect = CGRect(x: rect.minX + CGFloat(cx) * cs, y: rect.minY + CGFloat(cy) * cs,
                                                  width: cs, height: cs)
                            guard cellRect.intersects(bounds) else { continue }
                            if (cx + cy) % 2 == 0 { cellTints.addRect(cellRect) }
                            if showsPerfDots {
                                let d = max(cs * 0.09, 1)
                                perfDots.addRect(CGRect(x: cellRect.midX - d / 2, y: cellRect.maxY - d - cs * 0.08,
                                                        width: d, height: d))
                            }
                        }
                    }
                    if showsGridLines {
                        for i in 1..<parcelSize {
                            let x = rect.minX + CGFloat(i) * cs
                            gridLines.move(to: CGPoint(x: x, y: rect.minY))
                            gridLines.addLine(to: CGPoint(x: x, y: rect.maxY))
                            let y = rect.minY + CGFloat(i) * cs
                            gridLines.move(to: CGPoint(x: rect.minX, y: y))
                            gridLines.addLine(to: CGPoint(x: rect.maxX, y: y))
                        }
                    }
                    parcelBorders.addRect(rect)
                } else {
                    context.fill(Path(rect.insetBy(dx: 1, dy: 1)), with: .color(Color(white: 0.26)))
                }
            }
        }
        // 市松の濃い方は白 0.90 → 0.93（コントラストを下げる。A6）
        context.fill(cellTints, with: .color(Color(white: 0.93)))
        if showsPerfDots {
            context.fill(perfDots, with: .color(Color.gray.opacity(0.35)))
        }
        if showsGridLines {
            context.stroke(gridLines, with: .color(Color.gray.opacity(0.22)), lineWidth: 0.5)
        }
        context.stroke(parcelBorders, with: .color(Color.gray.opacity(0.5)), lineWidth: 1)
        // 売地（A10、map-declutter §3.2）：全景は今の看板（価格つき）、標準・拡大は購入済み区画と接する辺の中点に「売地」の小札。
        // 点線枠はどちらも今のまま。価格と不足額はタップ時のアラートで出る
        for coord in overlay.addableParcels {
            let rect = g.rect(origin: GridPoint(x: coord.x * parcelSize, y: coord.y * parcelSize), width: parcelSize, depth: parcelSize)
            guard rect.intersects(bounds) else { continue }
            if ctx.isOverview {
                drawForSaleSign(context, parcelRect: rect, cost: decor.parcelCostYen, cash: decor.cashYen, cellSize: cs)
            } else {
                drawForSaleTag(context, coord: coord, parcelRect: rect, layout: layout,
                               affordable: decor.cashYen >= decor.parcelCostYen, cellSize: cs)
            }
        }

        // 2.5 「どこなら付くか」（line-build 第2段c）：未開区画で、ゴーストを置くと自動レールの計画が立つセルを
        // 床の高さに薄い緑で塗る（レール・装置・ゴースト・計画レールより下）。1 パスにまとめて 1 回の fill
        if !overlay.attachableCells.isEmpty {
            var attachable = Path()
            for point in overlay.attachableCells {
                let rect = g.rect(origin: point, width: 1, depth: 1)
                guard rect.intersects(bounds) else { continue }
                attachable.addRect(rect)
            }
            context.fill(attachable, with: .color(Color(red: 0.16, green: 0.72, blue: 0.40).opacity(0.16)))
        }

        // 3. レール（熱色の地色 → 土台 → 芯線 → 方向シェブロン）
        // 熱色レール（§3.1）凡例：混雑度＝そのセルに連なる待ち列の長さ。
        //   0〜1 = 地色なし／2〜3 = 黄／4〜5 = 橙／6 以上 = 赤（半透明でレールが透けて見える濃さ）
        // map-declutter §3.4・B1：橙・赤は問題時層としてどのズームでも（従レーンにも）出す。
        // 黄は拡大時と、RailCard 表示中のその対象セルだけ（§3.3）
        var heatYellow = Path()
        var heatOrange = Path()
        var heatRed = Path()
        let railCardCell = ctx.railCardCell
        for rail in data.rails {
            guard let level = data.congestion[rail.point], level >= 2 else { continue }
            let rect = g.rect(origin: rail.point, width: 1, depth: 1)
            guard rect.intersects(bounds) else { continue }
            switch level {
            case 2...3:
                if ctx.isCloseup || railCardCell == rail.point { heatYellow.addRect(rect) }
            case 4...5: heatOrange.addRect(rect)
            default: heatRed.addRect(rect)
            }
        }
        context.fill(heatYellow, with: .color(Color.yellow.opacity(0.35)))
        context.fill(heatOrange, with: .color(Color.orange.opacity(0.42)))
        context.fill(heatRed, with: .color(Color.red.opacity(0.42)))

        // レール本体（B2・B6、map-declutter §3.2）：本線は今の描き方（土台 0.42cs＋芯線＋流れドット）、
        // 本線以外（従レーン）は土台を 0.26cs・白 0.66 に下げ、芯線と流れドットは描かない。
        // シェブロン（B4）はレールモードと拡大時だけ（本線・従レーンとも）
        let showsChevrons = ctx.isRailMode || ctx.isCloseup
        var trackBase = Path()
        var trackCore = Path()
        var sideBase = Path()
        var chevrons = Path()
        let half = cs / 2
        for rail in data.rails {
            let c = g.center(rail.point)
            guard bounds.insetBy(dx: -cs, dy: -cs).contains(c) else { continue }
            let isMain = data.isMainLine(rail.point)
            for arm in rail.arms {
                let d = arm.delta
                let end = CGPoint(x: c.x + CGFloat(d.dx) * half, y: c.y + CGFloat(d.dy) * half)
                if isMain {
                    trackBase.move(to: c)
                    trackBase.addLine(to: end)
                    trackCore.move(to: c)
                    trackCore.addLine(to: end)
                } else {
                    sideBase.move(to: c)
                    sideBase.addLine(to: end)
                }
            }
            if showsChevrons {
                let f = rail.direction.delta
                let fx = CGFloat(f.dx)
                let fy = CGFloat(f.dy)
                let s = cs * 0.2
                chevrons.move(to: CGPoint(x: c.x - fx * s * 0.6 - fy * s, y: c.y - fy * s * 0.6 + fx * s))
                chevrons.addLine(to: CGPoint(x: c.x + fx * s, y: c.y + fy * s))
                chevrons.addLine(to: CGPoint(x: c.x - fx * s * 0.6 + fy * s, y: c.y - fy * s * 0.6 - fx * s))
            }
        }
        context.stroke(sideBase, with: .color(Color(white: 0.66)),
                       style: StrokeStyle(lineWidth: cs * 0.26, lineCap: .round, lineJoin: .round))
        context.stroke(trackBase, with: .color(Color(white: 0.78)),
                       style: StrokeStyle(lineWidth: cs * 0.42, lineCap: .round, lineJoin: .round))
        context.stroke(trackCore, with: .color(Color(white: 0.45)),
                       style: StrokeStyle(lineWidth: cs * 0.12, lineCap: .round, lineJoin: .round))
        if showsChevrons {
            context.stroke(chevrons, with: .color(Color(white: 0.25)),
                           style: StrokeStyle(lineWidth: max(cs * 0.07, 1), lineCap: .round, lineJoin: .round))
        }

        // 進行方向の流れドット（β1 実機FB対応）：出口方向へ流れる光点。map-declutter §3.2・B5 で本線のセルだけにした。
        // 1 パスにまとめて 1 回の fill で描くのでセル数が増えても描画コールは増えない（0.9 秒周期でセル 1 個分を移動）
        var flowDots = Path()
        let flowPhase = now.truncatingRemainder(dividingBy: 0.9) / 0.9 - 0.5
        let dotR = max(cs * 0.085, 1.2)
        for rail in data.rails where data.isMainLine(rail.point) {
            let c = g.center(rail.point)
            guard bounds.insetBy(dx: -cs, dy: -cs).contains(c) else { continue }
            let f = rail.direction.delta
            let p = CGPoint(x: c.x + CGFloat(f.dx) * CGFloat(flowPhase) * cs,
                            y: c.y + CGFloat(f.dy) * CGFloat(flowPhase) * cs)
            flowDots.addEllipse(in: CGRect(x: p.x - dotR, y: p.y - dotR, width: dotR * 2, height: dotR * 2))
        }
        context.fill(flowDots, with: .color(Color.cyan.opacity(0.5)))

        // ポート候補の口（レールモード中だけ。「ここへつなぐ」を示す薄い青。§2.5）
        if !overlay.portCells.isEmpty {
            var mouths = Path()
            let m = cs * 0.34
            for point in overlay.portCells {
                let c = g.center(point)
                guard bounds.insetBy(dx: -cs, dy: -cs).contains(c) else { continue }
                mouths.addRoundedRect(in: CGRect(x: c.x - m / 2, y: c.y - m / 2, width: m, height: m),
                                      cornerSize: CGSize(width: m * 0.3, height: m * 0.3))
            }
            context.fill(mouths, with: .color(Color.blue.opacity(0.28)))
            context.stroke(mouths, with: .color(Color.blue.opacity(0.55)), lineWidth: 1)
        }

        // 4. 固定設備（ストッカー・投入口・出荷口）
        let labelSize = max(cs * 0.42, 8)
        let stockerRect = g.rect(origin: layout.stocker.origin, width: FloorLayout.stockerSize.width,
                                 depth: FloorLayout.stockerSize.depth).insetBy(dx: cs * 0.06, dy: cs * 0.06)
        // ストッカー（P5環境・第2ゲート）: ラック棚＋収納FOUPのスロットで見せる（手続き描画）
        // 外枠・内枠とも直角＋輪郭色の縁（外枠の上端に 1 段のハイライト）
        let rackEdge = max(cs * 0.05, 1)
        drawPixelBox(context, stockerRect, fill: Color(white: 0.30), edge: rackEdge)
        context.fill(Path(CGRect(x: stockerRect.minX + rackEdge, y: stockerRect.minY + rackEdge,
                                 width: stockerRect.width - rackEdge * 2, height: rackEdge)),
                     with: .color(Color(white: 0.40)))
        let rackInner = stockerRect.insetBy(dx: cs * 0.12, dy: cs * 0.12)
        drawPixelBox(context, rackInner, fill: Color(white: 0.45), edge: rackEdge)
        let rackCols = 3, rackRows = 2
        let slotW = rackInner.width / CGFloat(rackCols), slotH = rackInner.height / CGFloat(rackRows)
        var shelf = Path()
        for r in 1..<rackRows {
            shelf.move(to: CGPoint(x: rackInner.minX, y: rackInner.minY + slotH * CGFloat(r)))
            shelf.addLine(to: CGPoint(x: rackInner.maxX, y: rackInner.minY + slotH * CGFloat(r)))
        }
        for c in 1..<rackCols {
            shelf.move(to: CGPoint(x: rackInner.minX + slotW * CGFloat(c), y: rackInner.minY))
            shelf.addLine(to: CGPoint(x: rackInner.minX + slotW * CGFloat(c), y: rackInner.maxY))
        }
        context.stroke(shelf, with: .color(Self.pixelOutline.opacity(0.85)), lineWidth: max(cs * 0.05, 1))
        for i in 0..<min(data.stockerLots, rackCols * rackRows) {
            let slot = CGRect(x: rackInner.minX + slotW * CGFloat(i % rackCols),
                              y: rackInner.minY + slotH * CGFloat(i / rackCols),
                              width: slotW, height: slotH).insetBy(dx: slotW * 0.18, dy: slotH * 0.18)
            // 収納 FOUP はレール上と同じピクセル絵の小型版
            drawFOUP(context, center: CGPoint(x: slot.midX, y: slot.midY), width: slot.width, height: slot.height)
        }
        // 空のときの「ST」（C4）は削除（map-declutter §3.4：ラックの絵で分かる）。
        // ×n バッジ（C5）は StockerCard 表示中だけ（選択時層。数は 123 オーバーレイでも出る）
        if data.stockerLots > 0, ctx.showsStockerCard {
            drawBadge(context, text: "×\(data.stockerLots)", at: CGPoint(x: stockerRect.maxX, y: stockerRect.minY),
                      color: .orange, fontSize: labelSize)
        }
        // 充填メーター（§3.1）：下辺に沿った割合バー。90% 以上で橙、満杯で赤の 1 秒周期点滅。
        // map-declutter §3.4・C6：90% 以上（問題時層）と StockerCard 表示中だけ出す
        let stockerFull = data.stockerCapacity > 0 && data.stockerLots >= data.stockerCapacity
        let stockerFillRatio = data.stockerCapacity > 0
            ? CGFloat(data.stockerLots) / CGFloat(data.stockerCapacity) : 0
        if data.stockerCapacity > 0, stockerFillRatio >= 0.9 || ctx.showsStockerCard {
            let fill = min(stockerFillRatio, 1)
            let barHeight = max(cs * 0.14, 2.5)
            let track = CGRect(x: stockerRect.minX + cs * 0.12, y: stockerRect.maxY - barHeight - cs * 0.03,
                               width: stockerRect.width - cs * 0.24, height: barHeight)
            context.fill(Path(track), with: .color(Color.black.opacity(0.45)))
            let barColor: Color
            if stockerFull {
                barColor = Color.red.opacity(now.truncatingRemainder(dividingBy: 1) < 0.5 ? 1 : 0.35)
            } else if fill >= 0.9 {
                barColor = .orange
            } else {
                barColor = Color(red: 0.35, green: 0.8, blue: 0.45)
            }
            if fill > 0 {
                let bar = CGRect(x: track.minX, y: track.minY, width: track.width * fill, height: track.height)
                context.fill(Path(bar), with: .color(barColor))
            }
        }
        let entryRect = g.rect(origin: layout.entry.origin, width: FloorLayout.entrySize.width,
                               depth: FloorLayout.entrySize.depth).insetBy(dx: cs * 0.06, dy: cs * 0.06)
        // ストッカー満杯の間は投入が止まるので灰色に落とす（§3.1）
        drawPortPlate(context, entryRect, fill: stockerFull ? Color(white: 0.55) : Color.green.opacity(0.75), cellSize: cs)
        // 投入口のプレートのノード名（「28nm」。ui-redesign §3.11）と ×n バッジ（C8・C9）は、
        // 投入口のカード表示中だけ（map-declutter §3.3 選択時層）
        if ctx.showsEntryCard {
            context.draw(Text(decor.nodeName).font(.system(size: labelSize * 0.8, weight: .heavy)).foregroundColor(.white),
                         at: CGPoint(x: entryRect.midX, y: entryRect.midY))
            if data.entryLots > 0 {
                drawBadge(context, text: "×\(data.entryLots)", at: CGPoint(x: entryRect.maxX, y: entryRect.minY),
                          color: .orange, fontSize: labelSize)
            }
        }
        let shippingRect = g.rect(origin: layout.shipping.origin, width: FloorLayout.shippingSize.width,
                                  depth: FloorLayout.shippingSize.depth).insetBy(dx: cs * 0.06, dy: cs * 0.06)
        drawPortPlate(context, shippingRect, fill: Color.blue.opacity(0.7), cellSize: cs)
        // 板の中の「OUT」（C11）は削除（map-declutter §3.4：上の OUT ラベルと重複）

        // 投入口・出荷口の大きな明示（β1 実機FB対応）：日本語ラベルプレートで「どこから入ってどこへ出るか」を示す。
        // 脈動する枠（C12）はミッション中だけ（map-declutter §3.2）
        if ctx.isMission {
            let portPulse = 0.45 + 0.3 * sin(now * 2 * Double.pi / 1.6)
            context.stroke(Path(roundedRect: entryRect.insetBy(dx: -cs * 0.10, dy: -cs * 0.10), cornerRadius: cs * 0.22),
                           with: .color(Color.green.opacity(portPulse)), lineWidth: 2.5)
            context.stroke(Path(roundedRect: shippingRect.insetBy(dx: -cs * 0.10, dy: -cs * 0.10), cornerRadius: cs * 0.22),
                           with: .color(Color.blue.opacity(portPulse)), lineWidth: 2.5)
        }
        let portLabelSize = max(cs * 0.52, 10)
        drawPortLabel(context, text: "IN", above: entryRect,
                      color: Color.green.opacity(0.92), fontSize: portLabelSize)
        drawPortLabel(context, text: "OUT", above: shippingRect,
                      color: Color.blue.opacity(0.92), fontSize: portLabelSize)
        // 出荷口の在庫バー（幅 2 セル。HUD と同じ色規則）と、売れる時の吹き出し（ui-redesign §3.11）。
        // ラベルプレート（drawPortLabel と同じ位置計算）のさらに上に置く。
        // map-declutter §3.4・C14／C15：在庫バーは在庫 90% 以上（問題時層）と ShippingCard 表示中だけ、
        // 吹き出しは在庫 90% 以上かつ売れる（自動販売 OFF）時だけ、上下させずに出す
        let shippingLabelTop = max(shippingRect.minY - portLabelSize * 1.5 - 3, 2)
        let inventoryBarHeight = max(cs * 0.16, 3)
        let inventoryTrack = CGRect(x: shippingRect.midX - cs, y: shippingLabelTop - inventoryBarHeight - cs * 0.12,
                                    width: cs * 2, height: inventoryBarHeight)
        let inventoryNearFull = decor.inventoryRatio >= 0.9
        if inventoryNearFull || ctx.showsShippingCard {
            context.fill(Path(inventoryTrack), with: .color(Color.black.opacity(0.45)))
            if decor.inventoryRatio > 0 {
                let ratio = CGFloat(decor.inventoryRatio)
                let color: Color = ratio >= 1 ? .red : (ratio >= 0.9 ? .orange : Color(red: 0.35, green: 0.65, blue: 1.0))
                context.fill(Path(CGRect(x: inventoryTrack.minX, y: inventoryTrack.minY,
                                         width: inventoryTrack.width * ratio, height: inventoryTrack.height)),
                             with: .color(color))
            }
            context.stroke(Path(inventoryTrack), with: .color(Self.pixelOutline), lineWidth: 1)
        }
        if decor.sellAvailable, inventoryNearFull {
            drawSymbolBubble(context, systemName: "shippingbox.fill",
                             tip: CGPoint(x: inventoryTrack.midX, y: inventoryTrack.minY - cs * 0.08),
                             size: max(cs * 0.5, 10), color: .orange)
        }
        // 投入口の小プレート（§3.1）：満杯なら「停止」、ノード切替中は「→14nm n」＋砂時計（ui-redesign §3.12）。
        // 投入口ラベルプレート（上）と重ならないよう、投入口の下辺に掛けて下へ積む
        var entryNoteY = entryRect.maxY - cs * 0.2
        let noteSize = max(cs * 0.36, 8)
        if stockerFull {
            let plate = drawSmallPlate(context, text: "停止", topCenter: CGPoint(x: entryRect.midX, y: entryNoteY),
                                       color: Color(white: 0.35), fontSize: noteSize)
            entryNoteY = plate.maxY + cs * 0.06
        }
        if let target = data.nodeSwitchTargetName {
            let plate = drawSmallPlate(context, text: "→\(target) \(data.nodeSwitchRemainingWIP)",
                                       topCenter: CGPoint(x: entryRect.midX, y: entryNoteY),
                                       color: Color(red: 0.55, green: 0.35, blue: 0.75), fontSize: noteSize,
                                       leadingInset: noteSize * 1.3)
            drawHourglass(context, center: CGPoint(x: plate.minX + noteSize * 0.75, y: plate.midY), size: noteSize * 1.0)
        }

        // 4.5 施設帯の建物（R1 はアイコンプレート。決定 #15）＋ライブ表示
        if bandRect.intersects(bounds) {
            for (i, kind) in Self.facilityOrder.enumerated() {
                let span = Self.facilitySpan(i, width: band.width)
                let rect = g.rect(origin: GridPoint(x: band.origin.x + span.lowerBound, y: band.origin.y),
                                  width: span.count, depth: Self.facilityBandRows)
                drawFacilityPlate(context, kind: kind, rect: rect, decor: decor, cellSize: cs, now: now, ctx: ctx)
            }
        }

        // 5. 装置
        var toolRects: [UUID: CGRect] = [:]
        for item in data.tools {
            let tool = item.tool
            let footprint = FloorLayout.footprintSize(modelId: tool.modelId, rotation: tool.rotation)
            let rect = g.rect(origin: tool.origin, width: footprint.width, depth: footprint.depth)
                .insetBy(dx: cs * 0.06, dy: cs * 0.06)
            toolRects[tool.id] = rect
            guard rect.intersects(bounds) else { continue }
            let accent = item.process?.accent ?? Color.gray
            if let sprite = EquipmentSprites.meta(modelId: tool.modelId) {
                // P5 スプライト描画（状態ランプとモデル名ラベルは従来どおり後段で描く）
                drawSpriteTool(context, item: item, rect: rect, sprite: sprite, now: now,
                               zoom: cs / FloorGridGeometry.baseCellSize)
            } else {
                let body = Path(roundedRect: rect, cornerRadius: cs * 0.18)
                context.fill(body, with: .color(Color(white: 0.98)))
                context.fill(body, with: .color(accent.opacity(item.isStandby ? 0.06 : 0.16)))
                context.stroke(body, with: .color(accent.opacity(item.isStandby ? 0.35 : 0.85)), lineWidth: 1.5)

                // グリフ（EquipmentPainter の 100×100 座標系を矩形内の正方形へ）
                if let process = item.process {
                    let side = min(rect.width, rect.height) * 0.8
                    var glyph = context
                    glyph.translateBy(x: rect.midX - side / 2, y: rect.midY - side / 2)
                    glyph.scaleBy(x: side / 100, y: side / 100)
                    glyph.opacity = item.isStandby ? 0.3 : 1
                    EquipmentPainter(context: glyph, accent: accent).draw(modelId: tool.modelId, process: process)
                }
            }
            // map-declutter §3.3・§3.4：機種 ID（E4）・緑黄白のランプ（E5）・工程名（E7）は、選んだ装置と拡大時だけ。
            // 機種 ID は 123 オーバーレイ ON でも出す（§3.3 の 123 行）
            let isSelectedTool = ctx.selectedToolId == tool.id
            let showsToolDetail = isSelectedTool || ctx.isCloseup
            if showsToolDetail || ctx.showNumbers {
                context.draw(Text(tool.modelId).font(.system(size: max(cs * 0.34, 7), weight: .bold)).foregroundColor(accent),
                             at: CGPoint(x: rect.minX + cs * 0.12, y: rect.minY + cs * 0.06), anchor: .topLeading)
            }

            // 状態ランプ（右上）。赤（原因装置）と青（完了したが行き先なし）は問題時層として常に出す。
            // 緑・黄・白は選択時と拡大時。灰（待機・未接続）は出さない（待機は絵の不透明度、未接続はプラグで分かる）
            let lampIsProblem = item.lamp == .red || item.lamp == .blue
            if item.lamp != .gray, lampIsProblem || showsToolDetail {
                let r = max(cs * 0.14, 3)
                drawPixelBox(context, CGRect(x: rect.maxX - r * 2 - cs * 0.1, y: rect.minY + cs * 0.1, width: r * 2, height: r * 2),
                             fill: item.lamp, edge: 1)
            }

            // 工程順バッジ（左下。β1 実機FB対応）：装置を選択中は全装置に、ミッション中は常に番号を出す（E6）。
            // 建設中（配置中・レールモード中）も全装置に出す（line-build U4・§4.5：順番は案内級）。
            // 工程名は選んだ装置と拡大時だけ（E7。旧条件 cs ≥ 20 は新しい初期ズームで全装置に出てしまうため置き換えた）
            if let step = item.stepRank, let process = item.process {
                let br = max(cs * 0.30, 6)
                let badgeCenter = CGPoint(x: rect.minX + br + cs * 0.05, y: rect.maxY - br - cs * 0.05)
                let showsBadge = ctx.selectedToolId != nil || ctx.isMission || ctx.isBuilding
                if showsBadge {
                    let badge = Path(ellipseIn: CGRect(x: badgeCenter.x - br, y: badgeCenter.y - br, width: br * 2, height: br * 2))
                    context.fill(badge, with: .color(accent))
                    context.stroke(badge, with: .color(Color.white), lineWidth: 1.2)
                    context.draw(Text("\(step)").font(.system(size: br * 1.02, weight: .heavy)).foregroundColor(.white),
                                 at: badgeCenter)
                }
                if showsToolDetail {
                    // バッジが無い時はバッジの左端の位置から書き始める
                    let nameX = showsBadge ? badgeCenter.x + br + cs * 0.09 : rect.minX + cs * 0.12
                    context.draw(Text(process.shortName).font(.system(size: max(cs * 0.32, 8), weight: .bold))
                                    .foregroundColor(Color(white: 0.22)),
                                 at: CGPoint(x: nameX, y: badgeCenter.y), anchor: .leading)
                }
            }

            // 切断プラグ（§3.1）：未接続の装置の入力側（左辺中央）に 1 秒周期で点滅
            if item.isUnconnected, now.truncatingRemainder(dividingBy: 1) < 0.6 {
                drawUnpluggedPlug(context, at: CGPoint(x: rect.minX, y: rect.midY), size: max(cs * 0.5, 8))
            }
            // 歩留まり異常中は検査装置の上に「！」（§3.4）
            if data.excursionActive, item.process == .inspection {
                drawBadge(context, text: "！", at: CGPoint(x: rect.midX, y: rect.minY - cs * 0.1),
                          color: .red, fontSize: max(cs * 0.45, 9))
            }
        }

        // 6. ボトルネック・選択枠。
        // map-declutter §3.2・E11：律速は赤 2pt の静止枠。脈動（今の 3pt・1.2 秒周期）はミッション中と、律速が替わってから 3 秒だけ。
        // 「律速」看板（E12）は律速の装置を選んだ時・ミッション中・123 オーバーレイ ON の時だけ
        if let id = data.bottleneckToolId, let rect = toolRects[id] {
            let frame = Path(roundedRect: rect.insetBy(dx: -2, dy: -2), cornerRadius: cs * 0.22)
            if ctx.bottleneckPulses(now: now) {
                let pulse = 0.55 + 0.45 * sin(now * 2 * Double.pi / 1.2)
                context.stroke(frame, with: .color(Color.red.opacity(pulse)), lineWidth: 3)
            } else {
                context.stroke(frame, with: .color(Color.red.opacity(0.9)), lineWidth: 2)
            }
            if ctx.selectedToolId == id || ctx.isMission || ctx.showNumbers {
                // 律速看板（§3.1）：上辺中央に赤地の小看板
                drawBadge(context, text: "律速", at: CGPoint(x: rect.midX, y: rect.minY),
                          color: .red, fontSize: max(cs * 0.36, 8))
            }
        }
        // 配置直後フラッシュ（§3.2）：白枠を 0.25 秒周期で 2 回点滅（前半 0.5 秒）
        if let id = overlay.placementFlashToolId, let rect = toolRects[id],
           overlay.placementFlashPhase < 0.5,
           overlay.placementFlashPhase.truncatingRemainder(dividingBy: 0.25) < 0.125 {
            context.stroke(Path(roundedRect: rect.insetBy(dx: -3, dy: -3), cornerRadius: cs * 0.24),
                           with: .color(Color.white), lineWidth: 3)
        }
        if let id = highlightedToolId, let rect = toolRects[id] {
            context.stroke(Path(roundedRect: rect.insetBy(dx: -4, dy: -4), cornerRadius: cs * 0.26),
                           with: .color(Color.cyan), lineWidth: 3)
        }
        // 持ち上げ中の元位置（点線で残す）
        if let id = overlay.liftedToolId, let rect = toolRects[id] {
            context.stroke(Path(roundedRect: rect.insetBy(dx: -1, dy: -1), cornerRadius: cs * 0.2),
                           with: .color(Color.white.opacity(0.9)), style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
        }

        // 6.5 寸断矢印（§3.1）：前工程の出口 → 次工程の入口を赤の点線で結び、中点に ✗
        for link in data.lineBreaks {
            let a = g.center(link.from)
            let b = g.center(link.to)
            var dashed = Path()
            dashed.move(to: a)
            dashed.addLine(to: b)
            context.stroke(dashed, with: .color(Color.red.opacity(0.85)),
                           style: StrokeStyle(lineWidth: max(cs * 0.1, 2), lineCap: .round, dash: [cs * 0.3, cs * 0.22]))
            let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            let r = max(cs * 0.3, 6)
            context.fill(Path(ellipseIn: CGRect(x: mid.x - r, y: mid.y - r, width: r * 2, height: r * 2)),
                         with: .color(Color.white))
            context.stroke(Path(ellipseIn: CGRect(x: mid.x - r, y: mid.y - r, width: r * 2, height: r * 2)),
                           with: .color(Color.red), lineWidth: 1.5)
            context.draw(Text("✗").font(.system(size: r * 1.3, weight: .heavy)).foregroundColor(.red), at: mid)
        }

        // 7. FOUP（レール上 → ポート内。合計 maxDrawnLots まで）
        var budget = Self.maxDrawnLots
        let lotWidth = cs * 0.42
        let lotHeight = cs * 0.34
        let advance = simElapsed * Engine.gameMinutesPerRealSecond / SimCore.railCellGameMin
        for lot in data.railLots {
            guard budget > 0 else { break }
            guard case .rail(let index, let progress) = lot.location, index >= 0, index < lot.path.count else { continue }
            let stopped = progress >= 0.999
            let center: CGPoint
            if let slot = data.queueSlots[lot.id] {
                // 装置前の列のロットは、最終セルに重ねず列の位置（railQueueSlots のセル）に描く（deadlock-fix-plan §5.1）
                center = g.center(slot)
            } else {
                let a = g.center(lot.path[index])
                let b = index + 1 < lot.path.count ? g.center(lot.path[index + 1]) : a
                // 補間は次セルの手前（0.95）まで。停止中は動かさない
                let shown = stopped ? 1 : min(progress + advance, max(progress, 0.95))
                let t = CGFloat(min(max(shown, 0), 1))
                center = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
            }
            guard bounds.insetBy(dx: -cs, dy: -cs).contains(center) else { continue }
            budget -= 1
            drawFOUP(context, center: center, width: lotWidth, height: lotHeight)
            // 品質帯（§3.3）：本体中央に横線。map-declutter §3.4・F2：赤帯（不良の所在）は常に、緑帯は追跡中の FOUP だけ
            let isTracked = lot.id == data.trackedLotId
            if let band = data.lotBands[lot.id], band == .red || (band == .green && isTracked) {
                var stripe = Path()
                stripe.move(to: CGPoint(x: center.x - lotWidth / 2 + 1, y: center.y))
                stripe.addLine(to: CGPoint(x: center.x + lotWidth / 2 - 1, y: center.y))
                context.stroke(stripe, with: .color(band == .red ? Color.red : Color.green),
                               lineWidth: max(lotHeight * 0.22, 1.5))
            }
            // 追跡中の FOUP は黄色い輪郭（§4.5）
            if isTracked {
                let ring = CGRect(x: center.x - lotWidth * 0.85, y: center.y - lotHeight * 0.95,
                                  width: lotWidth * 1.7, height: lotHeight * 1.9)
                context.stroke(Path(ellipseIn: ring), with: .color(Color.yellow), lineWidth: 2)
            }
            // 停止 FOUP の砂時計（F4、map-declutter §3.3）：追跡中の FOUP、選んだ装置を行き先にしている FOUP、拡大時だけ
            let waitsForSelected = ctx.selectedToolId != nil && lot.destinationToolId == ctx.selectedToolId
            if stopped, isTracked || waitsForSelected || ctx.isCloseup {
                drawHourglass(context, center: CGPoint(x: center.x, y: center.y - cs * 0.42), size: max(cs * 0.36, 7))
            }
        }
        let portSide = cs * 0.24
        for item in data.tools where item.portLots > 0 {
            guard budget > 0, let rect = toolRects[item.tool.id], rect.intersects(bounds) else { continue }
            for k in 0..<item.portLots {
                guard budget > 0 else { break }
                let x = rect.minX + cs * 0.1 + CGFloat(k) * (portSide + 2)
                guard x + portSide <= rect.maxX else { break }
                budget -= 1
                let square = CGRect(x: x, y: rect.maxY - portSide - cs * 0.08, width: portSide, height: portSide)
                drawFOUP(context, center: CGPoint(x: square.midX, y: square.midY), width: portSide, height: portSide)
            }
        }

        // 7.5 123 オーバーレイ（§3.5）：数値ラベル（白文字＋暗い下地）
        if showNumbers {
            let numberSize = max(cs * 0.3, 7)
            for item in data.tools {
                guard let rect = toolRects[item.tool.id], rect.intersects(bounds) else { continue }
                drawNumberLabel(context, text: "\(item.busyPercent)%｜待\(item.waitingLots)",
                                at: CGPoint(x: rect.maxX, y: rect.minY), anchor: .topTrailing, fontSize: numberSize)
            }
            drawNumberLabel(context, text: "\(data.stockerLots)/\(data.stockerCapacity)",
                            at: CGPoint(x: stockerRect.midX, y: stockerRect.midY), anchor: .center, fontSize: numberSize)
            drawNumberLabel(context, text: "WIP \(data.wipCount)/\(data.wipCap)",
                            at: CGPoint(x: entryRect.midX, y: entryRect.midY), anchor: .center, fontSize: numberSize)
            drawNumberLabel(context, text: "在庫 \(Int(inventoryChips))",
                            at: CGPoint(x: shippingRect.midX, y: shippingRect.midY), anchor: .center, fontSize: numberSize)
        }

        // 8. 編集プレビュー
        if let origin = overlay.ghostOrigin {
            let rect = g.rect(origin: origin, width: overlay.ghostSize.width, depth: overlay.ghostSize.depth)
            let color = overlay.ghostValid ? Color.green : Color.red
            let path = Path(roundedRect: rect.insetBy(dx: 1, dy: 1), cornerRadius: cs * 0.18)
            context.fill(path, with: .color(color.opacity(0.35)))
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
            // 配置中はゴーストにも工程順の番号（line-build U4）。装置の工程順バッジと同じ形・位置
            if let step = overlay.ghostStepRank, let process = overlay.ghostProcess {
                let br = max(cs * 0.30, 6)
                let badgeCenter = CGPoint(x: rect.minX + br + cs * 0.11, y: rect.maxY - br - cs * 0.11)
                let badge = Path(ellipseIn: CGRect(x: badgeCenter.x - br, y: badgeCenter.y - br, width: br * 2, height: br * 2))
                context.fill(badge, with: .color(process.accent))
                context.stroke(badge, with: .color(Color.white), lineWidth: 1.2)
                context.draw(Text("\(step)").font(.system(size: br * 1.02, weight: .heavy)).foregroundColor(.white),
                             at: badgeCenter)
            }
            // 計画レール込みでもつながらないゴーストは、装置と同じ切断プラグを左辺中央に点滅（§4.5）
            if overlay.ghostUnconnected, now.truncatingRemainder(dividingBy: 1) < 0.6 {
                drawUnpluggedPlug(context, at: CGPoint(x: rect.minX, y: rect.midY), size: max(cs * 0.5, 8))
            }
        }
        for point in overlay.strokeCells {
            let rect = g.rect(origin: point, width: 1, depth: 1).insetBy(dx: 1, dy: 1)
            context.fill(Path(rect), with: .color(Color.blue.opacity(0.3)))
        }
        // 背骨の戻り側の計画セル（第2段c）：本線側（青 0.3・セルいっぱい）より細く・灰色寄りに・薄く
        if !overlay.plannedReturnCells.isEmpty {
            var returnPlan = Path()
            let inset = max(cs * 0.22, 1)
            for point in overlay.plannedReturnCells {
                returnPlan.addRect(g.rect(origin: point, width: 1, depth: 1).insetBy(dx: inset, dy: inset))
            }
            context.fill(returnPlan, with: .color(Color(red: 0.38, green: 0.44, blue: 0.56).opacity(0.2)))
        }
        for point in overlay.blockedCells {
            let rect = g.rect(origin: point, width: 1, depth: 1).insetBy(dx: 1, dy: 1)
            context.fill(Path(rect), with: .color(Color.red.opacity(0.35)))
        }
        for point in overlay.eraseCells {
            let rect = g.rect(origin: point, width: 1, depth: 1).insetBy(dx: 1, dy: 1)
            context.fill(Path(rect), with: .color(Color.red.opacity(0.35)))
            context.stroke(Path(rect), with: .color(Color.red), lineWidth: 1.5)
        }
        // つなぐドラッグ（trackDRAG S1 §2.1・§2.3）：計画レールを判定の色で、終点の強調と札、ゴム紐、つまみ
        if !overlay.connectCells.isEmpty || overlay.connectEndRect != nil || overlay.connectKnob != nil
            || !overlay.unconnectedKnobs.isEmpty {
            drawConnectOverlay(context, overlay: overlay, geometry: g)
        }

        // 9. デッドロック ビネット（§3.1）：画面外周の赤い内側ストロークを 1.5 秒周期で脈動
        if data.isDeadlocked {
            let pulse = 0.35 + 0.3 * sin(now * 2 * Double.pi / 1.5)
            for (width, alpha) in [(CGFloat(36), 0.25), (CGFloat(18), 0.5), (CGFloat(6), 0.9)] {
                context.stroke(Path(bounds.insetBy(dx: width / 2, dy: width / 2)),
                               with: .color(Color.red.opacity(pulse * alpha)), lineWidth: width)
            }
        }
    }

    /// つなぐドラッグの描画（trackDRAG S1）。計画レールは今の計画レールと同じセルいっぱいの塗りで、色だけ判定で変える
    private func drawConnectOverlay(_ context: GraphicsContext, overlay: FloorEditOverlay, geometry g: FloorGridGeometry) {
        let cs = g.cellSize
        if !overlay.connectCells.isEmpty {
            let color = Self.connectColor(overlay.connectTone)
            let opacity = overlay.connectStale ? 0.15 : (overlay.connectTone == .ok ? 0.3 : 0.4)
            var cells = Path()
            for point in overlay.connectCells {
                cells.addRect(g.rect(origin: point, width: 1, depth: 1).insetBy(dx: 1, dy: 1))
            }
            context.fill(cells, with: .color(color.opacity(opacity)))
        }
        if let end = overlay.connectEndRect {
            let rect = g.rect(origin: end.origin, width: end.width, depth: end.depth).insetBy(dx: -2, dy: -2)
            let color = overlay.connectEndTone.map { Self.connectColor($0) } ?? Color.accentColor
            context.stroke(Path(roundedRect: rect, cornerRadius: cs * 0.2), with: .color(color), lineWidth: 2.5)
            if let tag = overlay.connectTag {
                drawConnectTag(context, tag: tag, anchor: CGPoint(x: rect.maxX, y: rect.minY), cellSize: cs)
            }
        }
        if let from = overlay.connectRubberFrom, let to = overlay.connectRubberTo {
            var line = Path()
            line.move(to: g.point(unit: from))
            line.addLine(to: g.point(unit: to))
            context.stroke(line, with: .color(Color.accentColor),
                           style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [6, 4]))
        }
        // 未接続の装置のつまみ（シボ条件(2)）も選択時のつまみと同じ見た目（操作が同じなので描き分けない）
        for knob in overlay.unconnectedKnobs {
            drawConnectKnob(context, at: g.point(unit: knob))
        }
        if let knob = overlay.connectKnob {
            drawConnectKnob(context, at: g.point(unit: knob))
        }
    }

    /// つまみ 1 個（画面座標の中心）：強調色の丸に白い縁と link のアイコン
    private func drawConnectKnob(_ context: GraphicsContext, at center: CGPoint) {
        let r = Self.connectKnobDiameter / 2
        let circle = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
        context.fill(circle, with: .color(Color.accentColor))
        context.stroke(circle, with: .color(Color.white), lineWidth: 1.5)
        context.draw(Text(Image(systemName: "link")).font(.system(size: r, weight: .bold)).foregroundColor(.white),
                     at: center)
    }

    /// 終点の脇の札：判定の色のカプセルに、アイコンと短い文字（総額・工程順・既存の語）
    private func drawConnectTag(_ context: GraphicsContext, tag: ConnectTag, anchor: CGPoint, cellSize cs: CGFloat) {
        var text = Text("")
        if let icon = tag.systemImage {
            text = text + Text(Image(systemName: icon))
        }
        if let label = tag.text {
            text = text + Text(tag.systemImage == nil ? label : " " + label)
        }
        let textColor: Color = tag.tone == .note ? .black : .white
        let resolved = context.resolve(text.font(.system(size: max(cs * 0.42, 10), weight: .bold))
            .foregroundColor(textColor))
        let size = resolved.measure(in: CGSize(width: 400, height: 200))
        let pad: CGFloat = 5
        let rect = CGRect(x: anchor.x - size.width / 2 - pad, y: anchor.y - size.height - pad * 2 - 2,
                          width: size.width + pad * 2, height: size.height + pad * 2)
        context.fill(Path(roundedRect: rect, cornerRadius: rect.height / 2),
                     with: .color(Self.connectColor(tag.tone).opacity(0.92)))
        context.draw(resolved, at: CGPoint(x: rect.midX, y: rect.midY))
    }

    /// FOUP（暫定：ベージュの小矩形）
    /// P5 スプライト描画（design/redesign-1.0.md §5）
    /// 本体はフットプリント矩形に下端アンカーで重ね、上方向にオーバードローする。
    /// 可動部（プラテン）は processing（ランプ緑）のときだけ、正円テクスチャを
    /// 楕円に潰してから回す。輪郭のシルエットは回転不変で、表面の模様だけが回る。
    /// ズーム 0.5 未満では LOD として回転を止める（§5.2）。
    private func drawSpriteTool(_ context: GraphicsContext, item: FloorDrawData.ToolItem, rect: CGRect,
                                sprite: EquipmentSpriteMeta, now: Double, zoom: CGFloat) {
        let front = sprite.orientations.front
        let body = front.body
        let aspect = CGFloat(body.pixelSize.height) / CGFloat(body.pixelSize.width)
        let drawW = rect.width * CGFloat(body.drawScale)
        let drawRect = CGRect(x: rect.midX - drawW / 2, y: rect.maxY - drawW * aspect,
                              width: drawW, height: drawW * aspect)
        var base = context
        base.opacity = item.isStandby ? 0.35 : 1
        base.draw(base.resolve(Image(body.image)), in: drawRect)

        guard zoom >= 0.5, item.lamp == .green, let layer = front.layers.first else { return }
        let anim = layer.animation
        guard anim.type == "rotate", anim.activeWhen == "processing" else { return }
        let r = layer.rectInBody
        let platen = CGRect(x: drawRect.minX + CGFloat(r.x) * drawRect.width,
                            y: drawRect.minY + CGFloat(r.y) * drawRect.height,
                            width: CGFloat(r.width) * drawRect.width,
                            height: CGFloat(r.height) * drawRect.height)
        var spin = context
        spin.translateBy(x: platen.midX, y: platen.midY)
        spin.scaleBy(x: 1, y: CGFloat(anim.squashY))
        spin.rotate(by: .radians(-now * 2 * Double.pi / anim.periodSec))
        let half = platen.width / 2
        spin.draw(spin.resolve(Image(layer.image)),
                  in: CGRect(x: -half, y: -half, width: platen.width, height: platen.width))
    }

    /// 環境ドット絵の輪郭色（装置スプライトの #222636 相当）
    private static let pixelOutline = Color(red: 0.13, green: 0.15, blue: 0.21)

    /// 角を 1 段（notch 分）欠いた矩形の外形（ピクセル絵の角落とし。階段状の 1 本の多角形）
    private static func notchedRect(_ r: CGRect, notch n: CGFloat) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: r.minX + n, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX - n, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX - n, y: r.minY + n))
        path.addLine(to: CGPoint(x: r.maxX, y: r.minY + n))
        path.addLine(to: CGPoint(x: r.maxX, y: r.maxY - n))
        path.addLine(to: CGPoint(x: r.maxX - n, y: r.maxY - n))
        path.addLine(to: CGPoint(x: r.maxX - n, y: r.maxY))
        path.addLine(to: CGPoint(x: r.minX + n, y: r.maxY))
        path.addLine(to: CGPoint(x: r.minX + n, y: r.maxY - n))
        path.addLine(to: CGPoint(x: r.minX, y: r.maxY - n))
        path.addLine(to: CGPoint(x: r.minX, y: r.minY + n))
        path.addLine(to: CGPoint(x: r.minX + n, y: r.minY + n))
        path.closeSubpath()
        return path
    }

    /// ピクセル調の箱：輪郭色の縁（太さ edge、角丸なし）＋内側の塗り。notched なら角を edge 分欠いた階段状シルエット。
    /// 縁は外形と内側の差（偶奇塗り）で描くので、半透明の塗りでも輪郭色と混ざらない
    private func drawPixelBox(_ context: GraphicsContext, _ rect: CGRect, fill: Color, edge: CGFloat,
                              notched: Bool = false) {
        let inner = rect.insetBy(dx: edge, dy: edge)
        guard inner.width > 0, inner.height > 0 else {
            context.fill(Path(rect), with: .color(Self.pixelOutline))
            return
        }
        var ring = notched ? Self.notchedRect(rect, notch: edge) : Path(rect)
        ring.addRect(inner)
        context.fill(ring, with: .color(Self.pixelOutline), style: FillStyle(eoFill: true))
        context.fill(Path(inner), with: .color(fill))
    }

    /// 投入口・出荷口のプレート（直角＋輪郭色の縁＋内側の白線）
    private func drawPortPlate(_ context: GraphicsContext, _ rect: CGRect, fill: Color, cellSize cs: CGFloat) {
        let edge = max(cs * 0.06, 1)
        drawPixelBox(context, rect, fill: fill, edge: edge)
        context.stroke(Path(rect.insetBy(dx: edge * 2.5, dy: edge * 2.5)),
                       with: .color(Color.white.opacity(0.6)), lineWidth: max(cs * 0.04, 1))
    }

    /// FOUP のピクセル絵（矩形の接地影＋角を 1 段欠いた本体＋蓋の継ぎ目・窓帯・取っ手。すべて矩形の合成）
    private func drawFOUP(_ context: GraphicsContext, center: CGPoint, width: CGFloat, height: CGFloat) {
        let rect = CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
        // ドット 1 個分（輪郭の太さ＝角の欠け）
        let px = max(min(width, height) / 8, 0.75)
        // 接地影（P5環境・第2ゲート）：本体の下端から右下へ落ちる矩形
        context.fill(Path(CGRect(x: rect.minX + px, y: rect.maxY - px, width: width, height: px * 1.5)),
                     with: .color(Color.black.opacity(0.18)))
        // 本体（FOUP ベージュ）
        drawPixelBox(context, rect, fill: Color(red: 0.93, green: 0.86, blue: 0.70), edge: px, notched: true)
        let inner = rect.insetBy(dx: px, dy: px)
        let seamY = rect.minY + height * 0.28
        // 蓋は 1 段明るく、下端は 1 段暗く
        if seamY > inner.minY {
            context.fill(Path(CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: seamY - inner.minY)),
                         with: .color(Color(red: 0.98, green: 0.94, blue: 0.82)))
        }
        context.fill(Path(CGRect(x: inner.minX, y: inner.maxY - px, width: inner.width, height: px)),
                     with: .color(Color(red: 0.80, green: 0.71, blue: 0.54)))
        // 蓋の継ぎ目
        context.fill(Path(CGRect(x: inner.minX, y: seamY, width: inner.width, height: px)),
                     with: .color(Self.pixelOutline.opacity(0.6)))
        // 前面の窓帯（左上に 1 ドットの映り込み）
        let win = CGRect(x: rect.minX + width * 0.18, y: rect.minY + height * 0.45,
                         width: width * 0.64, height: height * 0.3)
        context.fill(Path(win), with: .color(Color(red: 0.36, green: 0.40, blue: 0.48)))
        context.fill(Path(CGRect(x: win.minX, y: win.minY, width: win.width * 0.3, height: min(px, win.height / 2))),
                     with: .color(Color.white.opacity(0.45)))
        // 上部の取っ手
        context.fill(Path(CGRect(x: center.x - width * 0.14, y: rect.minY - px, width: width * 0.28, height: px)),
                     with: .color(Self.pixelOutline))
    }

    /// 投入口／出荷口の大きなラベルプレート（施設の上に、三角のポインタつきで描く。β1 実機FB対応）
    private func drawPortLabel(_ context: GraphicsContext, text: String, above rect: CGRect, color: Color, fontSize: CGFloat) {
        // 幅の見積もり：全角は fontSize 相当、半角（ASCII）は 0.55 倍
        var width: CGFloat = fontSize * 0.9
        for ch in text {
            width += ch.isASCII ? fontSize * 0.55 : fontSize
        }
        let height = fontSize * 1.5
        let plate = CGRect(x: rect.midX - width / 2, y: max(rect.minY - height - 3, 2), width: width, height: height)
        // 角を 1 段欠いた矩形＋輪郭色の縁
        drawPixelBox(context, plate, fill: color, edge: max(fontSize * 0.12, 1.2), notched: true)
        context.draw(Text(text).font(.system(size: fontSize, weight: .heavy)).foregroundColor(.white),
                     at: CGPoint(x: plate.midX, y: plate.midY))
        // 施設へつなぐ小さな三角ポインタ
        var tri = Path()
        tri.move(to: CGPoint(x: rect.midX - fontSize * 0.28, y: plate.maxY))
        tri.addLine(to: CGPoint(x: rect.midX + fontSize * 0.28, y: plate.maxY))
        tri.addLine(to: CGPoint(x: rect.midX, y: min(rect.minY, plate.maxY + fontSize * 0.4)))
        tri.closeSubpath()
        context.fill(tri, with: .color(color))
    }

    /// 右上に重ねる数字バッジ
    private func drawBadge(_ context: GraphicsContext, text: String, at point: CGPoint, color: Color, fontSize: CGFloat) {
        let width = fontSize * (0.7 * CGFloat(text.count) + 0.8)
        let height = fontSize * 1.4
        let rect = CGRect(x: point.x - width / 2, y: point.y - height / 2, width: width, height: height)
        let path = Path(roundedRect: rect, cornerRadius: height * 0.15)
        context.fill(path, with: .color(color))
        context.stroke(path, with: .color(Self.pixelOutline), lineWidth: 1)
        context.draw(Text(text).font(.system(size: fontSize, weight: .bold)).foregroundColor(.white),
                     at: CGPoint(x: rect.midX, y: rect.midY))
    }

    /// 文字列の幅の見積もり（全角は fontSize 相当、半角（ASCII）は 0.55 倍。drawPortLabel と同じ）
    private static func estimatedTextWidth(_ text: String, fontSize: CGFloat) -> CGFloat {
        text.reduce(0) { $0 + ($1.isASCII ? fontSize * 0.55 : fontSize) }
    }

    /// 投入口の下に積む小プレート（「投入停止」「排出中 → …」）。描いた矩形を返す
    @discardableResult
    private func drawSmallPlate(_ context: GraphicsContext, text: String, topCenter: CGPoint, color: Color,
                                fontSize: CGFloat, leadingInset: CGFloat = 0) -> CGRect {
        let width = Self.estimatedTextWidth(text, fontSize: fontSize) + fontSize * 0.9 + leadingInset
        let height = fontSize * 1.45
        let plate = CGRect(x: topCenter.x - width / 2, y: topCenter.y, width: width, height: height)
        let path = Path(roundedRect: plate, cornerRadius: height * 0.15)
        context.fill(path, with: .color(color.opacity(0.92)))
        context.stroke(path, with: .color(Self.pixelOutline), lineWidth: 1)
        context.stroke(Path(plate.insetBy(dx: 1.5, dy: 1.5)), with: .color(Color.white.opacity(0.5)), lineWidth: 0.8)
        context.draw(Text(text).font(.system(size: fontSize, weight: .bold)).foregroundColor(.white),
                     at: CGPoint(x: plate.midX + leadingInset / 2, y: plate.midY))
        return plate
    }

    /// 砂時計のピクセル絵（上下の受け皿＋砂の入った上下のガラス＋くびれ。小さな矩形の組み合わせ）
    private func drawHourglass(_ context: GraphicsContext, center: CGPoint, size: CGFloat) {
        let u = size / 8  // 8×8 ドットの格子
        let ox = center.x - size / 2
        let oy = center.y - size / 2
        func dot(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
            CGRect(x: ox + x * u, y: oy + y * u, width: w * u, height: h * u)
        }
        var frame = Path()
        frame.addRect(dot(0, 0, 8, 1))    // 上の受け皿
        frame.addRect(dot(0, 7, 8, 1))    // 下の受け皿
        var glass = Path()
        glass.addRect(dot(1, 1, 6, 1))    // 上のガラス（広 → 狭）
        glass.addRect(dot(2, 2, 4, 1))
        glass.addRect(dot(3, 3, 2, 1))    // くびれ
        glass.addRect(dot(3, 4, 2, 1))
        glass.addRect(dot(2, 5, 4, 1))    // 下のガラス（狭 → 広）
        glass.addRect(dot(1, 6, 6, 1))
        var sand = Path()
        sand.addRect(dot(2, 1, 4, 1))     // 上に残る砂
        sand.addRect(dot(3, 2, 2, 1))
        sand.addRect(dot(3.5, 3, 1, 2))   // くびれを落ちる砂
        sand.addRect(dot(2, 6, 4, 1))     // 下に積もった砂
        context.fill(glass, with: .color(Color(red: 0.85, green: 0.93, blue: 1.0)))
        context.fill(sand, with: .color(Color(red: 0.95, green: 0.72, blue: 0.25)))
        context.fill(frame, with: .color(Color(red: 0.45, green: 0.28, blue: 0.12)))
    }

    /// 切断プラグのピクセル絵（差込口の箱＋2本の刃。tip＝刃先を置く点）。左辺から外へ突き出す
    private func drawUnpluggedPlug(_ context: GraphicsContext, at tip: CGPoint, size: CGFloat) {
        let u = size / 6
        let body = CGRect(x: tip.x - size, y: tip.y - u * 2, width: u * 3.5, height: u * 4)
        var blades = Path()
        blades.addRect(CGRect(x: body.maxX, y: tip.y - u * 1.4, width: u * 2.2, height: u * 0.8))
        blades.addRect(CGRect(x: body.maxX, y: tip.y + u * 0.6, width: u * 2.2, height: u * 0.8))
        var cord = Path()
        cord.addRect(CGRect(x: body.minX - u * 1.5, y: tip.y - u * 0.4, width: u * 1.5, height: u * 0.8))
        context.fill(blades, with: .color(Color(white: 0.75)))
        context.fill(cord, with: .color(Color(white: 0.2)))
        context.fill(Path(body), with: .color(Color.red))
        context.stroke(Path(body), with: .color(Color.white), lineWidth: 1)
    }

    /// 123 オーバーレイの数値ラベル（白文字＋暗い下地）
    private func drawNumberLabel(_ context: GraphicsContext, text: String, at point: CGPoint, anchor: UnitPoint,
                                 fontSize: CGFloat) {
        let width = Self.estimatedTextWidth(text, fontSize: fontSize) + fontSize * 0.6
        let height = fontSize * 1.35
        let rect = CGRect(x: point.x - width * anchor.x, y: point.y - height * anchor.y, width: width, height: height)
        let path = Path(roundedRect: rect, cornerRadius: height * 0.15)
        context.fill(path, with: .color(Color.black.opacity(0.68)))
        context.stroke(path, with: .color(Self.pixelOutline), lineWidth: 1)
        context.draw(Text(text).font(.system(size: fontSize, weight: .semibold).monospacedDigit()).foregroundColor(.white),
                     at: CGPoint(x: rect.midX, y: rect.midY))
    }

    /// 売地看板（板＋支柱＋価格。資金不足なら灰色で不足額も出す）。区画の枠は控えめな点線
    private func drawForSaleSign(_ context: GraphicsContext, parcelRect rect: CGRect, cost: Double, cash: Double,
                                 cellSize cs: CGFloat) {
        let affordable = cash >= cost
        context.stroke(Path(roundedRect: rect.insetBy(dx: 3, dy: 3), cornerRadius: cs * 0.3),
                       with: .color(Color.white.opacity(affordable ? 0.28 : 0.12)),
                       style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
        let w = min(rect.width * 0.72, max(cs * 4.2, 64))
        let h = w * (affordable ? 0.5 : 0.62)
        let board = CGRect(x: rect.midX - w / 2, y: rect.midY - h * 0.75, width: w, height: h)
        // 支柱（輪郭色の縁つきの矩形）
        let postWidth = max(w * 0.05, 3)
        for fx: CGFloat in [0.28, 0.72] {
            let x = board.minX + w * fx
            drawPixelBox(context, CGRect(x: x - postWidth / 2, y: board.maxY - 1, width: postWidth, height: h * 0.45 + 1),
                         fill: Color(white: 0.55), edge: 1)
        }
        // 看板（直角＋輪郭色の縁。内側に旧来の縁色で 1 本の線）
        let edge = max(w * 0.03, 1.2)
        drawPixelBox(context, board, fill: affordable ? Color(red: 0.99, green: 0.86, blue: 0.36) : Color(white: 0.6),
                     edge: edge)
        context.stroke(Path(board.insetBy(dx: edge * 2, dy: edge * 2)),
                       with: .color(affordable ? Color(red: 0.6, green: 0.42, blue: 0.1) : Color(white: 0.4)),
                       lineWidth: 1)
        let ink = affordable ? Color(red: 0.35, green: 0.2, blue: 0.0) : Color(white: 0.22)
        if affordable {
            context.draw(Text(Copy.forSale).font(.system(size: h * 0.34, weight: .heavy)).foregroundColor(ink),
                         at: CGPoint(x: board.midX, y: board.minY + h * 0.36))
            context.draw(Text(MoneyFormat.yen(cost)).font(.system(size: h * 0.22, weight: .bold)).foregroundColor(ink),
                         at: CGPoint(x: board.midX, y: board.minY + h * 0.74))
        } else {
            context.draw(Text(Copy.forSale).font(.system(size: h * 0.27, weight: .heavy)).foregroundColor(ink),
                         at: CGPoint(x: board.midX, y: board.minY + h * 0.26))
            context.draw(Text(MoneyFormat.yen(cost)).font(.system(size: h * 0.17, weight: .bold)).foregroundColor(ink),
                         at: CGPoint(x: board.midX, y: board.minY + h * 0.55))
            context.draw(Text("あと\(MoneyFormat.yen(cost - cash))").font(.system(size: h * 0.15, weight: .bold))
                            .foregroundColor(Color(red: 0.55, green: 0.1, blue: 0.1)),
                         at: CGPoint(x: board.midX, y: board.minY + h * 0.80))
        }
    }

    /// 売地の小札（map-declutter §3.2・A10。標準・拡大の時）：購入済み区画と接する辺の中点に、「売地」だけの小さな札を
    /// 未購入区画の内側へ寄せて出す。字は max(cs×0.42, 9)pt、資金が足りれば黄、足りなければ灰。区画の点線枠は看板と同じ。
    /// 接する辺が複数ある時は 北 → 西 → 東 → 南 の順で最初の 1 辺に付ける（1 区画に 1 枚）
    private func drawForSaleTag(_ context: GraphicsContext, coord: ParcelCoord, parcelRect rect: CGRect,
                                layout: FloorLayout, affordable: Bool, cellSize cs: CGFloat) {
        context.stroke(Path(roundedRect: rect.insetBy(dx: 3, dy: 3), cornerRadius: cs * 0.3),
                       with: .color(Color.white.opacity(affordable ? 0.28 : 0.12)),
                       style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
        let fontSize = max(cs * 0.42, 9)
        let width = Self.estimatedTextWidth(Copy.forSale, fontSize: fontSize) + fontSize * 0.9
        let height = fontSize * 1.5
        let inset: CGFloat = 4
        let center: CGPoint
        if layout.parcels.contains(ParcelCoord(x: coord.x, y: coord.y - 1)) {
            center = CGPoint(x: rect.midX, y: rect.minY + inset + height / 2)
        } else if layout.parcels.contains(ParcelCoord(x: coord.x - 1, y: coord.y)) {
            center = CGPoint(x: rect.minX + inset + width / 2, y: rect.midY)
        } else if layout.parcels.contains(ParcelCoord(x: coord.x + 1, y: coord.y)) {
            center = CGPoint(x: rect.maxX - inset - width / 2, y: rect.midY)
        } else {
            center = CGPoint(x: rect.midX, y: rect.maxY - inset - height / 2)
        }
        let tag = CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
        drawPixelBox(context, tag, fill: affordable ? Color(red: 0.99, green: 0.86, blue: 0.36) : Color(white: 0.6),
                     edge: max(fontSize * 0.12, 1.2), notched: true)
        let ink = affordable ? Color(red: 0.35, green: 0.2, blue: 0.0) : Color(white: 0.22)
        context.draw(Text(Copy.forSale).font(.system(size: fontSize, weight: .heavy)).foregroundColor(ink),
                     at: CGPoint(x: tag.midX, y: tag.midY))
    }

    private static func facilityStyle(_ kind: FacilityKind) -> (name: String, color: Color) {
        switch kind {
        case .office:
            return ("事務所", Color(red: 0.25, green: 0.45, blue: 0.70))
        case .research:
            return ("研究棟", Color(red: 0.48, green: 0.36, blue: 0.70))
        case .library:
            return ("資料室", Color(red: 0.62, green: 0.42, blue: 0.24))
        }
    }

    /// 施設帯の建物 1 棟（矩形合成のピクセル絵の建物＋名前）とライブ表示（￥吹き出し・煙・！・未読数）。
    /// 判別点：事務所＝窓格子のビル、研究棟＝煙突＋ガラスドーム、資料室＝本を積んだ屋根＋縦帯
    private func drawFacilityPlate(_ context: GraphicsContext, kind: FacilityKind, rect: CGRect, decor: MapDecor,
                                   cellSize cs: CGFloat, now: Double, ctx: MapDrawContext) {
        let plate = rect.insetBy(dx: cs * 0.3, dy: cs * 0.3)
        guard plate.width > 0, plate.height > 0 else { return }
        let style = Self.facilityStyle(kind)
        let outline = Self.pixelOutline
        // ドット 1 個分。建物の各部はこの格子に揃える
        let u = cs / 12
        let bodyLight = Color(red: 0.95, green: 0.96, blue: 0.98)
        let bodyMid = Color(red: 0.82, green: 0.85, blue: 0.90)
        let bodyDark = Color(red: 0.65, green: 0.70, blue: 0.78)
        let glass = Color(red: 0.62, green: 0.80, blue: 0.95)
        let door = Color(red: 0.30, green: 0.34, blue: 0.44)
        func snapX(_ f: CGFloat) -> CGFloat { plate.minX + (plate.width * f / u).rounded() * u }
        func snapY(_ f: CGFloat) -> CGFloat { plate.minY + (plate.height * f / u).rounded() * u }
        // 接地線（プレート下端から 2 ドット上）
        let ground = plate.maxY - u * 2
        /// 左右 x0〜x1・上端 top（プレート比）から接地線までの建物本体
        func building(_ x0: CGFloat, _ top: CGFloat, _ x1: CGFloat) -> CGRect {
            let minX = snapX(x0), minY = snapY(top)
            return CGRect(x: minX, y: minY, width: snapX(x1) - minX, height: max(ground - minY, u * 4))
        }
        /// 本体の矩形の影（右下へ落とす）と足元の舗装
        func groundShadow(_ body: CGRect) {
            context.fill(Path(body.offsetBy(dx: u * 2, dy: u)), with: .color(Color.black.opacity(0.25)))
            context.fill(Path(CGRect(x: body.minX - u, y: ground, width: body.width + u * 2, height: u)),
                         with: .color(Color(red: 0.45, green: 0.48, blue: 0.45)))
        }
        /// 本体右側の陰の帯
        func shadeRight(_ body: CGRect) {
            let inner = body.insetBy(dx: u, dy: u)
            let w = max((inner.width * 0.2 / u).rounded() * u, u)
            context.fill(Path(CGRect(x: inner.maxX - w, y: inner.minY, width: w, height: inner.height)),
                         with: .color(bodyDark))
        }

        // 施設帯の地面になじむ暗めの無地プレート（影は矩形で落とす）
        context.fill(Path(plate.offsetBy(dx: 0, dy: cs * 0.08)), with: .color(Color.black.opacity(0.25)))
        context.fill(Path(plate), with: .color(Color(red: 0.27, green: 0.33, blue: 0.26)))

        // 研究棟の煙突（煙の起点にも使う）
        var chimney = CGRect.null
        switch kind {
        case .office:
            // 窓格子のあるビル（アクセント色の屋上＋アンテナ）
            let body = building(0.22, 0.16, 0.78)
            groundShadow(body)
            drawPixelBox(context, body, fill: bodyLight, edge: u)
            shadeRight(body)
            context.fill(Path(CGRect(x: body.midX - u / 2, y: body.minY - u * 2, width: u, height: u * 2)),
                         with: .color(outline))
            drawPixelBox(context, CGRect(x: body.minX - u, y: body.minY, width: body.width + u * 2, height: u * 3),
                         fill: style.color, edge: u)
            let inner = body.insetBy(dx: u, dy: u)
            let winTop = body.minY + u * 4
            let winBottom = body.maxY - u * 5
            let cols = max(Int((inner.width - u) / (u * 3)), 1)
            let rows = max(Int((winBottom - winTop + u) / (u * 3)), 0)
            let gridW = CGFloat(cols) * u * 3 - u
            let startX = inner.minX + ((inner.width - gridW) / 2 / u).rounded(.down) * u
            var frames = Path()
            var windows = Path()
            for r in 0..<rows {
                for c in 0..<cols {
                    let win = CGRect(x: startX + CGFloat(c) * u * 3, y: winTop + CGFloat(r) * u * 3,
                                     width: u * 2, height: u * 2)
                    frames.addRect(win.insetBy(dx: -u * 0.5, dy: -u * 0.5))
                    windows.addRect(win)
                }
            }
            context.fill(frames, with: .color(outline.opacity(0.7)))
            context.fill(windows, with: .color(glass))
            context.fill(Path(CGRect(x: body.midX - u * 1.5, y: inner.maxY - u * 3, width: u * 3, height: u * 3)),
                         with: .color(door))
            drawGoalFlag(context, roof: body, decor: decor, cellSize: cs)
        case .research:
            // 横長の棟＋煙突＋屋上のガラスドーム（段々の半球）
            let body = building(0.12, 0.48, 0.88)
            chimney = CGRect(x: snapX(0.2), y: snapY(0.22), width: u * 4, height: max(body.minY - snapY(0.22), u) + u)
            groundShadow(body)
            drawPixelBox(context, chimney, fill: bodyDark, edge: u)
            context.fill(Path(CGRect(x: chimney.minX - u, y: chimney.minY, width: chimney.width + u * 2, height: u)),
                         with: .color(outline))
            drawPixelBox(context, body, fill: bodyMid, edge: u)
            shadeRight(body)
            drawPixelBox(context, CGRect(x: body.minX - u, y: body.minY, width: body.width + u * 2, height: u * 4),
                         fill: style.color, edge: u)
            let domeX = snapX(0.64)
            var domeOutline = Path()
            var domeGlass = Path()
            for (i, w) in ([8, 8, 6, 4] as [CGFloat]).enumerated() {
                let y = body.minY - u * CGFloat(i + 1)
                domeOutline.addRect(CGRect(x: domeX - (w / 2 + 1) * u, y: y, width: (w + 2) * u, height: u))
                domeGlass.addRect(CGRect(x: domeX - w / 2 * u, y: y, width: w * u, height: u))
            }
            domeOutline.addRect(CGRect(x: domeX - u * 2, y: body.minY - u * 5, width: u * 4, height: u))
            context.fill(domeOutline, with: .color(outline))
            context.fill(domeGlass, with: .color(glass))
            context.fill(Path(CGRect(x: domeX - u * 2, y: body.minY - u * 3, width: u, height: u)),
                         with: .color(Color.white.opacity(0.8)))
            // 窓の列
            let inner = body.insetBy(dx: u, dy: u)
            var windows = Path()
            var x = inner.minX + u
            while x + u * 2 <= inner.maxX - u {
                windows.addRect(CGRect(x: x, y: body.minY + u * 5, width: u * 2, height: u * 2))
                x += u * 3
            }
            context.fill(windows, with: .color(glass))
            context.fill(Path(CGRect(x: body.midX - u * 1.5, y: inner.maxY - u * 3, width: u * 3, height: u * 3)),
                         with: .color(door))
        case .library:
            // 本を積んだような段々の屋根（1 冊ずつ輪郭つき、右端に頁の白）＋縦帯の外壁
            let body = building(0.16, 0.40, 0.84)
            groundShadow(body)
            let books: [(inset: CGFloat, shift: CGFloat)] = [(-1, 0), (2, 1), (4, -1)]
            for (i, book) in books.enumerated().reversed() {
                let r = CGRect(x: body.minX + (book.inset + book.shift) * u, y: body.minY - u * CGFloat(2 * (i + 1)),
                               width: body.width - book.inset * 2 * u, height: u * 3)
                guard r.width > u * 3 else { continue }
                drawPixelBox(context, r, fill: style.color, edge: u)
                context.fill(Path(CGRect(x: r.maxX - u * 2, y: r.minY + u, width: u, height: u)),
                             with: .color(bodyLight))
            }
            drawPixelBox(context, body, fill: bodyLight, edge: u)
            shadeRight(body)
            let inner = body.insetBy(dx: u, dy: u)
            var stripes = Path()
            var alt = Path()
            var x = inner.minX + u
            var k = 0
            while x + u <= inner.maxX - u {
                let strip = CGRect(x: x, y: inner.minY + u, width: u, height: max(inner.height - u * 5, u))
                if k % 2 == 0 { stripes.addRect(strip) } else { alt.addRect(strip) }
                x += u * 2
                k += 1
            }
            context.fill(stripes, with: .color(style.color))
            context.fill(alt, with: .color(bodyDark))
            context.fill(Path(CGRect(x: body.midX - u * 1.5, y: inner.maxY - u * 3, width: u * 3, height: u * 3)),
                         with: .color(door))
        }

        // 施設名（D3）はミッション中と拡大時だけ（map-declutter §3.4：慣れた後は建物の形で分かる）
        if ctx.isMission || ctx.isCloseup {
            let nameSize = min(max(cs * 0.42, 8), plate.width / CGFloat(style.name.count + 1))
            let namePoint = CGPoint(x: plate.midX, y: plate.minY + plate.height * 0.78)
            // 名前の下敷き（輪郭色の板。建物の上でも読めるように）
            let nameWidth = Self.estimatedTextWidth(style.name, fontSize: nameSize) + nameSize * 0.6
            let nameHeight = nameSize * 1.3
            context.fill(Path(CGRect(x: namePoint.x - nameWidth / 2, y: namePoint.y - nameHeight / 2,
                                     width: nameWidth, height: nameHeight)),
                         with: .color(outline.opacity(0.85)))
            context.draw(Text(style.name).font(.system(size: nameSize, weight: .heavy)).foregroundColor(.white),
                         at: namePoint)
        }

        // 施設の吹き出し（D5・D6）は拡大時だけ（クイックチップとドックのバッジと重複するため。map-declutter §3.4）。
        // 研究の「！」（D8）と資料室の未読数（D9）は削除（チップ・ドックのバッジ・バナーで足りる）
        let bubbleSize = max(cs * 0.5, 10)
        switch kind {
        case .office:
            // 補助金申請可：クイックチップ 5 と同じ絵柄（yensign.circle.fill）に統一（ui-redesign §3.11）
            if decor.subsidyAvailable, ctx.isCloseup {
                drawSymbolBubble(context, systemName: "yensign.circle.fill",
                                 tip: CGPoint(x: plate.maxX - cs * 0.5, y: plate.minY + cs * 0.1),
                                 size: bubbleSize, color: .green)
            }
        case .research:
            // 研究を始められる／完了未読：クイックチップ 6 と同じ flask.fill
            if decor.researchAvailable, ctx.isCloseup {
                drawSymbolBubble(context, systemName: "flask.fill",
                                 tip: CGPoint(x: plate.minX + cs * 0.6, y: plate.minY + cs * 0.1),
                                 size: bubbleSize, color: decor.researchUnseen ? .green : .purple)
            }
            if decor.researchActive {
                // 上へ流れて薄れる矩形の煙（周期 2.4 秒。ドット格子に揃えた角欠けの塊）
                for k in 0..<3 {
                    let phase = (now / 2.4 + Double(k) / 3).truncatingRemainder(dividingBy: 1)
                    let p = CGFloat(phase)
                    let r = cs * (0.12 + 0.16 * p)
                    let center = CGPoint(x: chimney.midX + CGFloat(sin(phase * 2 * Double.pi)) * cs * 0.15,
                                         y: chimney.minY - r - p * cs * 1.1)
                    let side = max((r * 2 / u).rounded() * u, u)
                    let puff = CGRect(x: ((center.x - side / 2) / u).rounded() * u,
                                      y: ((center.y - side / 2) / u).rounded() * u, width: side, height: side)
                    context.fill(side >= u * 3 ? Self.notchedRect(puff, notch: u) : Path(puff),
                                 with: .color(Color(white: 0.8).opacity(0.6 * (1 - phase))))
                }
            }
        case .library:
            break
        }
    }

    /// SF Symbol の吹き出し（tip が尾の先）。クイックチップと同じアイコンでマップの対象を示す（ui-redesign §3.11）
    private func drawSymbolBubble(_ context: GraphicsContext, systemName: String, tip: CGPoint, size: CGFloat,
                                  color: Color) {
        let w = size * 1.8
        let h = size * 1.5
        let tail = size * 0.45
        let rect = CGRect(x: tip.x - w / 2, y: tip.y - tail - h, width: w, height: h)
        var bubble = Path(roundedRect: rect, cornerRadius: h * 0.35)
        bubble.move(to: CGPoint(x: tip.x - size * 0.25, y: rect.maxY - 0.5))
        bubble.addLine(to: tip)
        bubble.addLine(to: CGPoint(x: tip.x + size * 0.2, y: rect.maxY - 0.5))
        bubble.closeSubpath()
        context.fill(bubble, with: .color(Color.white))
        context.stroke(Path(roundedRect: rect, cornerRadius: h * 0.35), with: .color(color), lineWidth: 1.5)
        var symbol = context.resolve(Image(systemName: systemName))
        symbol.shading = .color(color)
        // 記号の縦横比を保ったまま、吹き出しの内側（高さ size）に収める
        let natural = symbol.size
        let scale = natural.height > 0 ? size / natural.height : 1
        let drawSize = CGSize(width: natural.width * scale, height: natural.height * scale)
        context.draw(symbol, in: CGRect(x: rect.midX - drawSize.width / 2, y: rect.midY - drawSize.height / 2,
                                        width: drawSize.width, height: drawSize.height))
    }

    /// 事務所屋上の旗。ミッション中・目標中は橙の旗、全達成は緑。
    /// 旗の下の目標進捗バー（ui-redesign §3.11）は目標ストリップと重複するので描かない（map-declutter §3.4・D4）。
    /// 竿と旗の位置は、バーがあった時と同じ計算で決める（建物の一部としての見た目を変えない）
    private func drawGoalFlag(_ context: GraphicsContext, roof: CGRect, decor: MapDecor, cellSize cs: CGFloat) {
        let barWidth = max(roof.width * 0.7, cs)
        let barHeight = max(cs * 0.14, 2.5)
        let bar = CGRect(x: roof.midX - barWidth / 2, y: roof.minY - barHeight - cs * 0.18,
                         width: barWidth, height: barHeight)
        let poleHeight = cs * 0.75
        let pole = CGRect(x: bar.minX, y: bar.minY - poleHeight, width: max(cs * 0.06, 1), height: poleHeight)
        let flag = CGRect(x: pole.maxX, y: pole.minY, width: cs * 0.5, height: cs * 0.3)
        let flagColor: Color = decor.goalAllDone ? .green : .orange
        context.fill(Path(pole), with: .color(Self.pixelOutline))
        drawPixelBox(context, flag, fill: flagColor, edge: 1)
    }
}

// MARK: - レールモードの2本指パン

/// SwiftUI には2本指ドラッグが無いので、UIKit の 2 本指 UIPanGestureRecognizer をウィンドウに付けて拾う。
/// 認識器は自分（キャンバスの背景に敷いた透明ビュー）の範囲内のタッチだけを受け取り、
/// タッチは奪わない（cancelsTouchesInView = false）ので SwiftUI 側のピンチ・ドラッグと共存する
private struct TwoFingerPanCatcher: UIViewRepresentable {
    var isEnabled: Bool
    /// 2本指が動き始めてからの移動量
    var onChanged: (CGSize) -> Void
    var onEnded: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.coordinator = context.coordinator
        context.coordinator.parent = self
        context.coordinator.recognizer.isEnabled = isEnabled
        return view
    }

    func updateUIView(_ view: AnchorView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.recognizer.isEnabled = isEnabled
    }

    static func dismantleUIView(_ view: AnchorView, coordinator: Coordinator) {
        coordinator.recognizer.view?.removeGestureRecognizer(coordinator.recognizer)
    }

    final class AnchorView: UIView {
        weak var coordinator: Coordinator?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let coordinator else { return }
            coordinator.anchor = self
            let recognizer = coordinator.recognizer
            recognizer.view?.removeGestureRecognizer(recognizer)
            window?.addGestureRecognizer(recognizer)
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: TwoFingerPanCatcher?
        weak var anchor: UIView?

        lazy var recognizer: UIPanGestureRecognizer = {
            let recognizer = UIPanGestureRecognizer(target: self, action: #selector(handle(_:)))
            recognizer.minimumNumberOfTouches = 2
            recognizer.maximumNumberOfTouches = 2
            recognizer.cancelsTouchesInView = false
            recognizer.delaysTouchesBegan = false
            recognizer.delaysTouchesEnded = false
            recognizer.delegate = self
            return recognizer
        }()

        @objc func handle(_ recognizer: UIPanGestureRecognizer) {
            switch recognizer.state {
            case .began, .changed:
                let t = recognizer.translation(in: recognizer.view)
                parent?.onChanged(CGSize(width: t.x, height: t.y))
            case .ended, .cancelled, .failed:
                parent?.onEnded()
            default:
                break
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let anchor else { return false }
            return anchor.bounds.contains(touch.location(in: anchor))
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }
    }
}
