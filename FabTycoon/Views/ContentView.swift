import SwiftUI

// MARK: - ルート（マップ中心）
// 設計書 design/ui-redesign-2026-12-02.md §1.2。MapScene を全面に敷き、
// 上に HUD（64pt）・目標ストリップ（40pt）・バナー（36pt、出ている間だけ）、
// 下にクイックチップ・下部カード（store.activeCard、同時に 1 枚）・ドック（64pt）を重ねる。
// シートは事務所・資料室（FacilitySheetView）と設定・おかえり・ようこその C 層だけ（§1.1・§4）。

struct ContentView: View {
    @EnvironmentObject private var store: GameStore

    @State private var placement: PlacementRequest?
    @State private var focusRequest: MapFocusRequest?
    @State private var moveRequest: UUID?
    @State private var activeFacilitySheet: FacilitySheetKind?
    @State private var glossaryTargetId: String?
    /// 資料室を開く時に展開しておく現場ノート（バナーから、§3.16）
    @State private var libraryNoteId: String?
    /// 123 オーバーレイ（UserDefaults に保存、セーブには入れない。切替は経営カード）
    @AppStorage("showNumbersOverlay") private var showNumbers = false
    /// 表示中のようこそカード（導入カード／移行告知。同時に 1 枚）
    @State private var welcomeKind: WelcomeCardKind?
    @State private var settingsPresented = false
    @State private var focusNonce = 0
    /// 追跡中の FOUP が画面外にあるときの方向矢印（MapScene から。画面内・追跡なしは nil）
    @State private var trackedLotDirection: String?
    @State private var dockFrame: CGRect = .zero
    /// 目標ストリップの枠（グローバル座標）。MapScene の初期画角と装置フォーカスの「見える範囲」の上端に使う（map-declutter §3.5）
    @State private var goalStripFrame: CGRect = .zero
    /// RealityKit 段1スパイク：新画（RealityFabView）と旧 MapScene の切替（デバッグ用、UserDefaults のみ・セーブには入れない）
    @AppStorage("debugRealityFabView") private var useRealityFab = true

    var body: some View {
        let state = store.state
        let derived = store.derived
        let problems = Self.problemSummary(store: store)
        // 隠している間は評価しない（律速の増設候補は派生状態を作り直すので重い）
        let quickActions = chipsVisible ? store.quickActions : []
        ZStack {
            Group {
                if #available(iOS 18.0, *), useRealityFab {
                    RealityFabView()
                } else {
                    MapScene(selectedToolId: $store.selectedToolId,
                             placement: $placement,
                             focusRequest: $focusRequest,
                             moveRequest: $moveRequest, showNumbers: showNumbers,
                             onOpenFacility: { kind in openFacilityFromMap(kind) },
                             onOpenEntry: { open(.entry) },
                             onOpenShipping: { open(.shipping) },
                             onTrackLot: { lotId in store.trackLot(lotId) },
                             onOpenStockerCard: { open(.stocker) },
                             onTrackedLotDirection: { direction in
                                 trackedLotDirection = direction
                             },
                             bottomBarFrame: dockFrame,
                             topChromeFrame: goalStripFrame)
                }
            }
            .ignoresSafeArea()

            VStack(spacing: 0) {
                HUDView(state: state, derived: derived, problems: problems,
                        onTapThroughput: { showThroughputBanner(state: state, derived: derived) },
                        onTapYield: { activeFacilitySheet = .office },
                        onTapInventory: { open(.shipping) },
                        onTapProblems: { open(.problems) })
                GoalStrip(goal: store.goal) { toggle(.goal) }
                    .background(
                        GeometryReader { proxy in
                            Color.clear
                                .onAppear { goalStripFrame = proxy.frame(in: .global) }
                                .onChange(of: proxy.frame(in: .global)) { _, frame in goalStripFrame = frame }
                        }
                    )
                if let banner = store.banner {
                    BannerView(banner: banner) { tapped in handleBannerTap(tapped) }
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                Spacer(minLength: 0)
                VStack(spacing: 8) {
                    // 常設の「戻す」（trackDRAG S0 §1.8）はチップの行の左端。チップを隠す条件（chipsVisible）には従わない
                    if undoVisible || (chipsVisible && !quickActions.isEmpty) {
                        HStack(spacing: 0) {
                            if undoVisible {
                                UndoStackButton(count: store.buildStack.count,
                                                dropsToStorage: store.topBuildDropsToStorage,
                                                onTap: { undoTopBuild() })
                                    .padding(.leading, 12)
                                    .transition(.opacity)
                            }
                            if chipsVisible, !quickActions.isEmpty {
                                QuickActionChips(actions: quickActions) { action in handleQuickAction(action) }
                                    .transition(.opacity)
                            } else {
                                Spacer(minLength: 0)
                            }
                        }
                    }
                    if store.mapMode == .normal {
                        bottomCard
                    }
                }
                .padding(.bottom, 8)
                Group {
                    if store.mapMode == .normal {
                        DockView(selected: dockSelection,
                                 buildBadge: state.fab.storedEquipment.count,
                                 problemsCount: problems.count,
                                 problemsCritical: problems.critical,
                                 manageBadge: manageBadgeCount(state: state),
                                 libraryBadge: libraryBadgeCount(state: state),
                                 pulseBuild: Self.pulsesBuild(store.goal),
                                 onSelect: { item in dockSelected(item) })
                    } else {
                        Color.clear
                            .frame(height: MapScene.dockHeight)
                            .allowsHitTesting(false)
                    }
                }
                .background(
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear { dockFrame = proxy.frame(in: .global) }
                            .onChange(of: proxy.frame(in: .global)) { _, frame in dockFrame = frame }
                    }
                )
            }
            .animation(.easeOut(duration: 0.2), value: store.banner)

            if #available(iOS 18.0, *) {
                renderToggle
            }
        }
        .onChange(of: store.selectedToolId) { _, toolId in
            advanceTutorialOnSelect(toolId)
        }
        .sheet(item: $activeFacilitySheet) { kind in
            FacilitySheetView(kind: kind, glossaryTargetId: glossaryTargetId, expandNoteId: libraryNoteId)
                .environmentObject(store)
        }
        // 設定から新規開始した後は、設定を閉じたところで導入カードを出す（設計 §2.2.1 の表「設定から新規開始」）
        .sheet(isPresented: $settingsPresented, onDismiss: presentWelcomeIfNeeded) {
            SettingsView()
                .environmentObject(store)
        }
        .sheet(item: $store.offlineReport, onDismiss: presentWelcomeIfNeeded) { report in
            OfflineReportSheet(report: report,
                               problemsCount: problems.count,
                               onClose: { store.dismissOfflineReport() },
                               onShowProblems: {
                                   store.dismissOfflineReport()
                                   open(.problems)
                               })
            .environmentObject(store)
        }
        // 導入カード → 移行告知の順に 1 枚ずつ。閉じたら次の 1 枚を確かめる
        .sheet(item: $welcomeKind, onDismiss: presentWelcomeIfNeeded) { kind in
            WelcomeCardView(kind: kind) {
                switch kind {
                case .intro: store.dismissIntroCard()
                case .mapRebuild: store.dismissWelcomeCard()
                }
                welcomeKind = nil
            }
            .environmentObject(store)
        }
        .onChange(of: activeFacilitySheet) { _, newValue in
            // 図鑑の該当エントリ・現場ノートの指定は 1 回限り（次に資料室を開いたときは一覧から）
            if newValue == nil {
                glossaryTargetId = nil
                libraryNoteId = nil
            }
            // 資料室を開いたら、このセッションで出た現場ノートのバッジを消す
            if newValue == .library { store.resetSessionFieldNoteCount() }
        }
        .onAppear {
            // オフライン報告と同時には出せないので、報告がある場合は閉じたあとに出す
            if store.offlineReport == nil { presentWelcomeIfNeeded() }
        }
    }

    // MARK: 描画切替（RealityKit 段1スパイク）

    /// 目標ストリップの下、右端の小さいボタン。3D＝RealityFabView／2D＝旧 MapScene
    private var renderToggle: some View {
        Button {
            useRealityFab.toggle()
        } label: {
            Text(useRealityFab ? "3D" : "2D")
                .font(.caption2.weight(.heavy))
                .foregroundStyle(.white)
                .frame(width: 36, height: 26)
                .background(Capsule().fill(Color.black.opacity(0.72)))
                .padding(6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("描画切替"))
        .padding(.top, goalStripFrame.maxY)
        .padding(.trailing, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .ignoresSafeArea()
    }

    // MARK: 下部カード

    /// 下部カードは同時に 1 枚。activeCard が優先で、無ければ装置カード、次に FOUP 追跡
    @ViewBuilder
    private var bottomCard: some View {
        if let card = store.activeCard {
            switch card {
            case .build:
                BuildDrawer(placement: $placement, onClose: { closeCard() })
                .transition(.move(edge: .bottom))
            case .problems:
                ProblemsCard(
                    onClose: { closeCard() },
                    onFocusTool: { toolId in
                        focus(toolId: toolId)
                        closeCard()
                    },
                    onFocusPoint: { point in
                        focus(point: point)
                        closeCard()
                    },
                    onOpenBuild: { process in openBuild(process: process) },
                    onOpenSubsidy: { open(.subsidy) },
                    onOpenDefect: { open(.defect) },
                    onResolveDeadlock: {
                        let result = store.resolveDeadlock()
                        closeCard()
                        store.enqueue(.info("→ストッカー \(result.moved)／廃棄 \(result.scrapped)", isError: false))
                    })
                .transition(.move(edge: .bottom).combined(with: .opacity))
            case .manage:
                ManageCard(onClose: { closeCard() },
                           onSelectTile: { tile in openManageTile(tile) },
                           onOpenOffice: { activeFacilitySheet = .office },
                           onOpenSettings: { settingsPresented = true })
                .transition(.move(edge: .bottom))
            case .goal:
                GoalCard(onClose: { closeCard() },
                         onOpenOffice: { activeFacilitySheet = .office })
                .transition(.move(edge: .bottom))
            case .stocker:
                StockerCard(onClose: { closeCard() })
                    .transition(.move(edge: .bottom))
            case .entry:
                entryCard(targetNodeId: nil)
            case .nodeSwitch(let nodeId):
                entryCard(targetNodeId: nodeId)
            case .shipping:
                ShippingCard(onClose: { closeCard() })
                    .transition(.move(edge: .bottom))
            case .research(let focusId):
                ResearchCard(focusId: focusId, onClose: { closeCard() })
                    .transition(.move(edge: .bottom))
            case .subsidy:
                SubsidyCard(onClose: { closeCard() })
                    .transition(.move(edge: .bottom))
            case .defect:
                DefectCard(onClose: { closeCard() })
                    .transition(.move(edge: .bottom))
            }
        } else if let toolId = store.selectedToolId, placement == nil {
            ToolCard(toolId: toolId,
                     onClose: { store.selectedToolId = nil },
                     onMove: { toolId in moveRequest = toolId },
                     onOpenGlossary: { entryId in
                         glossaryTargetId = entryId
                         activeFacilitySheet = .library
                     },
                     onOpenBuild: { process in openBuild(process: process) },
                     onOpenDefect: { open(.defect) },
                     onNextProcess: { fromToolId, process in startNextProcess(from: fromToolId, process: process) })
            .transition(.move(edge: .bottom))
        } else if store.trackedLotId != nil {
            LotCard(trackedDirection: trackedLotDirection,
                    onLearn: { entryId in
                        glossaryTargetId = entryId
                        activeFacilitySheet = .library
                    })
                .transition(.move(edge: .bottom))
        }
    }

    private var chipsVisible: Bool {
        store.activeCard == nil && store.selectedToolId == nil && store.trackedLotId == nil
            && store.mapMode == .normal && placement == nil
    }

    /// ToolCard が出ている時も出す（確定直後は新しい装置が選ばれて ToolCard が出るため）
    private var undoVisible: Bool {
        !store.buildStack.isEmpty && store.mapMode == .normal && placement == nil
    }

    /// 末尾の段を戻す。返金があれば額だけをバナーに出し、ストッカーが満杯なら既存の語で知らせる。
    /// 戻せなかった段（blocked）は GameStore が捨てるので、理由は出さない（段数が減るだけ。§5-6）
    private func undoTopBuild() {
        let refundYen = store.topBuildUndoPlan?.refundYen ?? 0
        withAnimation {
            switch store.undoTopBuild() {
            case nil:
                if refundYen > 0 {
                    store.enqueue(.info("+" + MoneyFormat.yen(refundYen), isError: false))
                }
            case .stockerFull?:
                store.enqueue(.info("ストッカー満杯", isError: true))
            case .blocked?:
                break
            }
        }
    }

    /// 投入口カード。面 1（targetNodeId == nil）と面 2（ノード移行の確認）は MapCard の .entry／.nodeSwitch で切り替える
    private func entryCard(targetNodeId: String?) -> some View {
        EntryCard(targetNodeId: targetNodeId,
                  onClose: { closeCard() },
                  onShowNodeSwitch: { nodeId in
                      // 同じカードの中で面を差し替えるだけなので、出入りのアニメーションは付けない
                      store.activeCard = nodeId.map { MapCard.nodeSwitch(nodeId: $0) } ?? .entry
                  },
                  onOpenResearch: { researchId in open(.research(focusId: researchId)) })
            .transition(.move(edge: .bottom))
    }

    // MARK: 行き先の振り分け

    /// 行き先の下部カードを開く（同時に 1 枚）
    private func open(_ card: MapCard) {
        withAnimation(.easeOut(duration: 0.2)) { store.activeCard = card }
    }

    /// 同じ行き先をもう一度選んだら閉じる
    private func toggle(_ card: MapCard) {
        if store.activeCard == card {
            closeCard()
        } else {
            open(card)
        }
    }

    private func closeCard() {
        withAnimation(.easeOut(duration: 0.2)) { store.activeCard = nil }
    }

    private var dockSelection: DockItem? {
        switch store.activeCard {
        case .build?: return .build
        case .problems?: return .problems
        case .manage?: return .manage
        default: return activeFacilitySheet == .library ? .library : nil
        }
    }

    private func dockSelected(_ item: DockItem) {
        switch item {
        case .build: toggle(.build)
        case .problems: toggle(.problems)
        case .manage: toggle(.manage)
        case .library: activeFacilitySheet = .library
        }
    }

    /// マップの施設タップ：事務所 → 経営カード、研究棟 → 研究、資料室 → 資料室シート（§3.11）
    private func openFacilityFromMap(_ kind: FacilityKind) {
        switch kind {
        case .office: open(.manage)
        case .research: open(.research(focusId: nil))
        case .library: activeFacilitySheet = .library
        }
    }

    /// 経営カードのタイル：カメラを対象の建物へ寄せてから行き先を開く（§3.5）
    private func openManageTile(_ tile: ManageTile) {
        let layout = store.state.fab.layout
        switch tile {
        case .research:
            if let layout { focus(point: MapScene.facilityCenter(.research, layout: layout)) }
            open(.research(focusId: nil))
        case .product:
            if let layout, let center = Self.centroid(layout.entryCells()) { focus(point: center) }
            open(.entry)
        case .sales:
            if let layout, let center = Self.centroid(layout.shippingCells()) { focus(point: center) }
            open(.shipping)
        case .subsidy:
            if let layout { focus(point: MapScene.facilityCenter(.office, layout: layout)) }
            open(.subsidy)
        }
    }

    /// クイックチップ：どれもカードを開くだけ。お金はカード側で確定する
    private func handleQuickAction(_ action: QuickAction) {
        switch action {
        case .emergencySubsidy, .subsidy:
            open(.subsidy)
        case .deadlock:
            open(.problems)
        case .excursion:
            open(.defect)
        case .sell:
            open(.shipping)
        case .research:
            open(.research(focusId: nil))
        case .buyBottleneck(let process, _, _):
            openBuild(process: process)
        }
    }

    /// バナーのタップ：現場ノート → 資料室（そのノートを展開）、目標達成 → GoalCard、研究完了 → 研究
    private func handleBannerTap(_ banner: Banner) {
        switch banner {
        case .fieldNote(let id):
            libraryNoteId = id
            activeFacilitySheet = .library
        case .milestone:
            open(.goal)
        case .researchDone(let id):
            open(.research(focusId: id))
        default:
            return
        }
        store.dismissBanner()
    }

    /// ToolCard の「次工程」（line-build U5・§4.2）：既定機種（その工程で設置台数が最多、無ければ買える最安）の
    /// 購入ゴーストを、その装置の下流の置き場の候補に出す（位置は MapScene.beginPlacement が LinePlanner で決める）。
    /// 既定機種が決まらない（全機種ロック中）なら、今までどおりその工程で建設ドロワーを開く
    private func startNextProcess(from fromToolId: UUID, process: ProcessType) {
        guard let modelId = LinePlanner.defaultModelId(state: store.state, process: process) else {
            openBuild(process: process)
            return
        }
        // ドロワーの工程フィルタも次の工程に合わせておく（別の機種にしたい時にドロワーを開けば絞り込み済み）
        store.shopProcessFilter = process
        placement = .purchase(modelId: modelId, fromToolId: fromToolId)
    }

    /// 工程を絞って建設ドロワーの「購入」を開く（ToolCard・問題・クイックチップから）
    private func openBuild(process: ProcessType?) {
        store.openBuild(process: process)
        open(.build)
    }

    // MARK: カメラ

    private func focus(point: GridPoint) {
        focusNonce += 1
        focusRequest = MapFocusRequest(point: point, nonce: focusNonce)
    }

    private func focus(toolId: UUID) {
        focusNonce += 1
        focusRequest = MapFocusRequest(toolId: toolId, nonce: focusNonce)
    }

    private static func centroid(_ cells: [GridPoint]) -> GridPoint? {
        guard !cells.isEmpty else { return nil }
        let x = Double(cells.reduce(0) { $0 + $1.x }) / Double(cells.count)
        let y = Double(cells.reduce(0) { $0 + $1.y }) / Double(cells.count)
        return GridPoint(x: Int(x.rounded(.down)), y: Int(y.rounded(.down)))
    }

    // MARK: バナー・ミッション・ようこそ

    /// HUD の WPH タップ：「実測 8.3／上限 8.5」（§3.1）
    private func showThroughputBanner(state: GameState, derived: DerivedState) {
        let measured = MoneyFormat.decimal(state.fab.sim?.throughputEMA ?? 0, digits: 1)
        let theoretical = MoneyFormat.decimal(derived.lineWPH, digits: 1)
        store.enqueue(.info("実測 \(measured)／上限 \(theoretical)", isError: false))
    }

    /// ミッション段 3・4（置く・つなぐ）の間はドック「建設」を脈動させる（§3.4）
    private static func pulsesBuild(_ goal: GoalDisplay) -> Bool {
        if case .mission(let step) = goal { return step == 3 || step == 4 }
        return false
    }

    /// ミッション連動（§4.6）：段 1「装置をタップ」は装置選択で、段 2「律速を見つける」はボトルネック工程の装置選択で進める
    private func advanceTutorialOnSelect(_ toolId: UUID?) {
        guard let toolId else { return }
        let step = store.state.stats.tutorialStep
        if step == 1 {
            store.advanceTutorial()
        } else if step == 2,
                  let tool = store.state.fab.placed.first(where: { $0.id == toolId }),
                  let process = Catalog.model(id: tool.modelId)?.process,
                  process == store.derived.bottleneck {
            store.advanceTutorial()
        }
    }

    /// 次に出すようこそカード：導入カードが先、移行告知が後
    private var pendingWelcomeKind: WelcomeCardKind? {
        if store.shouldShowIntroCard { return .intro }
        if store.shouldShowWelcomeCard { return .mapRebuild }
        return nil
    }

    private func presentWelcomeIfNeeded() {
        guard welcomeKind == nil, pendingWelcomeKind != nil else { return }
        // 直前のシートが閉じ切ってから出す
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            if welcomeKind == nil, store.offlineReport == nil, let kind = pendingWelcomeKind {
                welcomeKind = kind
            }
        }
    }

    // MARK: バッジ

    /// ドック「経営」：研究完了未読＋補助金申請可
    private func manageBadgeCount(state: GameState) -> Int {
        (state.research.hasUnseenCompletion ? 1 : 0) + (Engine.canApplySubsidy(state: state) ? 1 : 0)
    }

    /// ドック「資料」：図鑑の NEW（MapScene の資料室バッジと同じ数え方）＋このセッションで出た未読の現場ノート
    private func libraryBadgeCount(state: GameState) -> Int {
        Engine.glossaryEntries(state: state).filter { $0.unlocked && !$0.isRead }.count + store.sessionFieldNoteCount
    }

    /// ドック「問題」の件数と赤バッジ判定（§1.4・§3.4）。
    /// layoutProblems ＋ 詰まり ＋ ライン停止 ＋ 歩留まり異常 ＋ ストッカー満杯。ProblemsCard の行と揃えること
    static func problemSummary(store: GameStore) -> (count: Int, critical: Bool) {
        let state = store.state
        let deadlocked = store.simDeadlocked
        let lineStopped = store.derived.lineWPH <= 0 && !state.fab.placed.isEmpty
        let excursion = state.activeExcursion != nil
        let stockerFull = state.fab.sim.map { $0.stocker.capacity > 0 && $0.stocker.lotIds.count >= $0.stocker.capacity } ?? false
        let count = store.layoutProblems.count
            + (deadlocked ? 1 : 0)
            + (lineStopped ? 1 : 0)
            + (excursion ? 1 : 0)
            + (stockerFull ? 1 : 0)
        return (count, deadlocked || lineStopped)
    }
}

// MARK: - 設定

struct SettingsView: View {
    @EnvironmentObject private var store: GameStore
    @Environment(\.dismiss) private var dismiss

    @State private var showingFirstConfirm = false
    @State private var showingSecondConfirm = false
    /// S3：通知のオン／オフ（セーブには入れない。GameStore は NotificationScheduler.isEnabled で読む）
    @AppStorage("notificationsEnabled") private var notificationsEnabled = false
    /// 許可を求めて断られた（脚注で iOS の設定アプリへ案内する）
    @State private var notificationDenied = false

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "-"
        let build = info?["CFBundleVersion"] as? String ?? "-"
        return "バージョン \(version) (\(build))"
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(versionText)
                        .monospacedDigit()
                }

                // S3（design §2.3.1）：許可ダイアログはトグルをオンにした時だけ出す
                Section {
                    Toggle("研究完了・放置上限を知らせる",
                           isOn: Binding(get: { notificationsEnabled }, set: { setNotifications($0) }))
                } header: {
                    Text("通知")
                } footer: {
                    if notificationDenied {
                        // 脚注は 1 文・句点なし（ui-redesign §3.17）
                        Text("iOS の設定アプリで通知を許可してください")
                    }
                }

                Section {
                    Button(role: .destructive) {
                        showingFirstConfirm = true
                    } label: {
                        Text("新規開始")
                            .foregroundStyle(.red)
                    }
                } footer: {
                    // ui-redesign §3.17：脚注は 1 文・句点なし（設計書の「自動保存。」の句点は読点にして 1 文につないだ）
                    Text("自動保存、新規開始でセーブは消える")
                }
            }
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる") { dismiss() }
                }
            }
            .alert("新規開始しますか？", isPresented: $showingFirstConfirm) {
                Button("新規開始", role: .destructive) {
                    // 1つ目のアラートが閉じてから2つ目を出す
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        showingSecondConfirm = true
                    }
                }
                Button("キャンセル", role: .cancel) {}
            } message: {
                // ゲーム画面（区分 G）のリテラルに句点を含めない（§1.3-1）。文面はそのまま、文末の句点だけ外した
                Text("現在の資金・装置・記録はすべて消えます")
            }
            .alert("本当に新規開始しますか？", isPresented: $showingSecondConfirm) {
                Button("新規開始する", role: .destructive) {
                    store.resetGame()
                    dismiss()
                }
                Button("キャンセル", role: .cancel) {}
            } message: {
                Text("この操作は取り消せません")
            }
        }
    }

    /// 通知のトグル。オンにした時だけ許可を求め、許可されなければオフに戻す。オフにしたら予約・配信済みを全部消す
    private func setNotifications(_ on: Bool) {
        guard on else {
            notificationsEnabled = false
            NotificationScheduler.cancelAll()
            return
        }
        notificationsEnabled = true
        NotificationScheduler.requestAuthorization { granted in
            notificationsEnabled = granted
            notificationDenied = !granted
            if granted {
                // 進行中の研究があれば、その完了時刻で予約する
                store.rescheduleResearchNotification()
            }
        }
    }
}

struct BadgeView: View {
    let text: String
    let systemImage: String?
    let color: Color

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
            }
            Text(text)
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .foregroundStyle(color)
        .background(Capsule().fill(color.opacity(0.15)))
    }
}

extension MarketCondition {
    var color: Color {
        switch self {
        case .boom: return .green
        case .normal: return .secondary
        case .slump: return .red
        }
    }

    var symbolName: String {
        switch self {
        case .boom: return "arrow.up.right"
        case .normal: return "arrow.right"
        case .slump: return "arrow.down.right"
        }
    }
}

// MARK: - おかえりシート（ui-redesign §3.17）
// 不在時間と効率、大きな数値 3 つ、いま問題があれば赤い行、OK。アドバイザーの文は出さない。
// S3（design/improvement-plan-2026-12-06.md §2.3.2）：不在中に詰まっていたかは OfflineReport.lineJammed で赤い行に出す。
// 歩留まりの前→後（理論値、差 0.1pt 未満は出さない）と、不在中に完了した研究の 1 行も出す。
// 復帰時点の問題の赤い行（見る）は従来どおり残す。

struct OfflineReportSheet: View {
    @EnvironmentObject private var store: GameStore

    let report: OfflineReport
    /// 復帰時点の問題の件数（ContentView.problemSummary）
    let problemsCount: Int
    let onClose: () -> Void
    /// 赤い行の「見る」：閉じて ProblemsCard を開く
    let onShowProblems: () -> Void

    /// 歩留まりの前→後を出す最小の差（0.1pt）
    private static let yieldChangeThreshold = 0.001

    var body: some View {
        let efficiency = Int((Engine.offlineEfficiency(state: store.state) * 100).rounded())
        VStack(spacing: 18) {
            Image(systemName: "moon.stars.fill")
                .font(.system(size: 44))
                .foregroundStyle(.indigo)
            Text("おかえりなさい")
                .font(.title2.bold())
            HStack(spacing: 10) {
                Label(MoneyFormat.duration(report.elapsedSeconds), systemImage: "clock")
                Text("×\(efficiency)%")
            }
            .font(.subheadline.monospacedDigit())
            .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                bigNumber(systemImage: "circle.grid.3x3", value: MoneyFormat.decimal(report.producedWafers, digits: 1),
                          label: "投入ウェハ")
                bigNumber(systemImage: "cpu", value: MoneyFormat.count(report.goodChips), label: "良品チップ")
                bigNumber(systemImage: "yensign.circle", value: MoneyFormat.yen(report.revenueYen), label: "売上")
            }

            if report.lineJammed {
                Label("不在中にラインが止まっていた", systemImage: "exclamationmark.octagon.fill")
                    .font(.subheadline.bold())
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.horizontal, 12)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.red.opacity(0.12)))
            }

            if abs(report.yieldAfter - report.yieldBefore) >= Self.yieldChangeThreshold {
                Label("歩留まり \(MoneyFormat.percent(report.yieldBefore)) → \(MoneyFormat.percent(report.yieldAfter))",
                      systemImage: "chart.line.uptrend.xyaxis")
                    .font(.subheadline.monospacedDigit())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
            }

            if let researchId = report.completedResearchId {
                Label("研究「\(Catalog.research(id: researchId)?.name ?? researchId)」が完了",
                      systemImage: "flask.fill")
                    .font(.subheadline)
                    .foregroundStyle(.green)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
            }

            if problemsCount > 0 {
                Button(action: onShowProblems) {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                        Text("\(problemsCount)")
                            .monospacedDigit()
                        Spacer(minLength: 0)
                        Text("見る")
                        Image(systemName: "chevron.right")
                    }
                    .font(.subheadline.bold())
                    .foregroundStyle(.red)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.red.opacity(0.12)))
                    .contentShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }

            Button(action: onClose) {
                Text("OK")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(24)
        .presentationDetents([.medium])
    }

    /// 大きな数値（アイコン＋値）。ラベル文字は出さず accessibilityLabel に入れる
    private func bigNumber(systemImage: String, value: String, label: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.bold().monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemBackground)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(label) \(value)"))
    }
}
