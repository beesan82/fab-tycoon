import Foundation
import SwiftUI

/// 建設ドロワーの区分（ui-redesign §3.9）。rail は選んだ時点でレールモードへ入るので、ドロワーの面としては shop と同じに扱う
enum BuildDrawerTab: Hashable {
    case shop
    case storage
    case rail
}

/// 装置を置いた直後のフィードバック（§3.2）。接続状況とライン WPH の前後を View に渡す
struct PlacementFeedback: Equatable {
    let toolId: UUID
    let connected: Bool
    let lineWPHBefore: Double
    let lineWPHAfter: Double
    let at: Date
}

/// 建設（配置の確定）の対象（line-build U2・U3）。MapScene のゴーストの中身に対応する
enum BuildTarget: Equatable {
    /// 購入して置く
    case purchase(modelId: String)
    /// 倉庫から置く
    case stored(toolId: UUID)
    /// 設置中の装置を動かす（持ち上げ）
    case move(toolId: UUID)
}

/// 確定前のライブプレビュー（line-build U2・§4.4）。仮 state に装置と計画レールを足して
/// Engine.derived／Engine.layoutProblems で求めた値。WPH は理論値（搬送距離の影響は入らない）
struct BuildPreview: Equatable {
    /// 装置代（購入のときだけ。倉庫・移動は 0）
    let toolCostYen: Double
    /// 計画レールの新設セルの敷設費
    let railCostYen: Double
    let newRailCount: Int
    let process: ProcessType
    let lineWPHBefore: Double
    let lineWPHAfter: Double
    /// その装置の工程の工程歩留まり
    let yieldBefore: Double
    let yieldAfter: Double
    /// 検査装置のときだけ検出率
    let detectionBefore: Double?
    let detectionAfter: Double?
    /// 新しい装置に未接続（入口・出口）が無い
    let connected: Bool

    var totalCostYen: Double { toolCostYen + railCostYen }
}

/// レールだけの下書き（つなぐ、trackDRAG S1）のプレビュー。仮 state にレールを足して Engine.derived で求めた値
struct RailPlanPreview: Equatable {
    let newRailCount: Int
    let railCostYen: Double
    let lineWPHBefore: Double
    let lineWPHAfter: Double
}

/// まとめて確定（line-build U3）の結果
enum BuildOutcome: Equatable {
    case built(toolId: UUID)
    /// レールだけの確定（つなぐ・手動レール、trackDRAG S0）
    case railsOnly
    /// 総額（装置＋計画レール）が所持金を超える。何も変えていない
    case insufficientCash
    /// 置けない・敷けない。何も変えていない
    case failed
}

// 確定の記録 BuildRecord は Models/Engine.swift へ移した（trackDRAG S0。HeadlessCheck で検証するため）

/// 計画のキャッシュのキー：ゴーストの対象・セル・回転と、レイアウトの形が変わったかの目安（件数）
private struct BuildPlanKey: Equatable {
    let target: BuildTarget
    let origin: GridPoint
    let rotation: Int
    let railCount: Int
    let placedCount: Int
    let storedCount: Int
    let parcelCount: Int
    let nodeId: String
}

/// 「どこなら付くか」のキャッシュのキー（line-build 第2段c）：ゴーストの対象・回転・区画と、planKey と同じ件数の目安。
/// ゴーストの位置は入れない（区画の中の原点の集合なので、位置によらない）
private struct AttachableKey: Equatable {
    let target: BuildTarget
    let rotation: Int
    let parcel: ParcelCoord
    let railCount: Int
    let placedCount: Int
    let storedCount: Int
    let parcelCount: Int
    let nodeId: String
}

/// つなぐ計画のキャッシュのキー（trackDRAG S1 §2.4）：両端と、レイアウトの版（layoutRevision）・ノード
private struct ConnectPlanKey: Equatable {
    let from: LinePlanner.ConnectEnd
    let to: LinePlanner.ConnectEnd
    let layoutRevision: Int
    let nodeId: String
}

/// プレビューのキャッシュのキー：計画のキー＋敷くレール（自動レールの入切で変わる）
private struct BuildPreviewKey: Equatable {
    let plan: BuildPlanKey
    let rails: [RailCell]
}

/// ゲーム状態の保持・時間進行・セーブを担う。メインスレッドからのみ使う。
final class GameStore: ObservableObject {
    @Published var state: GameState
    @Published private(set) var derived: DerivedState
    @Published var offlineReport: OfflineReport?
    /// ショップの工程フィルタ（nil = 全て）
    @Published var shopProcessFilter: ProcessType?
    /// マップ上で選択中の装置。装置を選んだら下部カードは閉じる（同時に 1 枚、ui-redesign §5.1）
    @Published var selectedToolId: UUID? {
        didSet {
            if selectedToolId != nil, activeCard != nil { activeCard = nil }
        }
    }
    /// 下部カード（ui-redesign §5.1）。開いたら装置選択と FOUP 追跡を外す
    @Published var activeCard: MapCard? {
        didSet {
            guard activeCard != nil else { return }
            if selectedToolId != nil { selectedToolId = nil }
            if trackedLotId != nil { trackedLotId = nil }
        }
    }
    /// マップの操作状態。MapScene がゴーストの出入りと railMode の変化で書く
    @Published var mapMode: MapMode = .normal
    @Published var buildDrawerTab: BuildDrawerTab = .shop
    @Published var railMode: Bool = false
    // 以下 R2 の実行時状態（セーブには入れない）
    /// FOUP 追跡の対象ロット（§4.5）
    @Published var trackedLotId: UUID?
    /// 配置直後のフィードバック（§3.2）。MapScene の配置フラッシュが使う
    @Published var placementFeedback: PlacementFeedback?
    /// 表示中のバナー（ui-redesign §3.14）。表示時間は BannerView が管理する
    @Published private(set) var banner: Banner?
    /// このセッションでバナーに出た現場ノートの数（ドック「資料」のバッジ用）。資料室を開いたら 0
    @Published private(set) var sessionFieldNoteCount: Int = 0
    /// 確定の記録のスタック（trackDRAG S0、最大 buildStackLimit 段）。末尾が最新。セーブには入れない。
    /// スタック外の編集の後は照合（pruneBuildStack）で、戻せなくなった段とそれより古い段を捨てる
    @Published private(set) var buildStack: [BuildRecord] = []
    static let buildStackLimit = 20
    /// レイアウトが変わるたびに 1 進める（計画のキャッシュのキーに使う。invalidatePlanningCaches）
    private(set) var layoutRevision = 0
    /// 最後に計算したライブプレビュー（ゴーストのドラッグ中は計算せず、これを薄く出す）
    private(set) var lastBuildPreview: BuildPreview?
    /// 自動レールの計画とプレビューのキャッシュ（ゴーストのセル＋回転をキーに 1 件だけ。§4.4・§6 U2）
    /// 計画には、背骨の戻り側のセル（プレビューの描き分け用。第2段c）も一緒に持つ
    private var detourCache: (key: BuildPlanKey, plan: LinePlanner.DetourPlan, spineReturnCells: Set<GridPoint>)?
    private var previewCache: (key: BuildPreviewKey, preview: BuildPreview?)?
    /// 未開区画で計画が立つセル（第2段c「どこなら付くか」）のキャッシュ。対象・回転・区画ごとに数件だけ持つ
    private var attachableCache: [(key: AttachableKey, cells: Set<GridPoint>)] = []
    private static let attachableCacheLimit = 8
    /// つなぐ計画のキャッシュ（trackDRAG S1 §2.4）。指を往復させても同じ終点は計算し直さない。古いものから捨てる
    private var connectCache: [(key: ConnectPlanKey, plan: LinePlanner.ConnectPlan)] = []
    private static let connectCacheLimit = 16
    /// 直前に実際に計算した（キャッシュに無かった）つなぐ計画の所要秒。MapScene の間引き（50ms 超なら 100ms 待つ）に使う
    private(set) var lastConnectPlanSeconds: Double = 0

    static let tickInterval: TimeInterval = 0.25
    static let maxTickDelta: TimeInterval = 2
    static let autosaveInterval: TimeInterval = 5
    static let offlineThreshold: TimeInterval = 60

    /// 起動時に読み込んだセーブの元の schemaVersion（新規開始・読み込み失敗時は nil）
    private(set) var loadedOriginalVersion: Int?

    private var saveManager: SaveManager
    private var timer: Timer?
    private var lastTick: Date
    private var lastSave: Date
    /// 直前の評価時点でライン寸断があったか（「ライン成立」の遷移検出用）
    private var hadLineBreak: Bool
    /// 表示待ちのバナー（最大 bannerQueueLimit 件）
    private var bannerQueue: [Banner] = []
    /// 直前の評価時点の達成済みマイルストーンと完了研究（バナー用の差分検出）
    private var knownMilestoneIds: Set<String>
    private var knownResearchIds: Set<String>

    static let bannerQueueLimit = 4

    init(saveManager: SaveManager = SaveManager()) {
        var manager = saveManager
        let now = Date()
        var loaded: GameState
        var report: OfflineReport?
        let saved = manager.load()
        self.saveManager = manager
        loadedOriginalVersion = manager.lastLoadedOriginalVersion
        if let saved {
            loaded = saved
            // 研究・補助金の審査は実時間で進むので、不在中に期限が来た分を先に精算する
            let settledResearchId = Engine.settleResearchIfDue(state: &loaded, now: now)
            Engine.settleSubsidyIfDue(state: &loaded, now: now)
            let elapsed = now.timeIntervalSince(saved.lastSavedAt)
            if elapsed > Self.offlineThreshold {
                report = Self.advanceOffline(state: &loaded, elapsedRealSeconds: elapsed)
                // S3：不在中に完了した研究をおかえりシートに出す
                report?.completedResearchId = settledResearchId
            }
            if settledResearchId != nil {
                NotificationScheduler.cancelResearchCompletion()
            }
        } else {
            loaded = GameState.initial(now: now)
        }
        // S2：段 3・4 の途中でアップデートした既存セーブは基準値の記録が無いので、この時点の値で取り直す
        // （そこから改めて達成が必要。段 5 以後・段 0〜2 のセーブには触らない）
        Engine.ensureTutorialBaselineForLoadedSave(state: &loaded)
        state = loaded
        derived = Engine.derived(state: loaded)
        offlineReport = report
        lastTick = now
        lastSave = now
        hadLineBreak = Self.containsLineBreak(Engine.layoutProblems(state: loaded))
        knownMilestoneIds = Set(loaded.stats.achievedMilestones.keys)
        knownResearchIds = loaded.research.completedIds
        // S3：起動した＝戻ってきたので放置上限の通知は消す（起動時は scenePhase の .active が来ないため、ここでも消す）。
        // 研究が進行中なら完了通知を予約し直す
        NotificationScheduler.cancelOfflineCap()
        rescheduleResearchNotification()
        start()
    }

    deinit {
        timer?.invalidate()
    }

    // MARK: 時間進行

    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.tickInterval, repeats: true) { [weak self] _ in
            self?.step()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func step() {
        let now = Date()
        let dt = min(max(now.timeIntervalSince(lastTick), 0), Self.maxTickDelta)
        lastTick = now
        guard dt > 0 else { return }
        let eventsBefore = activeMarketEventIds
        Engine.tick(state: &state, dtRealSeconds: dt)
        if Engine.settleResearchIfDue(state: &state, now: now) != nil {
            // 起動中の完了は既存のバナーで伝わるので、通知は予約中・配信済みとも消す（S3）
            NotificationScheduler.cancelResearchCompletion()
        }
        refresh()
        evaluateR2AfterTick()
        detectMarketEventChanges(before: eventsBefore)
        if now.timeIntervalSince(lastSave) >= Self.autosaveInterval {
            save()
        }
    }

    func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .active:
            let now = Date()
            let gap = now.timeIntervalSince(lastTick)
            // 不在中に期限が来た研究・補助金を、オフライン進行より先に精算する
            let settledResearchId = Engine.settleResearchIfDue(state: &state, now: now)
            Engine.settleSubsidyIfDue(state: &state, now: now)
            // S3：戻ってきたので放置上限の通知は消す。研究の精算があれば完了通知も消す
            NotificationScheduler.cancelOfflineCap()
            if settledResearchId != nil {
                NotificationScheduler.cancelResearchCompletion()
            }
            let eventsBefore = activeMarketEventIds
            if gap > Self.offlineThreshold {
                var report = Self.advanceOffline(state: &state, elapsedRealSeconds: gap)
                // S3：不在中に完了した研究をおかえりシートに出す
                report.completedResearchId = settledResearchId
                offlineReport = report
            } else if gap > 0 {
                // 短い中断は通常速度でそのまま追いつく
                Engine.tick(state: &state, dtRealSeconds: gap)
            }
            lastTick = now
            refresh()
            evaluateR2AfterTick()
            detectMarketEventChanges(before: eventsBefore)
            start()
        case .background:
            stop()
            save()
            // S3：ラインが動いている時だけ、放置上限に達する時刻で通知を予約する
            if NotificationScheduler.isEnabled && derived.lineWPH > 0 {
                NotificationScheduler.scheduleOfflineCap(at: Date().addingTimeInterval(Engine.offlineCapSeconds(state: state)))
            }
        case .inactive:
            break
        @unknown default:
            break
        }
    }

    func save() {
        let now = Date()
        state.lastSavedAt = now
        lastSave = now
        do {
            try saveManager.save(state)
        } catch {
            print("[GameStore] save failed: \(error)")
        }
    }

    private func refresh() {
        derived = Engine.derived(state: state)
    }

    // MARK: R2 の tick 後評価

    /// tick（または復帰時の追いつき）の refresh() 後に呼ぶ。現場ノート・ミッション・ライン成立・目標達成・研究完了を判定する
    private func evaluateR2AfterTick() {
        // (a)「初めて」判定の補助メモを更新
        Engine.updateFieldNoteMemo(state: &state, derived: derived)

        // (b) 現場ノートの配信：バナーに出ている・待っている間は次を出さない。
        // 1 回の評価で最大 1 件、出した時点で既読扱い（§4.3。積んだ時点＝出した時点とみなす）
        if !bannerPending(where: Self.isFieldNote) {
            if let noteId = nextFieldNoteToShow() {
                enqueue(.fieldNote(id: noteId))
                markFieldNoteSeen(noteId)
                sessionFieldNoteCount += 1
            }
        }

        // (c) ミッション自動進行：状態判定で満たされている段を連続で進める
        while state.stats.tutorialStep < 5,
              Engine.tutorialStepSatisfied(state: state, step: state.stats.tutorialStep) {
            state.stats.tutorialStep += 1
        }

        // (d) ライン成立の検出：寸断「あり → なし」の遷移でバナーを出す
        let hasLineBreak = Self.containsLineBreak(layoutProblems)
        if hadLineBreak && !hasLineBreak {
            enqueue(.info("ライン成立！", isError: false))
        }
        hadLineBreak = hasLineBreak

        // (e) 目標達成・研究完了：前回評価との差分をカタログ順でバナーへ
        let achieved = Set(state.stats.achievedMilestones.keys)
        for spec in Catalog.milestones where achieved.contains(spec.id) && !knownMilestoneIds.contains(spec.id) {
            enqueue(.milestone(id: spec.id))
        }
        knownMilestoneIds = achieved
        let completed = state.research.completedIds
        for spec in Catalog.research where completed.contains(spec.id) && !knownResearchIds.contains(spec.id) {
            enqueue(.researchDone(id: spec.id))
        }
        knownResearchIds = completed
    }

    /// 次にトーストへ出す現場ノート。追跡中ロットのリエントラントを最優先し、次に Engine の判定の先頭
    private func nextFieldNoteToShow() -> String? {
        // fn.reentrant は追跡対象が GameStore にあるため、Engine ではなくここで判定する
        let reentrantId = "fn.reentrant"
        if let lotId = trackedLotId,
           !state.stats.seenFieldNoteIds.contains(reentrantId),
           let progress = Engine.lotProgress(state: state, lotId: lotId),
           progress.passNumber >= 2 {
            return reentrantId
        }
        return Engine.pendingFieldNotes(state: state, derived: derived).first
    }

    // MARK: 市場イベントの通知

    private var activeMarketEventIds: Set<String> {
        Set(state.market.activeEvents.map(\.specId))
    }

    /// tick 前のイベント集合と比べ、開始・終了をバナーへ積む（開始が先、それぞれカタログ順）
    private func detectMarketEventChanges(before: Set<String>) {
        let after = activeMarketEventIds
        let started = after.subtracting(before)
        let ended = before.subtracting(after)
        for spec in Catalog.marketEvents where started.contains(spec.id) {
            enqueue(.marketStart(specId: spec.id))
        }
        for spec in Catalog.marketEvents where ended.contains(spec.id) {
            enqueue(.marketEnd(specId: spec.id))
        }
    }

    // MARK: バナー（ui-redesign §3.14）

    /// バナーを積む。同じ内容が表示中・待ち中なら積まない。
    /// 待ちが bannerQueueLimit を超えたら marketEnd から捨て、無ければいちばん古い待ちを捨てる
    func enqueue(_ item: Banner) {
        guard banner != item, !bannerQueue.contains(item) else { return }
        if banner == nil {
            banner = item
            return
        }
        bannerQueue.append(item)
        while bannerQueue.count > Self.bannerQueueLimit {
            if let index = bannerQueue.firstIndex(where: Self.isMarketEnd) {
                bannerQueue.remove(at: index)
            } else {
                bannerQueue.removeFirst()
            }
        }
    }

    /// 表示中のバナーを閉じ、待ちがあれば次を出す
    func dismissBanner() {
        banner = bannerQueue.isEmpty ? nil : bannerQueue.removeFirst()
    }

    private func bannerPending(where match: (Banner) -> Bool) -> Bool {
        (banner.map(match) ?? false) || bannerQueue.contains(where: match)
    }

    private static func isFieldNote(_ item: Banner) -> Bool {
        if case .fieldNote = item { return true }
        return false
    }

    private static func isMarketEnd(_ item: Banner) -> Bool {
        if case .marketEnd = item { return true }
        return false
    }

    /// 資料室を開いたらドック「資料」のバッジ（このセッションで出た現場ノート）を 0 に戻す
    func resetSessionFieldNoteCount() {
        guard sessionFieldNoteCount != 0 else { return }
        sessionFieldNoteCount = 0
    }

    // MARK: 目標・クイックチップ（ui-redesign §3.2・§3.3）

    /// 目標ストリップの表示内容。ミッション段 0〜4 → 次のマイルストーン → 全達成
    var goal: GoalDisplay {
        let step = state.stats.tutorialStep
        if (0...4).contains(step) {
            return .mission(step: step)
        }
        if let spec = Engine.nextMilestone(state: state) {
            return .milestone(id: spec.id, title: spec.title,
                              progress: Engine.milestoneProgress(state: state, derived: derived, spec: spec))
        }
        return .allDone
    }

    /// いまできる操作を §3.3 の優先順で並べる（View は先頭 3 件だけ出す）
    var quickActions: [QuickAction] {
        var actions: [QuickAction] = []
        let fab = state.fab
        if let grant = Engine.emergencyGrantYen(state: state) {
            actions.append(.emergencySubsidy(grant))
        }
        if simDeadlocked {
            actions.append(.deadlock)
        }
        if state.activeExcursion != nil {
            actions.append(.excursion(lossPt: derived.excursionYieldLoss * 100))
        }
        if !fab.autoSellEnabled && fab.inventoryChips >= 1 {
            actions.append(.sell(valueYen: Engine.inventorySaleValueYen(state: state, priceYen: derived.currentPriceYen),
                                 nearFull: fab.inventoryChips / Engine.inventoryCap >= 0.9))
        }
        if Engine.canApplySubsidy(state: state) {
            actions.append(.subsidy(Engine.subsidyCapYen(state: state)))
        }
        if state.research.hasUnseenCompletion {
            actions.append(.research(completed: true))
        } else if state.research.inProgressId == nil,
                  Catalog.research.contains(where: { Engine.canStartResearch(state: state, researchId: $0.id) }) {
            actions.append(.research(completed: false))
        }
        // 律速への増設は機種ごとに派生状態を作り直すので重い。表示は先頭 3 件だけなので、埋まっていれば評価しない
        if actions.count < 3, let buy = bottleneckPurchase() {
            actions.append(buy)
        }
        return actions
    }

    /// 律速工程の機種のうち、いま買えて、足すとライン WPH が上がる最安の機種
    private func bottleneckPurchase() -> QuickAction? {
        guard let process = derived.bottleneck else { return nil }
        let lineWPH = derived.lineWPH
        let candidates = Catalog.equipment
            .filter { $0.process == process && Engine.buyBlockReason(state: state, modelId: $0.id) == nil }
            .map { (model: $0, price: Engine.purchasePriceYen(state: state, model: $0)) }
            .sorted { $0.price < $1.price }
        for candidate in candidates
        where Engine.lineWPHAfterAdding(state: state, modelId: candidate.model.id) > lineWPH {
            return .buyBottleneck(process, modelId: candidate.model.id, priceYen: candidate.price)
        }
        return nil
    }

    private static func containsLineBreak(_ problems: [LayoutProblem]) -> Bool {
        problems.contains { problem in
            if case .lineBreak = problem { return true }
            return false
        }
    }

    /// オフライン進行（§1.8 のハイブリッド方式）。詰め替えは Engine.offlineProgress の 1 か所にまとめた（S3）
    private static func advanceOffline(state: inout GameState, elapsedRealSeconds: Double) -> OfflineReport {
        Engine.offlineProgress(state: &state, elapsedRealSeconds: elapsedRealSeconds)
    }

    // MARK: ローカル通知（S3、design §2.3.1）

    /// 進行中の研究の完了通知を予約し直す（設定で通知がオンの時だけ）。研究は実時間で進むので、
    /// 開始時刻＋所要時間がそのまま完了時刻。進行中が無ければ何もしない（取り消しは精算・新規開始で行う）
    func rescheduleResearchNotification() {
        guard NotificationScheduler.isEnabled,
              let id = state.research.inProgressId,
              let spec = Catalog.research(id: id),
              let startedAt = state.research.inProgressStartedAt
        else { return }
        NotificationScheduler.scheduleResearchCompletion(name: spec.name,
                                                         at: startedAt.addingTimeInterval(spec.durationSeconds))
    }

    // MARK: ライン状態

    var layoutProblems: [LayoutProblem] { Engine.layoutProblems(state: state) }

    var simDeadlocked: Bool { Engine.isSimDeadlocked(state: state) }

    // MARK: アクション

    @discardableResult
    func buy(_ modelId: String) -> Bool {
        let ok = Engine.buy(state: &state, modelId: modelId)
        // 自動配置で装置が増える（スタック外の編集）
        invalidatePlanningCaches()
        pruneBuildStack()
        refresh()
        return ok
    }

    @discardableResult
    func buyAndPlace(modelId: String, origin: GridPoint, rotation: Int) -> Bool {
        let placedBefore = Set(state.fab.placed.map(\.id))
        let wphBefore = derived.lineWPH
        let ok = Engine.buyAndPlace(state: &state, modelId: modelId, origin: origin, rotation: rotation)
        invalidatePlanningCaches()
        pruneBuildStack()
        refresh()
        // 新規インスタンスは配置前後の id 集合の差分で特定する
        if ok, let newId = state.fab.placed.map(\.id).first(where: { !placedBefore.contains($0) }) {
            recordPlacementFeedback(toolId: newId, lineWPHBefore: wphBefore)
        }
        return ok
    }

    @discardableResult
    func upgrade(_ instanceId: UUID) -> Bool {
        let ok = Engine.upgrade(state: &state, instanceId: instanceId)
        // 改良した装置の購入の段は「倉庫へ」に落ちる（段は捨てない。照合は揃えて呼ぶ）
        pruneBuildStack()
        refresh()
        return ok
    }

    @discardableResult
    func sellEquipment(_ instanceId: UUID) -> Bool {
        let ok = Engine.sellEquipment(state: &state, instanceId: instanceId)
        invalidatePlanningCaches()
        pruneBuildStack()
        refresh()
        return ok
    }

    @discardableResult
    func detachEquipment(_ instanceId: UUID) -> Bool {
        let ok = Engine.detachEquipment(state: &state, instanceId: instanceId)
        invalidatePlanningCaches()
        pruneBuildStack()
        refresh()
        return ok
    }

    @discardableResult
    func attachEquipment(_ instanceId: UUID) -> Bool {
        let ok = Engine.attachEquipment(state: &state, instanceId: instanceId)
        invalidatePlanningCaches()
        pruneBuildStack()
        refresh()
        return ok
    }

    @discardableResult
    func expandFab() -> Bool {
        let ok = Engine.expandFab(state: &state)
        refresh()
        return ok
    }

    func toggleAutoSell() {
        state.fab.autoSellEnabled.toggle()
        refresh()
    }

    @discardableResult
    func sellAllInventory() -> Double {
        let revenue = Engine.sellInventory(state: &state, priceYen: derived.currentPriceYen)
        refresh()
        return revenue
    }

    @discardableResult
    func switchProduct(_ productId: String) -> Bool {
        let ok = Engine.switchProduct(state: &state, productId: productId)
        refresh()
        return ok
    }

    @discardableResult
    func switchNode(_ nodeId: String, mode: NodeSwitchMode) -> Bool {
        let ok = Engine.requestNodeSwitch(state: &state, toNodeId: nodeId, mode: mode)
        // 即時切替は装置のポートを作り直す（スタック外の編集）
        invalidatePlanningCaches()
        pruneBuildStack()
        refresh()
        return ok
    }

    func cancelNodeSwitch() {
        Engine.cancelNodeSwitch(state: &state)
        refresh()
    }

    // MARK: 配置編集

    @discardableResult
    func placeStoredTool(toolId: UUID, origin: GridPoint, rotation: Int) -> Bool {
        let wphBefore = derived.lineWPH
        let ok = Engine.placeStoredTool(state: &state, toolId: toolId, origin: origin, rotation: rotation)
        invalidatePlanningCaches()
        pruneBuildStack()
        refresh()
        if ok {
            recordPlacementFeedback(toolId: toolId, lineWPHBefore: wphBefore)
        }
        return ok
    }

    /// 配置成功直後に呼ぶ（refresh() 後）。接続状況と WPH の前後を記録する（§3.2）
    private func recordPlacementFeedback(toolId: UUID, lineWPHBefore: Double) {
        let connected = !layoutProblems.contains { problem in
            switch problem {
            case .unconnectedInput(let id, _), .unconnectedOutput(let id, _):
                return id == toolId
            case .lineBreak:
                return false
            }
        }
        placementFeedback = PlacementFeedback(
            toolId: toolId,
            connected: connected,
            lineWPHBefore: lineWPHBefore,
            lineWPHAfter: derived.lineWPH,
            at: Date()
        )
        if let placementFeedback {
            enqueue(.placement(placementFeedback))
        }
    }

    func clearPlacementFeedback() {
        placementFeedback = nil
    }

    @discardableResult
    func movePlacedTool(toolId: UUID, origin: GridPoint, rotation: Int) -> Bool {
        let ok = Engine.movePlacedTool(state: &state, toolId: toolId, origin: origin, rotation: rotation)
        invalidatePlanningCaches()
        pruneBuildStack()
        refresh()
        return ok
    }

    @discardableResult
    func rotatePlacedTool(toolId: UUID) -> Bool {
        let ok = Engine.rotatePlacedTool(state: &state, toolId: toolId)
        invalidatePlanningCaches()
        pruneBuildStack()
        refresh()
        return ok
    }

    @discardableResult
    func removePlacedToolToStorage(toolId: UUID) -> Bool {
        let ok = Engine.removePlacedToolToStorage(state: &state, toolId: toolId)
        invalidatePlanningCaches()
        pruneBuildStack()
        refresh()
        return ok
    }

    @discardableResult
    func setRail(cell: RailCell) -> Bool {
        let ok = Engine.setRail(state: &state, cell: cell)
        invalidatePlanningCaches()
        pruneBuildStack()
        refresh()
        return ok
    }

    @discardableResult
    func removeRail(at point: GridPoint) -> Bool {
        let ok = Engine.removeRail(state: &state, at: point)
        invalidatePlanningCaches()
        pruneBuildStack()
        refresh()
        return ok
    }

    // MARK: ライン作り（design/line-build-redesign-2026-12-05.md §5・§6 U2／U3／U6）

    /// 購入ゴーストの仮 id（計画・プレビューの仮 state の中だけで使う）
    private static let probeToolId = UUID()

    /// 配置・レール・装置が変わった：計画・プレビュー・付く場所のキャッシュを捨て、layoutRevision を進める
    /// （旧 didEditLayout の前半。trackDRAG S0 §1.6）
    private func invalidatePlanningCaches() {
        detourCache = nil
        previewCache = nil
        attachableCache.removeAll()
        connectCache.removeAll()
        layoutRevision &+= 1
    }

    /// スタック外の編集の後に呼ぶ：戻せなくなった段とそれより古い段を捨てる（Engine.prunedBuildStack。§1.6）。
    /// tick では呼ばない（期限切れ・補助金で変わるのは「全額返金か倉庫か」だけで、段は捨てない）
    private func pruneBuildStack() {
        guard !buildStack.isEmpty else { return }
        let pruned = Engine.prunedBuildStack(state: state, stack: buildStack)
        if pruned.count != buildStack.count { buildStack = pruned }
    }

    /// 確定の記録を積む。空の記録は積まない。上限を超えたら最も古い段を捨てる
    private func pushBuild(_ record: BuildRecord) {
        guard !record.isEmpty else { return }
        buildStack.append(record)
        if buildStack.count > Self.buildStackLimit {
            buildStack.removeFirst(buildStack.count - Self.buildStackLimit)
        }
    }

    private func planKey(_ target: BuildTarget, origin: GridPoint, rotation: Int) -> BuildPlanKey {
        BuildPlanKey(target: target, origin: origin, rotation: rotation,
                     railCount: state.fab.layout?.rails.count ?? 0,
                     placedCount: state.fab.placed.count,
                     storedCount: state.fab.storedEquipment.count,
                     parcelCount: state.fab.layout?.parcels.count ?? 0,
                     nodeId: state.fab.currentNodeId)
    }

    /// ゴーストの装置を origin・rotation に置いたコピーと、それ以外の設置中の装置。置けなければ nil
    private func buildCandidate(_ target: BuildTarget, origin: GridPoint, rotation: Int)
        -> (tool: ToolInstance, others: [ToolInstance], layout: FloorLayout)? {
        guard let source = buildSource(target) else { return nil }
        guard let placed = source.layout.placed(source.base, origin: origin, rotation: rotation, among: source.others)
        else { return nil }
        return (placed, source.others, source.layout)
    }

    /// ゴーストの装置（位置を決める前）と、それ以外の設置中の装置
    private func buildSource(_ target: BuildTarget)
        -> (base: ToolInstance, others: [ToolInstance], layout: FloorLayout)? {
        guard let layout = state.fab.layout else { return nil }
        let installed = Engine.installedTools(state: state)
        let base: ToolInstance
        switch target {
        case .purchase(let modelId):
            base = ToolInstance(instance: EquipmentInstance(id: Self.probeToolId, modelId: modelId))
        case .stored(let toolId):
            guard let instance = state.fab.storedEquipment.first(where: { $0.id == toolId }) else { return nil }
            base = ToolInstance(instance: instance)
        case .move(let toolId):
            guard let tool = installed.first(where: { $0.id == toolId }) else { return nil }
            base = tool
        }
        let others = installed.filter { $0.id != base.id }
        return (base, others, layout)
    }

    /// U1：ゴーストの位置での自動レールの計画（LinePlanner.plan）。ゴーストのセル＋回転をキーに 1 件だけキャッシュする
    func detourPlan(target: BuildTarget, origin: GridPoint, rotation: Int) -> LinePlanner.DetourPlan {
        detourPlanDetail(target: target, origin: origin, rotation: rotation).plan
    }

    /// detourPlan の本体（第2段c）。計画が背骨の時は、その新設セルのうち戻り側のセルも返す（プレビューの描き分け用）。
    /// キャッシュは detourPlan と共用（1 件）
    func detourPlanDetail(target: BuildTarget, origin: GridPoint, rotation: Int)
        -> (plan: LinePlanner.DetourPlan, spineReturnCells: Set<GridPoint>) {
        let key = planKey(target, origin: origin, rotation: rotation)
        if let cached = detourCache, cached.key == key { return (cached.plan, cached.spineReturnCells) }
        var plan = LinePlanner.DetourPlan.notFound
        var returnCells = Set<GridPoint>()
        if let candidate = buildCandidate(target, origin: origin, rotation: rotation) {
            let result = LinePlanner.planWithSpine(tool: candidate.tool, layout: candidate.layout,
                                                   others: candidate.others,
                                                   nodeId: state.fab.currentNodeId,
                                                   lithoClass: Engine.topLithoClass(state: state) ?? .duvDry)
            plan = result.plan
            returnCells = result.spineReturnCells
        }
        detourCache = (key, plan, returnCells)
        return (plan, returnCells)
    }

    /// 第2段c「どこなら付くか」：未開区画 parcel の中で、ゴーストを rotation で置くと自動レールの計画が立つ原点の
    /// フットプリントの和集合（LinePlanner.attachableOrigins。判定は plan が notFound でないことと同じ）。
    /// ゴーストの位置によらないので、対象・回転・区画（＋レイアウトの件数の目安）をキーに持っておき、
    /// ドラッグのたび・フレームごとには計算しない。配置・レール・装置の編集で捨てる（invalidatePlanningCaches）
    func attachableCells(target: BuildTarget, rotation: Int, parcel: ParcelCoord) -> Set<GridPoint> {
        let key = AttachableKey(target: target, rotation: rotation, parcel: parcel,
                                railCount: state.fab.layout?.rails.count ?? 0,
                                placedCount: state.fab.placed.count,
                                storedCount: state.fab.storedEquipment.count,
                                parcelCount: state.fab.layout?.parcels.count ?? 0,
                                nodeId: state.fab.currentNodeId)
        if let cached = attachableCache.first(where: { $0.key == key }) { return cached.cells }
        var cells = Set<GridPoint>()
        if let source = buildSource(target) {
            let origins = LinePlanner.attachableOrigins(tool: source.base, rotation: rotation, parcel: parcel,
                                                        layout: source.layout, others: source.others,
                                                        nodeId: state.fab.currentNodeId,
                                                        lithoClass: Engine.topLithoClass(state: state) ?? .duvDry)
            let size = FloorLayout.footprintSize(modelId: source.base.modelId, rotation: rotation)
            for origin in origins {
                cells.formUnion(FloorLayout.cells(origin: origin, size: size))
            }
        }
        if attachableCache.count >= Self.attachableCacheLimit { attachableCache.removeFirst() }
        attachableCache.append((key: key, cells: cells))
        return cells
    }

    /// 確定ボタンの総額の内訳：装置代（購入だけ）と、計画レールの新設セルの敷設費
    func buildCost(target: BuildTarget?, rails: [RailCell]) -> (toolYen: Double, railYen: Double, newRailCount: Int) {
        let existing = state.fab.layout?.railIndex ?? [:]
        let newCount = Set(rails.filter { existing[$0.point] == nil }.map { $0.point }).count
        var toolYen = 0.0
        if case .purchase(let modelId)? = target, let model = Catalog.model(id: modelId) {
            toolYen = Engine.purchasePriceYen(state: state, model: model)
        }
        return (toolYen, Double(newCount) * Engine.railCellCostYen, newCount)
    }

    /// U2：ライブプレビュー。state のコピーに装置と計画レールを足した仮 state で Engine.derived と
    /// Engine.layoutProblems を呼ぶ（Engine.derived は未接続を集計から外すので、つながらない位置なら変化なしになる）。
    /// 結果はゴーストのセル＋回転（＋計画レール）をキーに 1 件だけ持つ。置けない位置なら nil
    func buildPreview(target: BuildTarget, origin: GridPoint, rotation: Int, rails: [RailCell]) -> BuildPreview? {
        let key = BuildPreviewKey(plan: planKey(target, origin: origin, rotation: rotation), rails: rails)
        if let cached = previewCache, cached.key == key { return cached.preview }
        let preview = makeBuildPreview(target: target, origin: origin, rotation: rotation, rails: rails)
        previewCache = (key, preview)
        if let preview { lastBuildPreview = preview }
        return preview
    }

    private func makeBuildPreview(target: BuildTarget, origin: GridPoint, rotation: Int,
                                  rails: [RailCell]) -> BuildPreview? {
        guard let candidate = buildCandidate(target, origin: origin, rotation: rotation),
              let model = Catalog.model(id: candidate.tool.modelId)
        else { return nil }
        let allTools = candidate.others + [candidate.tool]
        var layout = candidate.layout
        for cell in rails {
            guard layout.setRail(cell, among: allTools) else { return nil }
        }
        var trial = state
        trial.fab.layout = layout
        trial.fab.placed = allTools
        if case .stored(let toolId) = target {
            trial.fab.storedEquipment.removeAll { $0.id == toolId }
        }
        let after = Engine.derived(state: trial)
        let toolId = candidate.tool.id
        let connected = !Engine.layoutProblems(state: trial).contains { problem in
            switch problem {
            case .unconnectedInput(let id, _), .unconnectedOutput(let id, _):
                return id == toolId
            case .lineBreak:
                return false
            }
        }
        let process = model.process
        let cost = buildCost(target: target, rails: rails)
        let isInspection = process == .inspection
        return BuildPreview(toolCostYen: cost.toolYen,
                            railCostYen: cost.railYen,
                            newRailCount: cost.newRailCount,
                            process: process,
                            lineWPHBefore: derived.lineWPH,
                            lineWPHAfter: after.lineWPH,
                            yieldBefore: derived.processYields[process] ?? 0,
                            yieldAfter: after.processYields[process] ?? 0,
                            detectionBefore: isInspection ? derived.detectionRate : nil,
                            detectionAfter: isInspection ? after.detectionRate : nil,
                            connected: connected)
    }

    /// U3：まとめて確定（§5.1-4）。総額（装置＋計画レールの新設セル）が所持金に収まることを先に確かめ、
    /// 計画レールを Engine.setRail で敷き、装置を Engine.buyAndPlace（倉庫は placeStoredTool、移動は movePlacedTool）で置く。
    /// 全部を作業用のコピーの上で行い、どこかで失敗したらコピーを捨てる（state は何も変わらない）。
    /// 1 回の関数呼び出しの中で完結するので tick は割り込まない。学習のフック（現場ノートの記録・railCellsBuilt）は
    /// 既存の Engine API を通すので従来どおり成立する
    @discardableResult
    func buildAndConnect(target: BuildTarget, origin: GridPoint, rotation: Int, rails: [RailCell]) -> BuildOutcome {
        commit(target: target, origin: origin, rotation: rotation, rails: rails, kind: .placement)
    }

    /// レールだけの確定（trackDRAG S0。S1 のつなぐ・S2 の手動レールが使う）。総額が所持金を超えれば何も変えない
    @discardableResult
    func commitRailPlan(rails: [RailCell], kind: BuildRecord.Kind) -> BuildOutcome {
        commit(target: nil, origin: nil, rotation: 0, rails: rails, kind: kind)
    }

    // MARK: つなぐドラッグ（trackDRAG S1、design/connect-drag-plan-2026-12-07.md §2）

    private func connectKey(from: LinePlanner.ConnectEnd, to: LinePlanner.ConnectEnd) -> ConnectPlanKey {
        ConnectPlanKey(from: from, to: to, layoutRevision: layoutRevision, nodeId: state.fab.currentNodeId)
    }

    /// その両端の計画がキャッシュにあるか（あれば connectionPlan はすぐ返る。MapScene の間引きの判断に使う）
    func hasConnectionPlan(from: LinePlanner.ConnectEnd, to: LinePlanner.ConnectEnd) -> Bool {
        let key = connectKey(from: from, to: to)
        return connectCache.contains { $0.key == key }
    }

    /// 2 点間の計画と判定（LinePlanner.planConnection）。キー (from, to, layoutRevision, nodeId) で 16 件まで持つ
    func connectionPlan(from: LinePlanner.ConnectEnd, to: LinePlanner.ConnectEnd) -> LinePlanner.ConnectPlan {
        let key = connectKey(from: from, to: to)
        if let cached = connectCache.first(where: { $0.key == key }) { return cached.plan }
        let started = Date()
        let plan: LinePlanner.ConnectPlan
        if let layout = state.fab.layout {
            plan = LinePlanner.planConnection(from: from, to: to, layout: layout,
                                              tools: Engine.installedTools(state: state),
                                              nodeId: state.fab.currentNodeId,
                                              lithoClass: Engine.topLithoClass(state: state) ?? .duvDry)
        } else {
            plan = LinePlanner.ConnectPlan(from: from, to: to, rails: [], newCellCount: 0, verdict: .blocked(.invalidEnd))
        }
        lastConnectPlanSeconds = Date().timeIntervalSince(started)
        if connectCache.count >= Self.connectCacheLimit { connectCache.removeFirst() }
        connectCache.append((key: key, plan: plan))
        return plan
    }

    /// 確定の直前の再判定（§2.1）：下書きのレールを今の state で判定し直す
    func evaluateConnection(rails: [RailCell], from: LinePlanner.ConnectEnd,
                            to: LinePlanner.ConnectEnd) -> LinePlanner.ConnectVerdict {
        guard let layout = state.fab.layout else { return .blocked(.invalidEnd) }
        return LinePlanner.evaluateConnection(rails: rails, from: from, to: to, layout: layout,
                                              tools: Engine.installedTools(state: state),
                                              nodeId: state.fab.currentNodeId,
                                              lithoClass: Engine.topLithoClass(state: state) ?? .duvDry)
    }

    /// 下書きのバーの From→To（§2.1・§2.4）：仮 state にレールを足して Engine.derived を呼ぶ。離した時に 1 回だけ呼ぶ。
    /// 敷けないセルがあれば nil
    func railPlanPreview(rails: [RailCell]) -> RailPlanPreview? {
        let cost = buildCost(target: nil, rails: rails)
        var trial = state
        guard let layout = trial.fab.layout else { return nil }
        var test = layout
        let tools = Engine.installedTools(state: state)
        for cell in rails {
            guard test.setRail(cell, among: tools) else { return nil }
        }
        trial.fab.layout = test
        return RailPlanPreview(newRailCount: cost.newRailCount, railCostYen: cost.railYen,
                               lineWPHBefore: derived.lineWPH,
                               lineWPHAfter: Engine.derived(state: trial).lineWPH)
    }

    /// 確定の共通部分（trackDRAG S0 §1.7）：作業用のコピーでレール（Engine.applyRailPlan）と装置
    /// （buyAndPlace／placeStoredTool／movePlacedTool）を適用し、成功したら state に入れ、
    /// Engine.makeBuildRecord で記録を作ってスタックに積む。どこかで失敗したらコピーを捨てる（state は何も変わらない）
    private func commit(target: BuildTarget?, origin: GridPoint?, rotation: Int, rails: [RailCell],
                        kind: BuildRecord.Kind) -> BuildOutcome {
        guard state.fab.layout != nil else { return .failed }
        let cost = buildCost(target: target, rails: rails)
        guard cost.toolYen + cost.railYen <= state.cashYen else { return .insufficientCash }
        let wphBefore = derived.lineWPH
        var working = state
        guard Engine.applyRailPlan(state: &working, rails: rails) else { return .failed }
        var toolId: UUID?
        if let target {
            guard let origin else { return .failed }
            switch target {
            case .purchase(let modelId):
                let before = Set(working.fab.placed.map(\.id))
                guard Engine.buyAndPlace(state: &working, modelId: modelId, origin: origin, rotation: rotation),
                      let newId = working.fab.placed.map(\.id).first(where: { !before.contains($0) })
                else { return .failed }
                toolId = newId
            case .stored(let id):
                guard Engine.placeStoredTool(state: &working, toolId: id, origin: origin, rotation: rotation)
                else { return .failed }
                toolId = id
            case .move(let id):
                guard Engine.movePlacedTool(state: &working, toolId: id, origin: origin, rotation: rotation)
                else { return .failed }
                toolId = id
            }
        }
        let record = Engine.makeBuildRecord(before: state, after: working, toolId: toolId, kind: kind)
        state = working
        // スタック経由の編集なので照合はしない（戻すのは末尾から。この段を戻せば古い段は元の state に戻る）
        invalidatePlanningCaches()
        refresh()
        pushBuild(record)
        switch target {
        case .purchase?, .stored?:
            if let toolId { recordPlacementFeedback(toolId: toolId, lineWPHBefore: wphBefore) }
        case .move?, nil:
            break
        }
        if let toolId { return .built(toolId: toolId) }
        return .railsOnly
    }

    /// 常設の「戻す」の表示用：末尾の段の取り消しの中身（返金額・倉庫へ落とすか）。戻せなければ nil
    var topBuildUndoPlan: BuildUndoPlan? {
        guard let record = buildStack.last else { return nil }
        return try? Engine.buildUndoCheck(state: state, record: record).get()
    }

    /// 末尾の段が「購入の段だが倉庫へ落ちる」（期限切れ・改良・補助金の申請後。§1.5）
    var topBuildDropsToStorage: Bool {
        guard case .purchased? = buildStack.last?.tool, let plan = topBuildUndoPlan else { return false }
        return plan.toolAction == .toStorage
    }

    /// 末尾の段を 1 段取り消す（trackDRAG S0。旧 undoLastBuild を置き換え）。成功なら nil。
    /// blocked ならその段とそれより古い段を捨てる。stockerFull なら何も変えない（段は残す）
    @discardableResult
    func undoTopBuild() -> BuildUndoFailure? {
        guard let record = buildStack.last else { return nil }
        var working = state
        if let failure = Engine.undoBuild(state: &working, record: record) {
            if case .blocked = failure {
                buildStack = Engine.prunedBuildStack(state: state, stack: buildStack)
            }
            return failure
        }
        state = working
        buildStack.removeLast()
        invalidatePlanningCaches()
        refresh()
        // 装置を取り除いた・倉庫へ戻した時の後片付け（選択・配置フィードバック・その装置のバナー）
        if let toolId = record.tool?.toolId, !state.fab.placed.contains(where: { $0.id == toolId }) {
            if placementFeedback?.toolId == toolId { placementFeedback = nil }
            if selectedToolId == toolId { selectedToolId = nil }
            bannerQueue.removeAll { Self.isPlacementBanner($0, toolId: toolId) }
            if let banner, Self.isPlacementBanner(banner, toolId: toolId) {
                dismissBanner()
            }
        }
        return nil
    }

    private static func isPlacementBanner(_ item: Banner, toolId: UUID) -> Bool {
        if case .placement(let feedback) = item { return feedback.toolId == toolId }
        return false
    }

    @discardableResult
    func buyParcel(coord: ParcelCoord) -> Bool {
        let ok = Engine.buyParcel(state: &state, coord: coord)
        refresh()
        return ok
    }

    @discardableResult
    func resolveDeadlock() -> (moved: Int, scrapped: Int) {
        let result = Engine.resolveDeadlock(state: &state)
        refresh()
        return result
    }

    @discardableResult
    func applySubsidy() -> Bool {
        let ok = Engine.applySubsidy(state: &state)
        // 申請より前に買った装置の段は「倉庫へ」に落ちる（段は捨てない。照合は揃えて呼ぶ）
        pruneBuildStack()
        refresh()
        return ok
    }

    @discardableResult
    func applyEmergencySubsidy() -> Bool {
        let ok = Engine.applyEmergencySubsidy(state: &state)
        pruneBuildStack()
        refresh()
        return ok
    }

    @discardableResult
    func revealExcursionHint() -> Bool {
        let ok = Engine.revealExcursionHint(state: &state)
        refresh()
        return ok
    }

    @discardableResult
    func applyExcursionCountermeasure(_ process: ProcessType) -> ExcursionCountermeasureResult {
        let result = Engine.applyExcursionCountermeasure(state: &state, process: process)
        refresh()
        return result
    }

    @discardableResult
    func startResearch(_ researchId: String) -> Bool {
        let ok = Engine.startResearch(state: &state, researchId: researchId, now: Date())
        refresh()
        if ok {
            rescheduleResearchNotification()
        }
        return ok
    }

    /// 研究棟を開いたら完了バッジを消す
    func markResearchCompletionSeen() {
        guard state.research.hasUnseenCompletion else { return }
        state.research.hasUnseenCompletion = false
    }

    func openBuild(process: ProcessType?) {
        shopProcessFilter = process
        buildDrawerTab = .shop
    }

    func dismissOfflineReport() {
        offlineReport = nil
    }

    /// 図鑑エントリを既読にする（保存は通常のオートセーブに任せる）
    func markGlossaryRead(_ id: String) {
        guard !state.stats.readGlossaryIds.contains(id) else { return }
        state.stats.readGlossaryIds.insert(id)
    }

    // MARK: 現場ノート・FOUP 追跡・ミッション（R2）

    /// 現場ノートを既読にする（保存は通常のオートセーブに任せる）
    func markFieldNoteSeen(_ id: String) {
        guard !state.stats.seenFieldNoteIds.contains(id) else { return }
        state.stats.seenFieldNoteIds.insert(id)
    }

    /// FOUP 追跡の開始／終了（nil で終了）。追跡を始めたら下部カードは閉じる
    func trackLot(_ lotId: UUID?) {
        if lotId != nil, activeCard != nil { activeCard = nil }
        trackedLotId = lotId
    }

    /// ガイド付きミッションを UI イベントで 1 段進める（段 0〜2：眺める／タップ／律速を見つける）。
    /// 段 3・4（律速に装置を置く／レールを延ばす）は状態判定で evaluateR2AfterTick が自動で進めるので、ここでは進めない。
    /// 段 2 → 3 に進めた直後に、段 3・4 の基準値（ライン WPH・設備投資額・敷設セル数）を記録する
    func advanceTutorial() {
        guard (0...2).contains(state.stats.tutorialStep) else { return }
        state.stats.tutorialStep += 1
        if state.stats.tutorialStep == 3 {
            Engine.recordTutorialBaseline(state: &state)
        }
    }

    // MARK: 旧セーブ告知・新規開始

    /// 旧バージョンのセーブを読み込み、バランス変更の告知をまだ閉じていない
    var shouldShowScaleNotice: Bool {
        (loadedOriginalVersion ?? GameState.currentSchemaVersion) < GameState.currentSchemaVersion
            && !state.didShowScaleChangeNotice
    }

    func dismissScaleNotice() {
        state.didShowScaleChangeNotice = true
        save()
    }

    /// R1（マップ中心化）より前のセーブを読み込み、マップ中心化の移行告知をまだ閉じていない。
    /// 新旧はセーブに didShowMapRebuildNotice キーがあるかで分ける（GameState.init(from:)）。
    /// loadedOriginalVersion は新規プレイヤーの 2 回目の起動でも入るので、この判定には使わない
    var shouldShowWelcomeCard: Bool {
        state.needsMapRebuildNotice && !state.didShowMapRebuildNotice
    }

    /// 移行告知を閉じる。立てるのは移行告知のフラグだけ（導入カードのフラグには触らない）
    func dismissWelcomeCard() {
        state.didShowMapRebuildNotice = true
        state.needsMapRebuildNotice = false
        save()
    }

    /// 新規開始の導入カードをまだ閉じていない（キーの無い既存セーブは didShowIntroCard が true で出ない）
    var shouldShowIntroCard: Bool {
        !state.didShowIntroCard
    }

    /// 導入カードを閉じる。立てるのは導入カードのフラグだけ
    func dismissIntroCard() {
        state.didShowIntroCard = true
        save()
    }

    /// 初期状態からやり直す（セーブとバックアップを削除して保存し直す）
    func resetGame() {
        let now = Date()
        state = GameState.initial(now: now)
        refresh()
        offlineReport = nil
        loadedOriginalVersion = nil
        // S3：前のゲームの研究完了・放置上限の通知は全部消す
        NotificationScheduler.cancelAll()
        // R2 の実行時状態も戻す。古い追跡・ノート・寸断状態が残ると誤った「ライン成立」トースト等が出るため
        trackedLotId = nil
        activeCard = nil
        mapMode = .normal
        banner = nil
        bannerQueue = []
        sessionFieldNoteCount = 0
        placementFeedback = nil
        invalidatePlanningCaches()
        // スタックを全部消すのは新規開始だけ（§1.6）
        buildStack = []
        lastBuildPreview = nil
        hadLineBreak = Self.containsLineBreak(Engine.layoutProblems(state: state))
        knownMilestoneIds = Set(state.stats.achievedMilestones.keys)
        knownResearchIds = state.research.completedIds
        do {
            try saveManager.deleteSave()
        } catch {
            print("[GameStore] delete save failed: \(error)")
        }
        lastTick = now
        lastSave = now
        save()
    }
}
