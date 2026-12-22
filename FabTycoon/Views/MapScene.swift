import SwiftUI
import UIKit  // P5 スプライトの存在確認（UIImage）とメタデータ（NSDataAsset）、触覚、2本指パンの認識器

// MARK: - R1 マップ（全画面フロア＋モードレス直接操作）
// 設計書 design/simcity-rebuild.md §1・§2・§5.1・付録A・付録B。描画コアは旧 FloorGridView から移植。
// 描画は Canvas 1枚に集約し、データは state.fab.layout / placed / sim から FloorDrawData に詰めて渡す。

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

    /// 連続中心（v6。セル(0,0)の中心が原点）とフットプリント寸法の矩形（画面座標）。v2free 段2
    func rect(center: FloorPoint, width: Int, depth: Int) -> CGRect {
        let u = Self.unitRect(center: center, width: width, depth: depth)
        return CGRect(x: u.minX * cellSize + offset.width, y: u.minY * cellSize + offset.height,
                      width: u.width * cellSize, height: u.height * cellSize)
    }

    /// 同じ矩形をセル単位（セルの左上が整数。point(unit:) の座標系）で返す。FloorPoint とは 0.5 ずれる
    static func unitRect(center: FloorPoint, width: Int, depth: Int) -> CGRect {
        CGRect(x: CGFloat(center.x) + 0.5 - CGFloat(width) / 2,
               y: CGFloat(center.y) + 0.5 - CGFloat(depth) / 2,
               width: CGFloat(width), height: CGFloat(depth))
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

    struct ToolItem {
        let tool: ToolInstance
        let process: ProcessType?
        let isStandby: Bool
        let lamp: Color
        /// ポートにいるロット数
        let portLots: Int
        /// ルートで工程が最初に現れる順位（①〜）。工程順バッジ用（β1 実機FB対応）
        let stepRank: Int?
        let isUnconnected: Bool
        /// 稼働率（busyEMA × 100）。123 オーバーレイ用
        let busyPercent: Int
        /// この装置を行き先にしているロット数。123 オーバーレイ用
        let waitingLots: Int
    }

    /// リンクの端点対（方式を除いた同一視。リンクの見せ方の層分け用）
    struct LinkEnds: Hashable {
        let from: LinkNode
        let to: LinkNode
    }

    let layout: FloorLayout
    let tools: [ToolItem]
    let segments: [(link: TransportLink, start: CGPoint, end: CGPoint)]
    /// FOUP が移動中（残り時間 > 0）のリンク。通常時だけ少し目立たせる
    let activeLinkEnds: Set<LinkEnds>
    /// 行き先の前に止まったロットが溜まっているリンク（律速前の列など）。通常時でも目立たせる
    let congestedLinkEnds: Set<LinkEnds>
    /// 未接続の装置に付くリンク（寸断側）。通常時でも目立たせる
    let problemLinkEnds: Set<LinkEnds>
    /// 他の設備の設置面を横切る区間（線分パラメータ t の範囲）。その区間だけさらに薄くする
    let crossingIntervals: [LinkEnds: [ClosedRange<CGFloat>]]
    let queuePositions: [UUID: CGPoint]
    let placed: [ToolInstance]
    let transportLots: [Lot]
    let stockerLots: Int
    let entryLots: Int
    let gameMin: Double
    let bottleneckToolId: UUID?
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

    static let idleLamp = Color.white

    init(state: GameState, layout: FloorLayout, problems: [LayoutProblem], trackedLotId: UUID? = nil) {
        self.layout = layout
        queuePositions = MapScene.queuePositions(state: state)
        placed = state.fab.placed
        segments = layout.links.compactMap { link in
            guard let ends = MapScene.segment(link, layout: layout, tools: state.fab.placed) else { return nil }
            return (link, ends.0, ends.1)
        }
        let sim = state.fab.sim
        let nodeId = state.fab.currentNodeId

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

        var transportLots: [Lot] = []
        var entryLots = 0
        for lot in sim?.lots ?? [] {
            switch lot.location {
            case .inTransit:
                transportLots.append(lot)
            case .entry:
                entryLots += 1
            case .stocker, .rail, .port:
                break
            }
        }
        self.transportLots = transportLots
        self.entryLots = entryLots
        stockerLots = sim?.stocker.lotIds.count ?? 0
        gameMin = sim?.currentGameMin ?? 0

        var lotBands: [UUID: LotQualityBand] = [:]
        for lot in transportLots {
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
        // リンクの見せ方の層分け（通常時を軽くする）：流れ・混雑・寸断・横切りをここで集計する
        var activeEnds = Set<LinkEnds>()
        var stoppedByDest: [LinkNode: Int] = [:]
        for lot in transportLots {
            guard case .inTransit(let remaining, _) = lot.location, let origin = lot.linkOrigin else { continue }
            let dest: LinkNode?
            switch lot.destination {
            case .tool(let id)?: dest = .tool(id)
            case .stocker?: dest = .stocker
            case .shipping?: dest = .shipping
            case nil: dest = nil
            }
            guard let dest else { continue }
            if remaining > 0 {
                activeEnds.insert(LinkEnds(from: origin, to: dest))
            } else {
                stoppedByDest[dest, default: 0] += 1
            }
        }
        activeLinkEnds = activeEnds
        var congestedEnds = Set<LinkEnds>()
        var problemEnds = Set<LinkEnds>()
        for link in layout.links {
            let ends = LinkEnds(from: link.from, to: link.to)
            let stopped = stoppedByDest[link.to] ?? 0
            if stopped >= 2 || (bottleneckToolId.map { link.to == .tool($0) } == true && stopped >= 1) {
                congestedEnds.insert(ends)
            }
            func touchesUnconnected(_ node: LinkNode) -> Bool {
                guard case .tool(let id) = node else { return false }
                return unconnected.contains(id)
            }
            if touchesUnconnected(link.from) || touchesUnconnected(link.to) {
                problemEnds.insert(ends)
            }
        }
        congestedLinkEnds = congestedEnds
        problemLinkEnds = problemEnds
        // 横切り区間：端点以外の設備の設置面（0.12 セル内側に縮めた矩形）との交わりを t の範囲で求める
        var nodeRects: [(node: LinkNode, rect: CGRect)] = []
        var allNodes: [LinkNode] = [.entry, .stocker, .shipping]
        allNodes += placed.map { .tool($0.id) }
        for node in allNodes {
            // 占有面は連続中心＋寸法から（v2free 段2。格子セルの先頭・末尾からは作らない）
            guard let rect = MapScene.nodeUnitRect(node, layout: layout, tools: placed) else { continue }
            nodeRects.append((node, rect.insetBy(dx: 0.12, dy: 0.12)))
        }
        var crossings: [LinkEnds: [ClosedRange<CGFloat>]] = [:]
        for segment in segments {
            var intervals: [ClosedRange<CGFloat>] = []
            for item in nodeRects where item.node != segment.link.from && item.node != segment.link.to {
                if let iv = Self.clipInterval(p0: segment.start, p1: segment.end, rect: item.rect),
                   iv.upperBound - iv.lowerBound > 0.02 {
                    intervals.append(iv)
                }
            }
            if !intervals.isEmpty {
                crossings[LinkEnds(from: segment.link.from, to: segment.link.to)] = intervals
            }
        }
        crossingIntervals = crossings
        excursionActive = state.activeExcursion != nil
        lineBreaks = problems.compactMap { problem in
            guard case .lineBreak = problem else { return nil }
            return Engine.lineBreakAnchors(state: state, problem: problem)
        }
        isDeadlocked = Engine.isSimDeadlocked(state: state)
        self.trackedLotId = trackedLotId
    }

    /// 線分 p0→p1 が矩形と重なる t の範囲（Liang–Barsky）。重ならなければ nil
    static func clipInterval(p0: CGPoint, p1: CGPoint, rect: CGRect) -> ClosedRange<CGFloat>? {
        let dx = p1.x - p0.x, dy = p1.y - p0.y
        var t0: CGFloat = 0, t1: CGFloat = 1
        let ps: [CGFloat] = [-dx, dx, -dy, dy]
        let qs: [CGFloat] = [p0.x - rect.minX, rect.maxX - p0.x, p0.y - rect.minY, rect.maxY - p0.y]
        for i in 0..<4 {
            if ps[i] == 0 {
                if qs[i] < 0 { return nil }
            } else {
                let r = qs[i] / ps[i]
                if ps[i] < 0 { t0 = max(t0, r) } else { t1 = min(t1, r) }
                if t0 > t1 { return nil }
            }
        }
        return t0...t1
    }

}

struct FloorEditOverlay {
    var ghostOrigin: GridPoint?
    var ghostSize: (width: Int, depth: Int) = (0, 0)
    var ghostValid = false
    var addableParcels: [ParcelCoord] = []
    var liftedToolId: UUID?
    /// 配置直後フラッシュの対象（配置から 1 秒以内だけ。§3.2）
    var placementFlashToolId: UUID?
    /// 配置からの経過秒（描画時に毎フレーム補正する）
    var placementFlashPhase: Double = 0
    /// ゴーストの工程と工程順の番号（line-build U4：配置中はゴーストにも番号を出す）
    var ghostModelId: String?
    var ghostProcess: ProcessType?
    var ghostStepRank: Int?
    var ghostUnconnected = false
    /// 購入確認を出している売地（タップした区画。確認中だけ縁を強める。v2free 段2）
    var pendingParcel: ParcelCoord?
    // つなぐドラッグ（trackDRAG S1、design/connect-drag-plan-2026-12-07.md §2.1・§2.3）

    var connectTone: ConnectTone = .ok
    var connectEndRect: (center: FloorPoint, width: Int, depth: Int)?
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
    var onTrackLot: (UUID) -> Void
    /// ストッカーをタップ → StockerCard
    var onOpenStockerCard: () -> Void
    /// 追跡中の FOUP が画面外にある間はその方向の矢印（↑↗→↘↓↙←↖）、画面内・追跡なしは nil（§4.5）。値が変わったときだけ呼ぶ
    var onTrackedLotDirection: (String?) -> Void
    /// .zero なら画面下端から dockHeight の位置に出す
    var bottomBarFrame: CGRect
    /// 目標ストリップの枠（グローバル座標。ContentView が測る）。初期画角と装置フォーカスの「見える範囲」の上端に使う
    /// （map-declutter §3.5・U1）。.zero なら topChromeHeight＋margin で代える
    var topChromeFrame: CGRect

    @State private var zoom: CGFloat = 1
    /// ピンチを始めた時の倍率とパン（中点固定の投影の基準。v2free 段2 後半）
    @State private var pinchStart: (zoom: CGFloat, pan: CGSize)?
    @State private var panOffset: CGSize = .zero
    @State private var panAtDragStart: CGSize?
    @State private var linkChoices: [TransportLink] = []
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
    @State private var touch: TouchTrack?
    @State private var touchSeq = 0
    /// 長押しで持ち上げた指を離したときのタップを無視する
    @State private var suppressNextTap = false
    @State private var movingToolId: UUID?
    @State private var ghostOrigin: GridPoint?
    @State private var ghostRotation = 0
    // 区画
    @State private var pendingParcel: ParcelCoord?
    // つなぐドラッグ（trackDRAG S1 §2.1）。ドラッグ中は connectHover、離した後の下書きは connectDraft
    @State private var connectHover: ConnectHover?
    @State private var connectDraft: ConnectDraft?

    private struct ConnectHover {
        var to: LinePlanner.ConnectEnd?
        var plan: LinePlanner.ConnectPlan?
        /// 指の位置（画面座標。ゴム紐に使う）
        var finger: CGPoint
    }

    /// 離した後の下書き（課金はまだ。確定ボタンで初めて課金する）
    private struct ConnectDraft {
        var plan: LinePlanner.ConnectPlan
    }


    /// つまみの直径と当たり判定の半径（pt、§2.1）
    static let connectKnobDiameter: CGFloat = 24
    static let connectKnobHitRadius: CGFloat = 22

    static let zoomRange: ClosedRange<CGFloat> = 0.3...2.0
    /// ダブルタップで循環するズーム段階（§2.1）
    static let doubleTapZoomSteps: [CGFloat] = [0.97, 1.5, 2.0]
    /// 同時に描く FOUP の上限
    static let maxDrawnLots = 80
    /// 長押しで持ち上げるまでの秒数（§2.1）
    static let liftDuration: Double = 0.35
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
        if ghostActive { return .placing }
        return connectDraft != nil ? .connecting : .normal
    }

    private enum TouchMode: Equatable {
        case undecided
        case pan
        case pinch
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
        .confirmationDialog("編集する接続", isPresented: Binding(
            get: { !linkChoices.isEmpty }, set: { if !$0 { linkChoices = [] } }
        ), titleVisibility: .visible) {
            ForEach(linkChoices, id: \.self) { link in
                Button(linkLabel(link)) { openLink(link.from, link.to) }
            }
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
        static let unconnected = "未接続"
        static let done = "完了"
    }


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
                                         isBuilding: ghostActive || connectDraft != nil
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
        let paused = data.transportLots.isEmpty && !decor.researchActive && !animatingR2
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
            .overlay(alignment: .top) {
                if ghostActive || connectDraft != nil {
                    bottomBarLayer(layout: layout, canvasFrame: geo.frame(in: .global), size: geo.size)
                }
            }
            .overlay(alignment: .topLeading) {
                if let node = selectedNode, !ghostActive, connectDraft == nil {
                    let incident = layout.links.filter { $0.from == node || $0.to == node }
                    if !incident.isEmpty {
                        Menu {
                            ForEach(incident, id: \.self) { link in
                                Button(linkLabel(link)) { openLink(link.from, link.to) }
                            }
                        } label: {
                            Label("接続 \(incident.count)", systemImage: "point.3.connected.trianglepath.dotted")
                                .padding(8).background(.regularMaterial, in: Capsule())
                        }
                        .padding(.leading, 8).padding(.top, visibleTopEdge + 8)
                    }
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

    /// ピンチ：始めた位置（2 本指の中点）にある床の点を、倍率が変わっても同じ画面位置に留める（v2free 段2 後半）。
    /// 段2の関門「拡大しても、指の下に置いたロードポートが逃げないか」への答え。可動域の端ではパンの制限が勝つ
    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                // 1 本指のパンが先に始まっていても、2 本目が来たらピンチに切り替える（パンとピンチが panOffset を取り合わない）
                if touch?.mode == .undecided || touch?.mode == .pan {
                    touch?.mode = .pinch
                }
                let start: (zoom: CGFloat, pan: CGSize)
                if let s = pinchStart {
                    start = s
                } else {
                    start = (zoom: zoom, pan: panOffset)
                    pinchStart = start
                }
                let next = min(max(start.zoom * value.magnification, Self.zoomRange.lowerBound),
                               Self.zoomRange.upperBound)
                let pan = Self.anchoredPan(anchor: value.startLocation, fromZoom: start.zoom, fromPan: start.pan,
                                           toZoom: next)
                zoom = next
                panOffset = clampedPan(pan, zoom: next)
            }
            .onEnded { _ in
                pinchStart = nil
            }
    }

    /// 画面上の anchor にある床の点を、倍率 fromZoom → toZoom の後も anchor に置くパン。
    /// 床の点 u（セル単位）＝ (anchor − margin − pan) ÷ (base × zoom) が前後で等しい、を pan について解いた式
    static func anchoredPan(anchor: CGPoint, fromZoom: CGFloat, fromPan: CGSize, toZoom: CGFloat) -> CGSize {
        guard fromZoom > 0 else { return fromPan }
        let m = FloorGridGeometry.margin
        let ratio = toZoom / fromZoom
        return CGSize(width: anchor.x - m - (anchor.x - m - fromPan.width) * ratio,
                      height: anchor.y - m - (anchor.y - m - fromPan.height) * ratio)
    }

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
                    panOffset = clampedPan(CGSize(width: start.width + value.translation.width,
                                                  height: start.height + value.translation.height), zoom: zoom)
                case .pinch:
                    break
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
                if case .connect(let from)? = touch?.mode {
                    finishConnectDrag(from: from)
                }
                touch = nil
                panAtDragStart = nil
            }
    }

    private func beginTouch(at location: CGPoint, geometry: FloorGridGeometry, layout: FloorLayout) {
        touchSeq += 1
        suppressNextTap = false
        // 前のタッチが取り消しで終わっていた場合の後始末
        panAtDragStart = nil
        connectHover = nil
        let cell = geometry.cell(at: location)
        var mode = TouchMode.undecided
        if let ghost = ghostStatus(layout: layout) {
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
            connectHover = ConnectHover(to: connectDraft?.plan.to, plan: connectDraft?.plan, finger: location)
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
              !ghostActive, connectDraft == nil, let layout = store.state.fab.layout else { return }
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
        guard !ghostActive,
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


    /// 投入口・出荷口・ストッカーのタップ判定の最小の一辺（画面座標、ui-redesign §3.11）
    static let minHitSide: CGFloat = 44

    /// 矩形を中心から最低 minHitSide 四方に広げる
    static func expandedHitRect(_ rect: CGRect) -> CGRect {
        let width = max(rect.width, minHitSide)
        let height = max(rect.height, minHitSide)
        return CGRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height)
    }

    /// タップのヒットテスト（§2.1）：施設帯 → 投入口／出荷口 → 売地 → 装置 → FOUP →
    private func handleTap(at location: CGPoint, geometry: FloorGridGeometry, layout: FloorLayout) {
        let cell = geometry.cell(at: location)
        if suppressNextTap {
            suppressNextTap = false
            return
        }
        message = nil
        // つなぐの下書き中：マップのタップでは何もしない（キャンセル・確定はバー、終点の引き直しは印のドラッグ）
        if connectDraft != nil { return }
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
        // 装置の当たりは描画と同じ連続中心の占有面で取る（v2free 段2。半セル位置でも見た目と当たりがずれない）
        if let hitTool = store.state.fab.placed.first(where: {
            geometry.rect(center: $0.center, width: $0.footprintSize.width, depth: $0.footprintSize.depth)
                .contains(location)
        }) {
            selectedToolId = hitTool.id
            return
        }
        let queue = Self.queuePositions(state: store.state)
        if let lot = store.state.fab.sim?.lots.first(where: { lot in
            guard let p = queue[lot.id] ?? Self.transportPosition(lot, layout: layout, tools: store.state.fab.placed) else { return false }
            let center = geometry.point(unit: p)
            return hypot(center.x - location.x, center.y - location.y) < max(5, geometry.cellSize * 0.30)
        }) {
            selectedToolId = nil
            onTrackLot(lot.id)
            return
        }
        // 投入口・出荷口・ストッカー：小さく見えるズームでも押せるよう、中心から最低 44pt 四方で判定する
        let entryRect = geometry.rect(center: layout.entry.center, width: FloorLayout.entrySize.width,
                                      depth: FloorLayout.entrySize.depth)
        if Self.expandedHitRect(entryRect).contains(location) {
            onOpenEntry()
            return
        }
        let shippingRect = geometry.rect(center: layout.shipping.center, width: FloorLayout.shippingSize.width,
                                         depth: FloorLayout.shippingSize.depth)
        if Self.expandedHitRect(shippingRect).contains(location) {
            onOpenShipping()
            return
        }
        let stockerRect = geometry.rect(center: layout.stocker.center, width: FloorLayout.stockerSize.width,
                                        depth: FloorLayout.stockerSize.depth)
        if stockerRect.contains(location) || Self.expandedHitRect(stockerRect).contains(location) {
            selectedToolId = nil
            onOpenStockerCard()
            return
        }
        let hits = layout.links.compactMap({ link -> (TransportLink, CGFloat)? in
            guard let ends = Self.segment(link, layout: layout, tools: store.state.fab.placed) else { return nil }
            let a = geometry.point(unit: ends.0), b = geometry.point(unit: ends.1)
            let dx = b.x - a.x, dy = b.y - a.y
            let t = min(1, max(0, ((location.x-a.x)*dx + (location.y-a.y)*dy) / max(1, dx*dx+dy*dy)))
            return (link, hypot(location.x-a.x-t*dx, location.y-a.y-t*dy))
        }).filter { $0.1 <= 8 }.sorted { $0.1 < $1.1 }.map { $0.0 }
        if let first = hits.first {
            if hits.count == 1 { openLink(first.from, first.to) }
            else { linkChoices = hits }
            return
        }
        selectedToolId = nil
        // MapCardContainer のカードはマップの空いた場所のタップで閉じる（ui-redesign §3 冒頭）。
        // 建設ドロワーは表示中もマップを触れる（ゴースト配置の前段）ので閉じない
        switch store.activeCard {
        case .manage?, .goal?, .entry?, .nodeSwitch?, .shipping?, .research?, .subsidy?, .defect?,
             .problems?, .stocker?:
            store.activeCard = nil
        default:
            break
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

    /// ライブプレビュー（line-build U2・U4）。ドラッグ中は作り直さず、直前の値（薄く出す）を返す
    private func ghostPreview(layout: FloorLayout, ghost: GhostStatus) -> (preview: BuildPreview?, stale: Bool) {
        if isDraggingGhost { return (store.lastBuildPreview, true) }
        guard let target = buildTarget, ghostFootprintPlaceable(ghost, layout: layout) else { return (nil, false) }
        return (store.buildPreview(target: target, origin: ghost.origin, rotation: ghostRotation), false)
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
        if case .stored(let toolId) = request,
           !store.state.fab.storedEquipment.contains(where: { $0.id == toolId }) {
            placement = nil
            return
        }
        guard let layout = store.state.fab.layout, canvasSize.width > 0, let tool = ghostTarget() else { return }
        let upstream: UUID?
        if case .purchase(_, let from) = request { upstream = from } else { upstream = nil }
        if let suggestion = LinePlanner.suggestedPlacement(state: store.state, tool: tool, after: upstream) {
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

    /// 従来の buyAndPlace／placeStoredTool／movePlacedTool と同じ Engine の関数だけが呼ばれる
    private func confirmPlacement(layout: FloorLayout) {
        guard let ghost = ghostStatus(layout: layout), ghost.error == nil, let target = buildTarget else {
            message = Copy.cannotPlace
            return
        }
        switch store.buildAndConnect(target: target, origin: ghost.origin, rotation: ghostRotation) {
        case .built(let toolId):
            let wasMove = placement == nil
            finishGhost()
            if !wasMove {
                placement = nil
                selectedToolId = toolId
            }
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
        overlay.pendingParcel = pendingParcel
        if let ghost = ghostStatus(layout: layout) {
            overlay.ghostUnconnected = placement != nil
            overlay.ghostModelId = ghost.tool.modelId
            overlay.ghostOrigin = ghost.origin
            overlay.ghostSize = FloorLayout.footprintSize(modelId: ghost.tool.modelId, rotation: ghostRotation)
            overlay.ghostValid = ghost.error == nil
            if let process = Catalog.model(id: ghost.tool.modelId)?.process {
                overlay.ghostProcess = process
                overlay.ghostStepRank = LinePlanner.stepRanks(state: store.state)[process]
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
        if !ghostActive {
            applyConnectOverlay(&overlay, layout: layout)
        }
        return overlay
    }

    // MARK: つなぐドラッグ（trackDRAG S1、design/connect-drag-plan-2026-12-07.md §2）

    /// 装置のつまみの位置（セル単位）：フットプリントの東辺の中央から半セル外。そのセルが未購入なら南・西・北の順
    private func connectKnobUnit(tool: ToolInstance, layout: FloorLayout) -> CGPoint? {
        let size = tool.footprintSize
        let body = FloorGridGeometry.unitRect(center: tool.center, width: size.width, depth: size.depth)
        let x0 = body.minX
        let y0 = body.minY
        let w = body.width
        let d = body.height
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

    private func connectStartUnit(_ end: LinePlanner.ConnectEnd, layout: FloorLayout) -> CGPoint? {
        switch end {
        case .tool(let id):
            guard let tool = store.state.fab.placed.first(where: { $0.id == id }) else { return nil }
            return connectKnobUnit(tool: tool, layout: layout)
        default:
            guard let end = connectEndRect(end, layout: layout) else { return nil }
            let rect = FloorGridGeometry.unitRect(center: end.center, width: end.width, depth: end.depth)
            return CGPoint(x: rect.midX, y: rect.maxY + 0.3)
        }
    }

    private func connectKnob(layout: FloorLayout) -> (end: LinePlanner.ConnectEnd, unit: CGPoint)? {
        guard !ghostActive, connectDraft == nil else { return nil }
        if let id = selectedToolId {
            guard let tool = store.state.fab.placed.first(where: { $0.id == id }),
                  let unit = connectKnobUnit(tool: tool, layout: layout) else { return nil }
            return (.tool(id), unit)
        }
        let start: LinkNode
        switch store.activeCard {
        case .entry?, .nodeSwitch?: start = .entry
        case .stocker?: start = .stocker
        default: return nil
        }
        return connectStartUnit(start, layout: layout).map { (start, $0) }
    }

    /// 未接続の装置のつまみ（シボ条件(2)）：layoutProblems の入口・出口の未接続から対象を導く（FloorDrawData のグレーのランプ・
    /// 切断プラグと同じ集合）。選択中の装置は connectKnob で出すので除く。並びは placed の順
    private func unconnectedToolKnobs(layout: FloorLayout) -> [(end: LinePlanner.ConnectEnd, unit: CGPoint)] {
        guard !ghostActive, connectDraft == nil else { return [] }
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

    private func connectEndRect(_ end: LinePlanner.ConnectEnd, layout: FloorLayout)
        -> (center: FloorPoint, width: Int, depth: Int)? {
        Self.nodeFootprint(end, layout: layout, tools: store.state.fab.placed)
    }

    /// タッチの始点がつまみ（下書き中は終点の印）の当たり判定に入っていれば、つなぐドラッグの始点
    private func connectGrab(at location: CGPoint, geometry: FloorGridGeometry,
                             layout: FloorLayout) -> LinePlanner.ConnectEnd? {
        if let draft = connectDraft {
            guard let end = connectEndRect(draft.plan.to, layout: layout) else { return nil }
            let rect = geometry.rect(center: end.center, width: end.width, depth: end.depth)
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
    private func updateConnectTarget(from: LinePlanner.ConnectEnd, cell: GridPoint, layout: FloorLayout) {
        let end = LinePlanner.resolveConnectEnd(at: cell, layout: layout, tools: store.state.fab.placed)
        guard connectHover?.to != end else { return }
        connectHover?.to = end
        connectHover?.plan = end.map { plan(from, $0, .manual) }
    }

    /// 離した時（§2.1）：終点なし・始点と同じなら何もしない（下書きがあればそのまま）。終点があれば下書きにする
    private func finishConnectDrag(from: LinePlanner.ConnectEnd) {
        let hover = connectHover
        connectHover = nil
        guard let to = hover?.to, to != from else { return }
        openLink(from, to)
        message = nil
    }

    private func plan(_ from: LinkNode, _ to: LinkNode, _ mode: TransportMode) -> LinePlanner.ConnectPlan {
        LinePlanner.planConnection(from: from, to: to, mode: mode, state: store.state)
    }

    private var selectedNode: LinkNode? {
        if let id = selectedToolId { return .tool(id) }
        switch store.activeCard {
        case .entry?, .nodeSwitch?: return .entry
        case .shipping?: return .shipping
        case .stocker?: return .stocker
        default: return nil
        }
    }

    private func linkLabel(_ link: TransportLink) -> String {
        func name(_ node: LinkNode) -> String {
            switch node {
            case .entry: return "投入口"
            case .shipping: return "出荷口"
            case .stocker: return "ストッカー"
            case .tool(let id):
                guard let tool = store.state.fab.placed.first(where: { $0.id == id }) else { return "装置" }
                return "\(tool.modelId) (\(tool.origin.x), \(tool.origin.y))"
            }
        }
        return "\(name(link.from)) → \(name(link.to)) · \(link.mode.title)"
    }

    private func openLink(_ from: LinkNode, _ to: LinkNode) {
        message = nil
        let mode = store.state.fab.layout?.links.first { $0.from == from && $0.to == to }?.mode ?? .manual
        connectDraft = ConnectDraft(plan: plan(from, to, mode))
    }

    private func confirmConnection() {
        guard let previous = connectDraft?.plan else { return }
        let fresh = plan(previous.from, previous.to, previous.link.mode)
        guard fresh == previous else { connectDraft = ConnectDraft(plan: fresh); return }
        if fresh.verdict == .notNeeded || (fresh.canCommit && store.editLink(fresh.link)) {
            cancelConnect()
        } else { message = "接続できません" }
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
        case .outOfOrder: return .note
        case .blocked: return .blocked
        }
    }

    static func connectColor(_ tone: ConnectTone) -> Color {
        switch tone {
        case .ok: return Color(red: 0.10, green: 0.56, blue: 0.33)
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
        let label: String
        switch plan.verdict {
        case .outOfOrder(let a, let b): label = "\(Self.circledRank(a))→\(Self.circledRank(b))"
        case .blocked: label = "接続不可"
        case .notNeeded: label = plan.link.mode.title
        case .flows: label = MoneyFormat.yen(plan.cost)
        }
        return ConnectTag(tone: Self.connectTone(plan.verdict), systemImage: nil, text: label)
    }

    private func applyConnectOverlay(_ overlay: inout FloorEditOverlay, layout: FloorLayout) {
        if case .connect(let from)? = touch?.mode, let hover = connectHover {
            let start = connectStartUnit(from, layout: layout)
            overlay.connectKnob = start
            if let to = hover.to {
                overlay.connectEndRect = connectEndRect(to, layout: layout)
                if let plan = hover.plan {
                    overlay.connectRubberFrom = start
                    overlay.connectRubberTo = endCenter(to, layout: layout)
                    overlay.connectTone = Self.connectTone(plan.verdict)
                    if plan.to == to {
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
            overlay.connectRubberFrom = connectStartUnit(draft.plan.from, layout: layout)
            overlay.connectRubberTo = endCenter(draft.plan.to, layout: layout)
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

    /// 初期倍率（v2free 段2 後半。overhaul 検討書「初期1.5倍で搬送一区間に寄せ、空地はパンで発見」）。
    /// 旧来は購入区画の外接幅に合わせて [0.8, 1.2]。いまは搬送一区間（隣り合う機械と間を渡る荷）を基準にする
    static let initialZoom: CGFloat = 1.5
    /// 一区間が 1.5 倍で見える範囲に入らない時だけ下げる。下限 1.0 未満には下げない（区画全体を収める旧画角に戻さない）
    static let initialZoomRange: ClosedRange<CGFloat> = 1.0...1.5
    /// 一区間の矩形の周りに残す余白（セル）。両端の機械の外側に荷の待ち列とポートが見える程度
    static let initialSegmentPadding: CGFloat = 0.75
    /// パンの可動域：購入地＋施設帯の矩形が、見える範囲の幅・高さのこの割合以上は画面に残る（v2free 段2 後半）。
    /// 残りの最大 65% は区画の外（買える売地）を見られる。工場が見える範囲より小さい時は全体が画面内に留まる
    static let panKeepFraction: CGFloat = 0.35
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

    /// 初回表示（v2free 段2 後半。旧 map-declutter §3.5・U1 の「購入区画の外接幅に合わせる」を置き換え）：
    /// 搬送一区間（`initialSegmentRect`）を「見える範囲」（目標ストリップの下端〜ドックの上端からチップ 1 段分上）の
    /// 中央に置き、倍率は 1.5（一区間が入らない時だけ 1.0 まで下げる）。区画全体は収めず、空地はパンで見つける
    private func fitIfNeeded(layout: FloorLayout) {
        guard !didFit, canvasSize.width > 0, canvasSize.height > 0 else { return }
        didFit = true
        applyInitialFit(layout: layout)
    }

    private func applyInitialFit(layout: FloorLayout) {
        let margin = FloorGridGeometry.margin
        let base = FloorGridGeometry.baseCellSize
        let top = visibleTopEdge
        let bottom = max(dockTopEdge - Self.quickChipRowReserve, top + 1)
        let visibleWidth = max(canvasSize.width - margin * 2, 1)
        let visibleHeight = bottom - top

        // 主役の矩形（セル単位）。一区間が無ければ購入地の中心に 1.5 倍で寄せる
        let focusUnit = Self.initialSegmentRect(state: store.state, layout: layout)
            ?? Self.landUnitRect(layout: layout, includeBand: false)
        let padded = focusUnit.insetBy(dx: -Self.initialSegmentPadding, dy: -Self.initialSegmentPadding)
        let segmentFit = min(visibleWidth / (padded.width * base), visibleHeight / (padded.height * base))
        let initial = min(max(min(Self.initialZoom, segmentFit), Self.initialZoomRange.lowerBound),
                          Self.initialZoomRange.upperBound)
        let fitted = min(max(initial, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
        // ミッション段 1 に数えない扱いは今のまま。決め直しで zoom が変わらない時に、
        // 前回の fit で立てた印を onChange(of: zoom) が消す前に上書きしないよう、立てるだけにする
        if fitted != zoom { ignoreNextZoomChange = true }
        zoom = fitted
        let cs = base * fitted

        let pan = clampedPan(CGSize(width: canvasSize.width / 2 - margin - focusUnit.midX * cs,
                                    height: (top + bottom) / 2 - margin - focusUnit.midY * cs),
                             zoom: fitted)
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

    /// 初期画角の主役にする搬送一区間：リンク両端の占有面の和（セル単位）。v2free 段2 後半。
    /// 選び方：装置→装置のリンクを優先（無ければ投入口・出荷口と装置の間。ストッカー往復は主役にしない）。
    /// その中で、いま荷が渡っているリンクを先に、次に投入口から辿った工程順の早いリンクを選ぶ。
    /// 稼働状況で毎回ジャンプしないよう、決めるのは初期画角（と枠が測れた時の 1 回の決め直し）だけ
    static func initialSegmentRect(state: GameState, layout: FloorLayout) -> CGRect? {
        let tools = state.fab.placed
        func isTool(_ n: LinkNode) -> Bool {
            if case .tool = n { return true }
            return false
        }
        // 投入口から辿った工程順（幅優先。届かないノードは最後）
        var order: [LinkNode: Int] = [.entry: 0]
        var frontier: [LinkNode] = [.entry]
        while !frontier.isEmpty {
            var next: [LinkNode] = []
            for node in frontier {
                for link in layout.links where link.from == node && order[link.to] == nil {
                    order[link.to] = (order[node] ?? 0) + 1
                    next.append(link.to)
                }
            }
            frontier = next
        }
        // いま渡っている荷の数（transportPosition と同じ対応：linkOrigin → destination）
        var inTransit: [TransportLink: Int] = [:]
        for lot in state.fab.sim?.lots ?? [] {
            guard case .inTransit = lot.location, let origin = lot.linkOrigin else { continue }
            let end: LinkNode
            switch lot.destination {
            case .tool(let id)?: end = .tool(id)
            case .stocker?: end = .stocker
            case .shipping?: end = .shipping
            case nil: continue
            }
            // mode もハッシュに入るので、方式を .manual に揃えた鍵で数える
            inTransit[TransportLink(from: origin, to: end, mode: .manual), default: 0] += 1
        }
        func lotsOn(_ link: TransportLink) -> Int {
            inTransit[TransportLink(from: link.from, to: link.to, mode: .manual), default: 0]
        }
        let toolToTool = layout.links.filter { isTool($0.from) && isTool($0.to) }
        let withEnds = layout.links.filter {
            (isTool($0.from) || isTool($0.to)) && $0.from != .stocker && $0.to != .stocker
        }
        let candidates = toolToTool.isEmpty ? withEnds : toolToTool
        let best = candidates.min { a, b in
            let la = lotsOn(a) > 0, lb = lotsOn(b) > 0
            if la != lb { return la }
            let fa = order[a.from] ?? Int.max, fb = order[b.from] ?? Int.max
            if fa != fb { return fa < fb }
            return (order[a.to] ?? Int.max) < (order[b.to] ?? Int.max)
        }
        guard let link = best,
              let a = nodeUnitRect(link.from, layout: layout, tools: tools),
              let b = nodeUnitRect(link.to, layout: layout, tools: tools) else { return nil }
        return a.union(b)
    }

    /// 購入地の外接矩形（セル単位）。includeBand なら北側の施設帯まで含める
    static func landUnitRect(layout: FloorLayout, includeBand: Bool) -> CGRect {
        let size = FloorLayout.parcelSize
        let xs = layout.parcels.map { $0.x }
        let ys = layout.parcels.map { $0.y }
        let minX = (xs.min() ?? 0) * size
        let maxX = ((xs.max() ?? 0) + 1) * size
        let minY = (ys.min() ?? 0) * size
        let maxY = ((ys.max() ?? 0) + 1) * size
        let top = includeBand ? minY - facilityBandRows : minY
        return CGRect(x: CGFloat(minX), y: CGFloat(top), width: CGFloat(maxX - minX), height: CGFloat(maxY - top))
    }

    /// パンの可動域（v2free 段2 後半）。購入地＋施設帯の矩形が、見える範囲（横はキャンバス全幅、縦は目標ストリップの
    /// 下端〜ドックの上端）に幅・高さの panKeepFraction 以上は重なるようにパンを詰める。
    /// 矩形が見える範囲より小さい時は、その寸法がそのまま必要な重なりになる（＝全体が画面内に留まる）
    private func clampedPan(_ pan: CGSize, zoom: CGFloat) -> CGSize {
        guard canvasSize.width > 0, canvasSize.height > 0, let layout = store.state.fab.layout else { return pan }
        let content = Self.landUnitRect(layout: layout, includeBand: true)
        let cs = FloorGridGeometry.baseCellSize * zoom
        let m = FloorGridGeometry.margin
        let top = visibleTopEdge
        let bottom = max(dockTopEdge, top + 1)
        func clamp(_ value: CGFloat, lo v0: CGFloat, hi v1: CGFloat, minUnit: CGFloat, maxUnit: CGFloat) -> CGFloat {
            let extent = (maxUnit - minUnit) * cs
            let keep = min(extent, (v1 - v0) * Self.panKeepFraction)
            // 右（下）端が v0 + keep 以上、左（上）端が v1 − keep 以下
            let lower = v0 + keep - m - maxUnit * cs
            let upper = v1 - keep - m - minUnit * cs
            guard lower <= upper else { return (lower + upper) / 2 }
            return min(max(value, lower), upper)
        }
        return CGSize(width: clamp(pan.width, lo: 0, hi: canvasSize.width, minUnit: content.minX, maxUnit: content.maxX),
                      height: clamp(pan.height, lo: top, hi: bottom, minUnit: content.minY, maxUnit: content.maxY))
    }

    /// ノードの連続中心とフットプリント寸法（装置は回転後）。描画・当たり・リンク端点の共通の元（v2free 段2）
    static func nodeFootprint(_ node: LinkNode, layout: FloorLayout, tools: [ToolInstance])
        -> (center: FloorPoint, width: Int, depth: Int)? {
        switch node {
        case .tool(let id):
            guard let tool = tools.first(where: { $0.id == id }) else { return nil }
            let size = tool.footprintSize
            return (tool.center, size.width, size.depth)
        case .entry: return (layout.entry.center, FloorLayout.entrySize.width, FloorLayout.entrySize.depth)
        case .shipping: return (layout.shipping.center, FloorLayout.shippingSize.width, FloorLayout.shippingSize.depth)
        case .stocker: return (layout.stocker.center, FloorLayout.stockerSize.width, FloorLayout.stockerSize.depth)
        }
    }

    /// ノードの占有面（セル単位。セルの左上が整数）
    fileprivate static func nodeUnitRect(_ node: LinkNode, layout: FloorLayout, tools: [ToolInstance]) -> CGRect? {
        guard let f = nodeFootprint(node, layout: layout, tools: tools) else { return nil }
        return FloorGridGeometry.unitRect(center: f.center, width: f.width, depth: f.depth)
    }

    /// Offset the directed line to the right, separating opposing handoffs.
    fileprivate static func segment(_ link: TransportLink, layout: FloorLayout, tools: [ToolInstance]) -> (CGPoint, CGPoint)? {
        // 端点の矩形は連続中心＋寸法（v2free 段2）。中心は段1の搬送距離と同じ値を読む
        guard let a = nodeUnitRect(link.from, layout: layout, tools: tools),
              let b = nodeUnitRect(link.to, layout: layout, tools: tools) else { return nil }
        let dx = b.midX - a.midX, dy = b.midY - a.midY
        let length = max(hypot(dx,dy), 0.001)
        func port(_ rect: CGRect, sign: CGFloat) -> CGPoint {
            let t = 0.49 / max(max(abs(dx)/rect.width, abs(dy)/rect.height), 0.001)
            return CGPoint(x: rect.midX + sign*dx*t - dy/length*0.15,
                           y: rect.midY + sign*dy*t + dx/length*0.15)
        }
        return (port(a, sign: 1), port(b, sign: -1))
    }

    fileprivate static func queuePositions(state: GameState) -> [UUID: CGPoint] {
        let anchors = Engine.railQueueSlots(state: state)
        var counts: [GridPoint: Int] = [:]
        var positions: [UUID: CGPoint] = [:]
        for lot in state.fab.sim?.lots ?? [] {
            guard let p = anchors[lot.id] else { continue }
            let index = counts[p, default: 0]
            counts[p] = index + 1
            positions[lot.id] = CGPoint(x: CGFloat(p.x) + 0.18 + CGFloat(index % 4) * 0.28,
                                        y: CGFloat(p.y) - 0.18 - CGFloat(index / 4) * 0.24)
        }
        return positions
    }

    private static func transportPosition(_ lot: Lot, layout: FloorLayout, tools: [ToolInstance],
                                          elapsed: Double = 0) -> CGPoint? {
        guard case .inTransit(let remaining, _) = lot.location, let origin = lot.linkOrigin else { return nil }
        let end: LinkNode
        switch lot.destination {
        case .tool(let id)?: end = .tool(id)
        case .stocker?: end = .stocker
        case .shipping?: end = .shipping
        case nil: return nil
        }
        let link = TransportLink(from: origin, to: end, mode: .manual)
        guard let ends = segment(link, layout: layout, tools: tools) else { return nil }
        let progress = CGFloat(min(1, max(0, 1 - (remaining-elapsed) / max(0.001, lot.linkTravelMinutes ?? 0))))
        return CGPoint(x: ends.0.x + (ends.1.x-ends.0.x)*progress, y: ends.0.y + (ends.1.y-ends.0.y)*progress)
    }

    /// 装置が「見える範囲」（目標ストリップの下端〜ToolCard の上端）の外なら、その範囲の中央へパンする（map-declutter §3.3・U4）
    private func focus(on toolId: UUID) {
        guard let tool = store.state.fab.placed.first(where: { $0.id == toolId }) else { return }
        let size = tool.footprintSize
        guard canvasSize.width > 0 else { return }
        let top = visibleTopEdge
        let cardTop = dockTopEdge - Self.bottomCardGap - ToolCard.compactHeight
        let visible = CGRect(x: 0, y: top, width: canvasSize.width, height: max(cardTop - top, 1))
        let rect = FloorGridGeometry(zoom: zoom, pan: panOffset)
            .rect(center: tool.center, width: size.width, depth: size.depth)
        focus(rect: rect, within: visible)
    }

    private func focus(origin: GridPoint, width: Int, depth: Int, within area: CGRect? = nil) {
        guard canvasSize.width > 0 else { return }
        let geometry = FloorGridGeometry(zoom: zoom, pan: panOffset)
        focus(rect: geometry.rect(origin: origin, width: width, depth: depth), within: area)
    }

    /// 画面座標の矩形が見える範囲の外なら、その範囲の中央へパンする
    private func focus(rect: CGRect, within area: CGRect? = nil) {
        guard canvasSize.width > 0 else { return }
        let bounds = area ?? CGRect(origin: .zero, size: canvasSize)
        guard !bounds.contains(rect) else { return }
        // 可動域の端では寄り切らない（対象は購入地か施設帯の中なので、詰めても見える範囲に残る）
        panOffset = clampedPan(CGSize(width: panOffset.width + bounds.midX - rect.midX,
                                      height: panOffset.height + bounds.midY - rect.midY), zoom: zoom)
    }

    /// セルを画面中央に置く（ダブルタップズーム用）
    private func center(on cell: GridPoint) {
        guard canvasSize.width > 0 else { return }
        let cs = FloorGridGeometry.baseCellSize * zoom
        let margin = FloorGridGeometry.margin
        panOffset = clampedPan(CGSize(width: canvasSize.width / 2 - margin - (CGFloat(cell.x) + 0.5) * cs,
                                      height: canvasSize.height / 2 - margin - (CGFloat(cell.y) + 0.5) * cs),
                               zoom: zoom)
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

    /// ポート内は装置の原点、ストッカー／投入口はそのエリアの原点
    static func lotAnchorCell(state: GameState, layout: FloorLayout, lotId: UUID) -> GridPoint? {
        guard let lot = state.fab.sim?.lots.first(where: { $0.id == lotId }) else { return nil }
        switch lot.location {
        case .rail: return nil
        case .port(let toolId, _):
            return state.fab.placed.first(where: { $0.id == toolId })?.origin
        case .stocker:
            return layout.stocker.origin
        case .entry:
            return layout.entry.origin
        case .inTransit:
            return (queuePositions(state: state)[lot.id] ?? transportPosition(lot, layout: layout, tools: state.fab.placed)).map {
                GridPoint(x: Int(floor($0.x)), y: Int(floor($0.y)))
            }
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


    @ViewBuilder
    private func bottomBarLayer(layout: FloorLayout, canvasFrame: CGRect, size: CGSize) -> some View {
        // ContentView が測ったドックの枠をキャンバスの座標へ。未計測なら画面下端
        let barBottom = bottomBarFrame == .zero
            ? size.height
            : min(max(bottomBarFrame.maxY - canvasFrame.minY, Self.dockHeight), size.height)
        VStack(spacing: 6) {
            Spacer(minLength: 0)
            if let ghost = ghostStatus(layout: layout) {
                let shown = ghostPreview(layout: layout, ghost: ghost)
                let totalYen = buildTarget.map(store.placementCost) ?? 0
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

    private func endCenter(_ node: LinkNode, layout: FloorLayout) -> CGPoint? {
        guard let r = connectEndRect(node, layout: layout) else { return nil }
        // セル単位の中心＝FloorPoint＋0.5（unitRect と同じずれ）
        return CGPoint(x: CGFloat(r.center.x) + 0.5, y: CGFloat(r.center.y) + 0.5)
    }

    @ViewBuilder private func connectNotice(_ draft: ConnectDraft) -> some View {
        let link = draft.plan.link
        if let layout = store.state.fab.layout {
            let tools = store.state.fab.placed
            let error = layout.linkError(for: link, tools: tools)
            let minutes = layout.travelMinutes(for: link, tools: tools)
            if let error { barNotice(error, isError: true) }
            else if draft.plan.cost > store.state.cashYen { barNotice(Copy.noCash, isError: true) }
            else if let message { barNotice(message, isError: true) }
            else { barNotice("\(link.mode.title) · \(String(format: "%.1f", minutes))分 · 同時\(link.mode.capacity)個", isError: false) }
        }
    }

    /// 下書きのバー（§2.1）：キャンセル（56×52）／確定（残り全幅、文字は総額）。
    /// 赤の判定と所持金不足では押せない。もう流れている（notNeeded）時は ✓ だけで閉じる
    private func connectBar(_ draft: ConnectDraft) -> some View {
        let plan = draft.plan
        let totalYen = plan.cost
        let notNeeded = plan.verdict == .notNeeded
        let canConfirm = notNeeded || (plan.canCommit && totalYen <= store.state.cashYen)
        return HStack(spacing: 8) {
            barIconButton("xmark", label: Copy.cancel, width: 56, height: 52) {
                cancelConnect()
                message = nil
            }
            Menu {
                ForEach(TransportMode.allCases, id: \.self) { mode in
                    Button(mode.title) {
                        connectDraft = ConnectDraft(plan: self.plan(plan.from, plan.to, mode))
                        message = nil
                    }
                }
                if let installed = store.state.fab.layout?.links.first(where: { $0.from == plan.from && $0.to == plan.to }) {
                    Button("接続を撤去", role: .destructive) {
                        if store.editLink(installed, remove: true) { cancelConnect() }
                    }
                }
            } label: { Label(plan.link.mode.title, systemImage: "chevron.up.chevron.down") }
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


    // MARK: 描画

    private func drawFloor(_ context: GraphicsContext, size: CGSize, data: FloorDrawData, overlay: FloorEditOverlay,
                           decor: MapDecor, geometry g: FloorGridGeometry, now: Double, simElapsed: Double,
                           showNumbers: Bool, inventoryChips: Double, ctx: MapDrawContext) {
        let bounds = CGRect(origin: .zero, size: size)
        let cs = g.cellSize
        let layout = data.layout
        let parcelSize = FloorLayout.parcelSize

        // 1. 外側（未購入より暗い）
        context.fill(Path(bounds), with: .color(Self.pixelOutline))

        // 施設帯の地面（区画の外接矩形の北側 3 行。§1.3・付録B 段1）。
        // フロアとの境の縁石（A4）は削除（map-declutter §3.4：地面の色の差で境が分かる）
        let band = Self.facilityBand(layout: layout)
        let bandRect = g.rect(origin: band.origin, width: band.width, depth: Self.facilityBandRows)
        if bandRect.intersects(bounds) {
            // v2free 段2 後半：#3d545c（青緑の暗地）→ 床と同じ色相の中間調 #8d9a98。数値は design/v2free-stage2-log.md
            context.fill(Path(bandRect.insetBy(dx: 1, dy: 1)), with: .color(Self.facilityGroundColor))
        }

        // 床（v2free 段2・B案「白磁のクリーンベイ」。数値は design/v2free-stage2-log.md）。
        // 購入地は区画をまたいで一枚の明るい床。2×2の保守パネル（市松）と換気スリットは廃止した。
        // 目地は購入済み区画どうしの内部境界だけに細く引き、購入地の外周は暗い継ぎ目＋内側の明るい縁で一周させる。
        // 建設中・拡大時だけセル境界を薄く出す（置ける位置の精度は運転中の静けさと引き換えにしない）
        let showsGridLines = ctx.isBuilding || ctx.isCloseup
        let addable = Set(overlay.addableParcels)
        var floorFill = Path()
        var unsoldFill = Path()
        var addableFill = Path()
        var gridLines = Path()
        var joints = Path()
        var perimeter = Path()
        var perimeterLip = Path()
        let seam = max(1.5, cs * Self.floorPerimeterWidth)
        let lipWidth = max(1, cs * Self.floorLipWidth)
        let lipOffset = seam / 2 + lipWidth / 2
        func floorSeg(_ path: inout Path, _ a: CGPoint, _ b: CGPoint) {
            path.move(to: a)
            path.addLine(to: b)
        }
        for py in 0...FloorLayout.maxParcel {
            for px in 0...FloorLayout.maxParcel {
                let coord = ParcelCoord(x: px, y: py)
                let rect = g.rect(origin: GridPoint(x: px * parcelSize, y: py * parcelSize), width: parcelSize, depth: parcelSize)
                guard rect.intersects(bounds.insetBy(dx: -seam, dy: -seam)) else { continue }
                guard layout.parcels.contains(coord) else {
                    if addable.contains(coord) {
                        addableFill.addRect(rect.insetBy(dx: 1, dy: 1))
                    } else {
                        unsoldFill.addRect(rect.insetBy(dx: 1, dy: 1))
                    }
                    continue
                }
                floorFill.addRect(rect)
                if showsGridLines {
                    for i in 1..<parcelSize {
                        let x = rect.minX + CGFloat(i) * cs
                        floorSeg(&gridLines, CGPoint(x: x, y: rect.minY), CGPoint(x: x, y: rect.maxY))
                        let y = rect.minY + CGFloat(i) * cs
                        floorSeg(&gridLines, CGPoint(x: rect.minX, y: y), CGPoint(x: rect.maxX, y: y))
                    }
                }
                let tl = CGPoint(x: rect.minX, y: rect.minY), tr = CGPoint(x: rect.maxX, y: rect.minY)
                let bl = CGPoint(x: rect.minX, y: rect.maxY), br = CGPoint(x: rect.maxX, y: rect.maxY)
                // 隣が購入済みなら内部の目地（西・北の辺だけ描いて二重線を避ける）、未購入なら外周
                if layout.parcels.contains(ParcelCoord(x: px - 1, y: py)) {
                    floorSeg(&joints, tl, bl)
                } else {
                    floorSeg(&perimeter, tl, bl)
                    floorSeg(&perimeterLip, CGPoint(x: tl.x + lipOffset, y: tl.y), CGPoint(x: bl.x + lipOffset, y: bl.y))
                }
                if layout.parcels.contains(ParcelCoord(x: px, y: py - 1)) {
                    floorSeg(&joints, tl, tr)
                } else {
                    floorSeg(&perimeter, tl, tr)
                    floorSeg(&perimeterLip, CGPoint(x: tl.x, y: tl.y + lipOffset), CGPoint(x: tr.x, y: tr.y + lipOffset))
                }
                if !layout.parcels.contains(ParcelCoord(x: px + 1, y: py)) {
                    floorSeg(&perimeter, tr, br)
                    floorSeg(&perimeterLip, CGPoint(x: tr.x - lipOffset, y: tr.y), CGPoint(x: br.x - lipOffset, y: br.y))
                }
                if !layout.parcels.contains(ParcelCoord(x: px, y: py + 1)) {
                    floorSeg(&perimeter, bl, br)
                    floorSeg(&perimeterLip, CGPoint(x: bl.x, y: bl.y - lipOffset), CGPoint(x: br.x, y: br.y - lipOffset))
                }
            }
        }
        // 未購入地：買えない区画は外より少し明るい暗灰、買える区画（購入地に辺で接する）はもう一段明るくして床と区別する
        context.fill(unsoldFill, with: .color(Self.unsoldGroundColor))
        context.fill(addableFill, with: .color(Self.addableGroundColor))
        context.fill(floorFill, with: .color(Self.floorColor))
        if showsGridLines {
            context.stroke(gridLines, with: .color(Self.floorGridColor), lineWidth: 0.5)
        }
        context.stroke(joints, with: .color(Self.floorJointColor), lineWidth: max(1, cs * Self.floorJointWidth))
        context.stroke(perimeterLip, with: .color(Self.floorLipColor), lineWidth: lipWidth)
        context.stroke(perimeter, with: .color(Self.floorPerimeterColor),
                       style: StrokeStyle(lineWidth: seam, lineCap: .square))
        // 売地（v2free 段2：常時の大型価格看板は切った。overhaul「2.0から切るもの」）。
        // 買える区画は地面の明るさ＋控えめな点線枠で示し、標準・拡大の時だけ接する辺に「売地」の小札を出す。
        // 価格と不足額はタップ時の購入確認（alert）で出し、確認中の区画は縁を強めて「どこを買うか」を示す
        for coord in overlay.addableParcels {
            let rect = g.rect(origin: GridPoint(x: coord.x * parcelSize, y: coord.y * parcelSize), width: parcelSize, depth: parcelSize)
            guard rect.intersects(bounds) else { continue }
            if coord == overlay.pendingParcel {
                context.fill(Path(rect.insetBy(dx: 1, dy: 1)), with: .color(Self.floorColor.opacity(0.28)))
                context.stroke(Path(rect.insetBy(dx: 2, dy: 2)), with: .color(Self.floorLipColor), lineWidth: 2)
                continue
            }
            context.stroke(Path(rect.insetBy(dx: 4, dy: 4)), with: .color(Color.white.opacity(0.16)),
                           style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            if !ctx.isOverview {
                drawForSaleTag(context, coord: coord, parcelRect: rect, layout: layout,
                               affordable: decor.cashYen >= decor.parcelCostYen, cellSize: cs)
            }
        }
        // 3.5 占有面（v2free 段2）：機種別のフットプリントを連続中心から床に敷く。床より一段沈んだ基礎板と、
        // 手前（南）辺の細い影で「ここまでがこの機械の場所」を示す。リンク・筐体はこの上に描く
        var pads = Path()
        var padShadows = Path()
        func addPad(_ rect: CGRect) {
            guard rect.intersects(bounds) else { return }
            let pad = rect.insetBy(dx: cs * Self.footprintPadInset, dy: cs * Self.footprintPadInset)
            pads.addRect(pad)
            let shadow = max(1, cs * Self.footprintShadowDepth)
            padShadows.addRect(CGRect(x: pad.minX, y: pad.maxY - shadow, width: pad.width, height: shadow))
        }
        for item in data.tools {
            let size = item.tool.footprintSize
            addPad(g.rect(center: item.tool.center, width: size.width, depth: size.depth))
        }
        addPad(g.rect(center: layout.stocker.center, width: FloorLayout.stockerSize.width, depth: FloorLayout.stockerSize.depth))
        addPad(g.rect(center: layout.entry.center, width: FloorLayout.entrySize.width, depth: FloorLayout.entrySize.depth))
        addPad(g.rect(center: layout.shipping.center, width: FloorLayout.shippingSize.width, depth: FloorLayout.shippingSize.depth))
        context.fill(pads, with: .color(Self.footprintPadColor))
        context.fill(padShadows, with: .color(Self.floorPerimeterColor.opacity(0.35)))

        for segment in data.segments {
            let link = segment.link
            let a = g.point(unit: segment.start), b = g.point(unit: segment.end)
            let color: Color = link.mode == .manual ? .brown : link.mode == .efem ? .teal : .indigo
            let dash: [CGFloat] = link.mode == .manual ? [3, 4] : []
            let baseWidth = max(1, cs * (link.mode == .oht ? 0.13 : 0.09))
            // リンクの見せ方も常時／選択時／問題時の 3 層に分ける（map-declutter の考え方）。
            // 選択中と編集中（つなぐドラッグ・配置）は従来どおり。無選択の通常時は本線を細く薄くし、
            // ストッカー往復はほぼ消す。流れ（搬送中）・混雑（行き先前の列）・寸断側だけを目立たせる
            let ends = FloorDrawData.LinkEnds(from: link.from, to: link.to)
            let opacity: Double
            var lineWidth = baseWidth
            var crossIntervals: [ClosedRange<CGFloat>] = []
            if let node = selectedNode {
                opacity = (node == link.from || node == link.to) ? 0.95 : 0.09
            } else if ctx.isBuilding {
                opacity = 0.36
            } else if data.problemLinkEnds.contains(ends) {
                opacity = 0.8
                lineWidth = baseWidth * 1.15
                crossIntervals = data.crossingIntervals[ends] ?? []
            } else if data.congestedLinkEnds.contains(ends) {
                opacity = 0.7
                lineWidth = baseWidth * 1.1
                crossIntervals = data.crossingIntervals[ends] ?? []
            } else if data.activeLinkEnds.contains(ends) {
                opacity = 0.55
                lineWidth = baseWidth * 1.2
                crossIntervals = data.crossingIntervals[ends] ?? []
            } else if link.from == .stocker || link.to == .stocker {
                opacity = 0.05
                lineWidth = baseWidth * 0.6
            } else {
                opacity = 0.16
                lineWidth = baseWidth * 0.62
                crossIntervals = data.crossingIntervals[ends] ?? []
            }
            if crossIntervals.isEmpty {
                var line = Path()
                line.move(to: a)
                line.addLine(to: b)
                context.stroke(line, with: .color(color.opacity(opacity)), style: StrokeStyle(
                    lineWidth: lineWidth, lineCap: .round, dash: dash))
                if link.mode == .oht { context.stroke(line, with: .color(.white.opacity(opacity)), lineWidth: max(0.6, cs * 0.03)) }
            } else {
                // 他の設備を横切る区間だけ、さらに薄くして描く（区間の内外で分ける）
                var cuts: [CGFloat] = [0, 1]
                for iv in crossIntervals { cuts.append(iv.lowerBound); cuts.append(iv.upperBound) }
                cuts.sort()
                for i in 0..<(cuts.count - 1) {
                    let t0 = cuts[i], t1 = cuts[i + 1]
                    guard t1 - t0 > 0.001 else { continue }
                    let mid = (t0 + t1) / 2
                    let inside = crossIntervals.contains { $0.contains(mid) }
                    var sub = Path()
                    sub.move(to: CGPoint(x: a.x + (b.x - a.x) * t0, y: a.y + (b.y - a.y) * t0))
                    sub.addLine(to: CGPoint(x: a.x + (b.x - a.x) * t1, y: a.y + (b.y - a.y) * t1))
                    let subOpacity = inside ? opacity * 0.4 : opacity
                    context.stroke(sub, with: .color(color.opacity(subOpacity)), style: StrokeStyle(
                        lineWidth: lineWidth, lineCap: .round, dash: dash))
                    if link.mode == .oht { context.stroke(sub, with: .color(.white.opacity(subOpacity)), lineWidth: max(0.6, cs * 0.03)) }
                }
            }
            let angle = atan2(b.y-a.y,b.x-a.x)
            let m = CGPoint(x: a.x + 0.65*(b.x-a.x), y: a.y + 0.65*(b.y-a.y))
            var arrow = Path()
            let r = max(3, cs*0.16)
            arrow.move(to: CGPoint(x: m.x-r*cos(angle-0.55), y: m.y-r*sin(angle-0.55)))
            arrow.addLine(to: m)
            arrow.addLine(to: CGPoint(x: m.x-r*cos(angle+0.55), y: m.y-r*sin(angle+0.55)))
            context.stroke(arrow, with: .color(color.opacity(opacity)), lineWidth: max(1, cs*0.07))
        }

        // 4. 固定設備（ストッカー・投入口・出荷口）
        let labelSize = max(cs * 0.42, 8)
        let stockerRect = g.rect(center: layout.stocker.center, width: FloorLayout.stockerSize.width,
                                 depth: FloorLayout.stockerSize.depth).insetBy(dx: cs * 0.06, dy: cs * 0.06)
        // ストッカー（P5環境・第2ゲート）: ラック棚＋収納FOUPのスロットで見せる（手続き描画）
        // 外枠・内枠とも直角＋輪郭色の縁（外枠の上端に 1 段のハイライト）
        let rackEdge = max(cs * 0.05, 1)
        drawPixelBox(context, stockerRect, fill: Color(red: 0.47, green: 0.60, blue: 0.62), edge: rackEdge)
        context.fill(Path(CGRect(x: stockerRect.minX + rackEdge, y: stockerRect.minY + rackEdge,
                                 width: stockerRect.width - rackEdge * 2, height: rackEdge)),
                     with: .color(Color(white: 0.40)))
        let rackInner = stockerRect.insetBy(dx: cs * 0.12, dy: cs * 0.12)
        drawPixelBox(context, rackInner, fill: Color(red: 0.27, green: 0.38, blue: 0.41), edge: rackEdge)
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
        context.stroke(shelf, with: .color(Color.white.opacity(0.48)), lineWidth: max(cs * 0.05, 1))
        for i in 0..<min(data.stockerLots, rackCols * rackRows) {
            let slot = CGRect(x: rackInner.minX + slotW * CGFloat(i % rackCols),
                              y: rackInner.minY + slotH * CGFloat(i / rackCols),
                              width: slotW, height: slotH).insetBy(dx: slotW * 0.18, dy: slotH * 0.18)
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
        let entryRect = g.rect(center: layout.entry.center, width: FloorLayout.entrySize.width,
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
        let shippingRect = g.rect(center: layout.shipping.center, width: FloorLayout.shippingSize.width,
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
            // 筐体の矩形は連続中心＋回転後の寸法（v2free 段2。格子への丸め origin は使わない）
            let footprint = tool.footprintSize
            let rect = g.rect(center: tool.center, width: footprint.width, depth: footprint.depth)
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
                let lamp = CGRect(x: rect.maxX - r * 2 - cs * 0.1, y: rect.minY + cs * 0.1,
                                  width: r * 2, height: r * 2)
                drawPixelBox(context, lamp, fill: item.lamp, edge: 1)
                if lampIsProblem {
                    context.fill(Path(CGRect(x: lamp.midX - 0.75, y: lamp.minY + 1,
                                             width: 1.5, height: r)), with: .color(.white))
                }
            }

            // 工程順バッジ（左下。β1 実機FB対応）：装置を選択中は全装置に、ミッション中は常に番号を出す（E6）。
            // 工程名は選んだ装置と拡大時だけ（E7。旧条件 cs ≥ 20 は新しい初期ズームで全装置に出てしまうため置き換えた）
            if let step = item.stepRank, let process = item.process {
                let br = max(cs * 0.30, 6)
                let badgeCenter = CGPoint(x: rect.minX + br + cs * 0.05, y: rect.maxY - br - cs * 0.05)
                let showsBadge = ctx.selectedToolId != nil || ctx.isMission || ctx.isBuilding
                if showsBadge {
                    let badge = Self.notchedRect(CGRect(x: badgeCenter.x - br, y: badgeCenter.y - br, width: br * 2, height: br * 2), notch: 2)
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

            // 切断プラグは未接続の間、装置の入力側に常時表示。
            if item.isUnconnected {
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
            let frame = Self.notchedRect(rect.insetBy(dx: -2, dy: -2), notch: cs * 0.14)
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
            let corners = Self.selectionCorners(rect.insetBy(dx: -3, dy: -3), arm: cs * 0.35)
            context.stroke(corners, with: .color(Self.pixelOutline), lineWidth: 4)
            context.stroke(corners, with: .color(Color.white), lineWidth: 2)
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

        var budget = Self.maxDrawnLots
        let lotWidth = cs * 0.49
        let lotHeight = cs * 0.39
        for lot in data.transportLots {
            guard budget > 0 else { break }
            guard case .inTransit(let remaining, _) = lot.location,
                  let point = data.queuePositions[lot.id] ?? Self.transportPosition(lot, layout: layout, tools: data.placed,
                                                     elapsed: simElapsed * Engine.gameMinutesPerRealSecond) else { continue }
            let stopped = remaining <= 0
            let center = g.point(unit: point)
            guard bounds.insetBy(dx: -cs, dy: -cs).contains(center) else { continue }
            budget -= 1
            if !stopped, let mode = lot.linkMode {
                let sprite = context.resolve(Image("transport_\(mode.rawValue)").interpolation(.none))
                let width = max(cs * 0.86, 10)
                context.draw(sprite, in: CGRect(x: center.x - width/2, y: center.y - width*0.44,
                                                width: width, height: width*0.875))
            } else {
                drawFOUP(context, center: center, width: lotWidth, height: lotHeight)
            }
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
            let path = Self.notchedRect(rect.insetBy(dx: 1, dy: 1), notch: cs * 0.12)
            context.fill(path, with: .color(color.opacity(0.22)))
            if let id = overlay.ghostModelId, let sprite = EquipmentSprites.meta(modelId: id) {
                var preview = context
                preview.opacity = 0.64
                drawBody(preview, sprite: sprite, rect: rect.insetBy(dx: cs * 0.06, dy: cs * 0.06))
            }
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
            // 配置中はゴーストにも工程順の番号（line-build U4）。装置の工程順バッジと同じ形・位置
            if let step = overlay.ghostStepRank, let process = overlay.ghostProcess {
                let br = max(cs * 0.30, 6)
                let badgeCenter = CGPoint(x: rect.minX + br + cs * 0.11, y: rect.maxY - br - cs * 0.11)
                let badge = Self.notchedRect(CGRect(x: badgeCenter.x - br, y: badgeCenter.y - br, width: br * 2, height: br * 2), notch: 2)
                context.fill(badge, with: .color(process.accent))
                context.stroke(badge, with: .color(Color.white), lineWidth: 1.2)
                context.draw(Text("\(step)").font(.system(size: br * 1.02, weight: .heavy)).foregroundColor(.white),
                             at: badgeCenter)
            }
            if overlay.ghostUnconnected {
                drawUnpluggedPlug(context, at: CGPoint(x: rect.minX, y: rect.midY), size: max(cs * 0.5, 8))
            }
        }
        if overlay.connectEndRect != nil || overlay.connectKnob != nil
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

    private func drawConnectOverlay(_ context: GraphicsContext, overlay: FloorEditOverlay, geometry g: FloorGridGeometry) {
        let cs = g.cellSize
        if let end = overlay.connectEndRect {
            let rect = g.rect(center: end.center, width: end.width, depth: end.depth).insetBy(dx: -2, dy: -2)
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
            context.stroke(line, with: .color(Self.connectColor(overlay.connectTone)),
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

    /// つまみ 1 個（画面座標の中心）：角欠きソケットに白い縁と link のアイコン
    private func drawConnectKnob(_ context: GraphicsContext, at center: CGPoint) {
        let r = Self.connectKnobDiameter / 2
        let circle = Self.notchedRect(CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2), notch: 3)
        context.fill(circle, with: .color(Self.pixelOutline))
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
        drawPixelBox(context, rect, fill: Self.connectColor(tag.tone), edge: 1, notched: true)
        context.draw(resolved, at: CGPoint(x: rect.midX, y: rect.midY))
    }

    /// P5 スプライト描画（design/redesign-1.0.md §5）
    /// 本体はフットプリント矩形に下端アンカーで重ね、設置面の幅と高さに収める。
    /// 可動部（プラテン）は processing（ランプ緑）のときだけ、正円テクスチャを
    /// 楕円に潰してから回す。輪郭のシルエットは回転不変で、表面の模様だけが回る。
    /// ズーム 0.5 未満では LOD として回転を止める（§5.2）。
    private func drawSpriteTool(_ context: GraphicsContext, item: FloorDrawData.ToolItem, rect: CGRect,
                                sprite: EquipmentSpriteMeta, now: Double, zoom: CGFloat) {
        let front = sprite.orientations.front
        var base = context
        base.opacity = item.isStandby ? 0.48 : 1
        let drawRect = drawBody(base, sprite: sprite, rect: rect)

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

    @discardableResult
    private func drawBody(_ context: GraphicsContext, sprite: EquipmentSpriteMeta, rect: CGRect) -> CGRect {
        let body = sprite.orientations.front.body
        let aspect = CGFloat(body.pixelSize.height) / CGFloat(body.pixelSize.width)
        let width = min(rect.width * CGFloat(body.drawScale), rect.height / aspect)
        let target = CGRect(x: rect.midX - width / 2, y: rect.maxY - width * aspect,
                            width: width, height: width * aspect)
        context.draw(context.resolve(Image(body.image).interpolation(.none)), in: target)
        return target
    }

    /// 環境ドット絵の輪郭色（装置スプライトの #222636 相当）
    private static let pixelOutline = Color(red: 0.13, green: 0.15, blue: 0.21)

    // B案の床（v2free 段2。値と判断は design/v2free-stage2-log.md）
    /// 購入地の床 #bdc8c6（freelayout 検討書の B案床）
    private static let floorColor = Color(red: 0xBD / 255, green: 0xC8 / 255, blue: 0xC6 / 255)
    /// 購入済み区画どうしの内部目地 #aebbb8
    private static let floorJointColor = Color(red: 0xAE / 255, green: 0xBB / 255, blue: 0xB8 / 255)
    /// 目地の太さ（セル比。最低 1pt）
    private static let floorJointWidth: CGFloat = 0.04
    /// 建設中・拡大時のセル境界
    private static let floorGridColor = Color(red: 0x78 / 255, green: 0x88 / 255, blue: 0x87 / 255).opacity(0.22)
    /// 購入地の外周の継ぎ目（B案の側面色 #788887）と太さ（セル比。最低 1.5pt）
    private static let floorPerimeterColor = Color(red: 0x78 / 255, green: 0x88 / 255, blue: 0x87 / 255)
    private static let floorPerimeterWidth: CGFloat = 0.12
    /// 外周の内側に沿う明るい縁（B案の天板色 #f4f3eb）と太さ（セル比。最低 1pt）
    private static let floorLipColor = Color(red: 0xF4 / 255, green: 0xF3 / 255, blue: 0xEB / 255).opacity(0.75)
    private static let floorLipWidth: CGFloat = 0.06
    /// 買えない未購入地 #2e383b・買える未購入地 #46524f（外 pixelOutline #212636 より明るく、床よりずっと暗い）
    private static let unsoldGroundColor = Color(red: 0x2E / 255, green: 0x38 / 255, blue: 0x3B / 255)
    private static let addableGroundColor = Color(red: 0x46 / 255, green: 0x52 / 255, blue: 0x4F / 255)
    /// 占有面の基礎板 #b0bcb9（床より一段沈む）、内寄せ（セル比）、手前の影の厚み（セル比）
    private static let footprintPadColor = Color(red: 0xB0 / 255, green: 0xBC / 255, blue: 0xB9 / 255)
    private static let footprintPadInset: CGFloat = 0.02
    private static let footprintShadowDepth: CGFloat = 0.08
    /// 施設帯の地面 #8d9a98（段2 後半）。床 #bdc8c6 と同じ灰緑の色相で一段暗い屋外の舗装。
    /// 買える売地 #46524f よりずっと明るく、床の外周の継ぎ目 #788887 よりは少し明るい（北辺の継ぎ目が地面に溶けない）
    private static let facilityGroundColor = Color(red: 0x8D / 255, green: 0x9A / 255, blue: 0x98 / 255)
    /// 施設の建物の下のプレート #5b6866（旧 暗いオリーブ #455442）。地面より一段暗く、白い建物の輪郭を立てる
    private static let facilityPlateColor = Color(red: 0x5B / 255, green: 0x68 / 255, blue: 0x66 / 255)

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

    private static func selectionCorners(_ rect: CGRect, arm: CGFloat) -> Path {
        var path = Path()
        for dx: CGFloat in [-1, 1] {
            for dy: CGFloat in [-1, 1] {
                let x = dx > 0 ? rect.minX : rect.maxX
                let y = dy > 0 ? rect.minY : rect.maxY
                path.move(to: CGPoint(x: x + dx * arm, y: y))
                path.addLine(to: CGPoint(x: x, y: y))
                path.addLine(to: CGPoint(x: x, y: y + dy * arm))
            }
        }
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
        let bay = rect.insetBy(dx: rect.width * 0.20, dy: rect.height * 0.18)
        drawPixelBox(context, bay, fill: Self.pixelOutline, edge: edge)
        for i in 1...3 {
            let roller = CGRect(x: bay.minX + edge, y: bay.minY + CGFloat(i) * bay.height / 4,
                                width: bay.width - edge * 2, height: edge)
            context.fill(Path(roller), with: .color(Color.white.opacity(0.67)))
        }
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
        drawPixelBox(context, rect, fill: Color(red: 0.92, green: 0.72, blue: 0.39), edge: px, notched: true)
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

    /// 売地の小札（map-declutter §3.2・A10。標準・拡大の時）：購入済み区画と接する辺の中点に、「売地」だけの小さな札を
    /// 未購入区画の内側へ寄せて出す。字は max(cs×0.36, 8)pt、資金が足りれば黄、足りなければ灰。
    /// 接する辺が複数ある時は 北 → 西 → 東 → 南 の順で最初の 1 辺に付ける（1 区画に 1 枚）。
    /// v2free 段2：全景の価格つき大型看板（drawForSaleSign）と四隅の杭は廃止。価格はタップ時の購入確認で出す
    private func drawForSaleTag(_ context: GraphicsContext, coord: ParcelCoord, parcelRect rect: CGRect,
                                layout: FloorLayout, affordable: Bool, cellSize cs: CGFloat) {
        let fontSize = max(cs * 0.36, 8)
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
        let bodyLight = Color(red: 0.95, green: 0.96, blue: 0.87)
        let bodyMid = Color(red: 0.78, green: 0.85, blue: 0.83)
        let bodyDark = Color(red: 0.47, green: 0.60, blue: 0.62)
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
        context.fill(Path(plate), with: .color(Self.facilityPlateColor))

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

