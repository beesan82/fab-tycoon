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
            Engine.settleResearchIfDue(state: &loaded, now: now)
            Engine.settleSubsidyIfDue(state: &loaded, now: now)
            let elapsed = now.timeIntervalSince(saved.lastSavedAt)
            if elapsed > Self.offlineThreshold {
                report = Self.advanceOffline(state: &loaded, elapsedRealSeconds: elapsed)
            }
        } else {
            loaded = GameState.initial(now: now)
        }
        state = loaded
        derived = Engine.derived(state: loaded)
        offlineReport = report
        lastTick = now
        lastSave = now
        hadLineBreak = Self.containsLineBreak(Engine.layoutProblems(state: loaded))
        knownMilestoneIds = Set(loaded.stats.achievedMilestones.keys)
        knownResearchIds = loaded.research.completedIds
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
        Engine.settleResearchIfDue(state: &state, now: now)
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
            Engine.settleResearchIfDue(state: &state, now: now)
            Engine.settleSubsidyIfDue(state: &state, now: now)
            let eventsBefore = activeMarketEventIds
            if gap > Self.offlineThreshold {
                offlineReport = Self.advanceOffline(state: &state, elapsedRealSeconds: gap)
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

    /// オフライン進行（§1.8 のハイブリッド方式）。結果を OfflineReportSheet 用の OfflineReport に詰め替える
    private static func advanceOffline(state: inout GameState, elapsedRealSeconds: Double) -> OfflineReport {
        // OfflineProgress は fab.sim をそのまま使うので、先に配置と整合させておく
        state.fab.sim = Engine.reconciledSnapshot(state: &state)
        let report = OfflineProgress.advance(state: &state, elapsedRealSeconds: elapsedRealSeconds)
        return OfflineReport(
            elapsedSeconds: report.elapsedRealSeconds,
            effectiveSeconds: report.effectiveRealSeconds,
            producedWafers: report.releasedWafers,
            goodChips: report.goodChips,
            revenueYen: report.netYen
        )
    }

    // MARK: ライン状態

    var layoutProblems: [LayoutProblem] { Engine.layoutProblems(state: state) }

    var simDeadlocked: Bool { Engine.isSimDeadlocked(state: state) }

    // MARK: アクション

    @discardableResult
    func buy(_ modelId: String) -> Bool {
        let ok = Engine.buy(state: &state, modelId: modelId)
        refresh()
        return ok
    }

    @discardableResult
    func buyAndPlace(modelId: String, origin: GridPoint, rotation: Int) -> Bool {
        let placedBefore = Set(state.fab.placed.map(\.id))
        let wphBefore = derived.lineWPH
        let ok = Engine.buyAndPlace(state: &state, modelId: modelId, origin: origin, rotation: rotation)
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
        refresh()
        return ok
    }

    @discardableResult
    func sellEquipment(_ instanceId: UUID) -> Bool {
        let ok = Engine.sellEquipment(state: &state, instanceId: instanceId)
        refresh()
        return ok
    }

    @discardableResult
    func detachEquipment(_ instanceId: UUID) -> Bool {
        let ok = Engine.detachEquipment(state: &state, instanceId: instanceId)
        refresh()
        return ok
    }

    @discardableResult
    func attachEquipment(_ instanceId: UUID) -> Bool {
        let ok = Engine.attachEquipment(state: &state, instanceId: instanceId)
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
        refresh()
        return ok
    }

    @discardableResult
    func rotatePlacedTool(toolId: UUID) -> Bool {
        let ok = Engine.rotatePlacedTool(state: &state, toolId: toolId)
        refresh()
        return ok
    }

    @discardableResult
    func removePlacedToolToStorage(toolId: UUID) -> Bool {
        let ok = Engine.removePlacedToolToStorage(state: &state, toolId: toolId)
        refresh()
        return ok
    }

    @discardableResult
    func setRail(cell: RailCell) -> Bool {
        let ok = Engine.setRail(state: &state, cell: cell)
        refresh()
        return ok
    }

    @discardableResult
    func removeRail(at point: GridPoint) -> Bool {
        let ok = Engine.removeRail(state: &state, at: point)
        refresh()
        return ok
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
        refresh()
        return ok
    }

    @discardableResult
    func applyEmergencySubsidy() -> Bool {
        let ok = Engine.applyEmergencySubsidy(state: &state)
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
    /// 段 3・4（増やす／つなぐ）は状態判定で evaluateR2AfterTick が自動で進めるので、ここでは進めない
    func advanceTutorial() {
        guard (0...2).contains(state.stats.tutorialStep) else { return }
        state.stats.tutorialStep += 1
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

    /// 旧セーブを読み込み、マップ中心化のようこそカードをまだ閉じていない
    var shouldShowWelcomeCard: Bool {
        loadedOriginalVersion != nil && !state.didShowMapRebuildNotice
    }

    func dismissWelcomeCard() {
        state.didShowMapRebuildNotice = true
        save()
    }

    /// 初期状態からやり直す（セーブとバックアップを削除して保存し直す）
    func resetGame() {
        let now = Date()
        state = GameState.initial(now: now)
        refresh()
        offlineReport = nil
        loadedOriginalVersion = nil
        // R2 の実行時状態も戻す。古い追跡・ノート・寸断状態が残ると誤った「ライン成立」トースト等が出るため
        trackedLotId = nil
        activeCard = nil
        mapMode = .normal
        banner = nil
        bannerQueue = []
        sessionFieldNoteCount = 0
        placementFeedback = nil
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
