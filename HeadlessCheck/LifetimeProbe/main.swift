import Foundation

// 寿命実測プローブ（design/improvement-plan-2026-12-06.md §2.1.5）
//
// HeadlessCheck（886 件の合否）とは別枠の計測。判定帯は持たない。
// Models の公開 API だけでスクリプトプレイヤーを動かし、天井到達時刻 T_ceil・補助時刻・停滞時刻を測る。
//
// ビルド（リポジトリのルートで）:
//   swiftc -O FabTycoon/Models/*.swift FabTycoon/Persistence/SaveManager.swift \
//       HeadlessCheck/LifetimeProbe/main.swift -o /tmp/fab-lifetime
//
// 実行:
//   /tmp/fab-lifetime --phase baseline                          # 2 型 × シード 1〜5 を順に走らせて summary まで作る
//   /tmp/fab-lifetime --phase baseline --type standard --seed 3 # 1 本だけ（.csv と .result を書く）
//   /tmp/fab-lifetime --phase baseline --summarize              # 既存の .result から summary だけ作り直す
//   /tmp/fab-lifetime --offline-timing [--out DIR]              # S3：C-1 の参考計測（OfflineProgress.advance 43,200 秒 × 3 回 × 2 状態）
// オプション: --types standard,idle  --seeds 1,2,3,4,5  --days 30  --out verify/lifetime
//
// 段階（--phase）:
//   baseline … 天井の条件はベースラインの列に固定（研究 = 現行カタログ全件、ノード n14、学習飽和 n14、条件 (d) なし）
//   それ以外（s1, s3 など）… カタログから動的に判定する
//     (a) Catalog.research の全 id、(b)(c) playable のうち並び順位が最大のノード、
//     (d) n7 が playable のときだけ「L3 が 1 台以上稼働 ＋ canSelectProduct("highperf")」
//
// 判断の実装上の解釈（測定前に決めたもの。結果を見て変えない）:
//   - 判断は 5 仮想秒ごとに 1 回、1〜8 の上から「実行できた物」を 1 つだけ行う。条件を満たしても実行できなかった項目は次へ進む。
//   - 4 の「移行後に止まった工程の最安機種を買う」は、稼働台数 0 の工程があるとき（移行の直後）に毎回の判断で先に見る。
//   - 6 の律速への増設と 4 の買い足しは、倉庫に未配置の装置があるあいだは行わない（倉庫行きの装置を積み増さないため）。
//   - 7 の増床は、同じ装置について 1 回だけ試す。増床しても自動配置の位置が無ければ、その装置は倉庫に残る（「置けずに残った装置」として記録）。
//   - 停滞時刻の「行動」は、研究の開始・装置の購入・増床・ノード移行の要求・詰まり回復。改良と製品の切替は数えない。
//   - 詰まり回復（BRIEF-s1a2）：各セッションの終了時、セッション中のロット完了（stats.completedLots の増分）が 0 で
//     ライン WPH > 0 なら、プレイヤーが Engine.buy で買って配置された装置のうち最も新しい、まだ配置されている 1 台を
//     Engine.removePlacedToolToStorage で倉庫へ外す（購入前後の installedTools の差分で id を特定。倉庫行きの購入は対象外）。
//     外した装置は回復の対象から除く。倉庫からの再配置などほかの判断は従来どおり。
//   - 置き直し防止（BRIEF-s1a3）：詰まり回復で外した装置の id を記録し、判断 7 の倉庫からの配置・増床の対象から外す
//     （倉庫にほかの装置があればそちらを試し、外した装置しか無ければ何もしない）。外してすぐ置き直して再び詰まる繰り返しを防ぐ。
//   - 購入ガードの読み替え（BRIEF-s1a4）：4a・6 の「倉庫に未配置の装置がない」は、詰まり回復で外した装置を除いて判定する。
//   - 天井の条件は、プレイ中は判断のたび、不在の後はセッション開始時に確かめる。不在中に満たされた場合は次のセッション開始の時刻になる。
//     全研究完了の補助時刻だけは、研究の期限（開始時刻 ＋ 所要時間）の正確な値を使う。
//   - 市況のランダムウォーク（Engine.swift の Double.random 直書き）と装置の UUID は差し替えられないので、同じシードでも結果は揺れる。

// MARK: - 乱数（SplitMix64）

final class SplitMix64 {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    func next() -> UInt64 {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// [0, 1) の一様乱数（上位 53 ビット）
    func unit() -> Double {
        Double(next() >> 11) / Double(UInt64(1) << 53)
    }
}

// MARK: - 引数

struct Options {
    var phase = "baseline"
    var types: [String] = ["standard", "idle"]
    var seeds: [UInt64] = [1, 2, 3, 4, 5]
    var days = 30
    var outDir = "verify/lifetime"
    var summarizeOnly = false
    /// S3（設計 §2.3.7）：C-1 の参考計測だけを行う
    var offlineTiming = false
}

func parseOptions() -> Options {
    var options = Options()
    var args = Array(CommandLine.arguments.dropFirst())
    func value(_ name: String) -> String {
        guard !args.isEmpty else {
            print("引数 \(name) の値がありません")
            exit(2)
        }
        return args.removeFirst()
    }
    while !args.isEmpty {
        let arg = args.removeFirst()
        switch arg {
        case "--phase": options.phase = value(arg)
        case "--type": options.types = [value(arg)]
        case "--types": options.types = value(arg).split(separator: ",").map { String($0) }
        case "--seed": options.seeds = [UInt64(value(arg)) ?? 1]
        case "--seeds": options.seeds = value(arg).split(separator: ",").compactMap { UInt64(String($0)) }
        case "--days": options.days = Int(value(arg)) ?? 30
        case "--out": options.outDir = value(arg)
        case "--summarize": options.summarizeOnly = true
        case "--offline-timing": options.offlineTiming = true
        default:
            print("不明な引数: \(arg)")
            exit(2)
        }
    }
    for type in options.types where playStyles[type] == nil {
        print("不明な型: \(type)（standard / idle）")
        exit(2)
    }
    return options
}

// MARK: - プレイ型

struct Session {
    /// 0 時からの秒
    let startOfDay: Double
    let duration: Double
}

struct PlayStyle {
    let name: String
    let label: String
    let sessions: [Session]
    /// 初日の最初のセッションの長さ
    let firstSessionDuration: Double
}

let playStyles: [String: PlayStyle] = [
    "standard": PlayStyle(
        name: "standard", label: "標準",
        sessions: [
            Session(startOfDay: 7.5 * 3_600, duration: 600),
            Session(startOfDay: 12.5 * 3_600, duration: 600),
            Session(startOfDay: 19 * 3_600, duration: 1_800),
            Session(startOfDay: 22.5 * 3_600, duration: 900),
        ],
        firstSessionDuration: 1_800
    ),
    "idle": PlayStyle(
        name: "idle", label: "放置寄り",
        sessions: [
            Session(startOfDay: 8 * 3_600, duration: 600),
            Session(startOfDay: 21 * 3_600, duration: 600),
        ],
        firstSessionDuration: 1_800
    ),
]

// MARK: - 天井の定義

struct CeilingSpec {
    let researchIds: [String]
    let nodeId: String
    let requireFlagship: Bool
}

func ceilingSpec(phase: String) -> CeilingSpec {
    let dynamicNode = Catalog.nodes.filter { Catalog.isPlayable(nodeId: $0.id) }.last?.id ?? Catalog.startingNodeId
    let dynamic = CeilingSpec(
        researchIds: Catalog.research.map { $0.id },
        nodeId: dynamicNode,
        requireFlagship: Catalog.isPlayable(nodeId: "n7")
    )
    if phase == "baseline" {
        let fixed = CeilingSpec(researchIds: Catalog.research.map { $0.id }, nodeId: "n14", requireFlagship: false)
        if fixed.nodeId != dynamic.nodeId || fixed.requireFlagship != dynamic.requireFlagship {
            print("警告: baseline の固定条件（n14・(d) なし）とカタログからの動的判定（\(dynamic.nodeId)・(d) \(dynamic.requireFlagship)）が食い違う。S1 適用後のツリーで baseline を走らせていないか確認すること")
        }
        return fixed
    }
    return dynamic
}

struct CeilingStatus {
    var research = false
    var node = false
    var learning = false
    var flagship = false
    var all = false
}

func ceilingStatus(state: GameState, spec: CeilingSpec) -> CeilingStatus {
    var status = CeilingStatus()
    status.research = spec.researchIds.allSatisfy { state.research.completedIds.contains($0) }
    status.node = state.fab.currentNodeId == spec.nodeId
    if let node = Catalog.node(id: spec.nodeId) {
        let threshold = 3 * node.learnWafers * Engine.researchEffects(state: state).learnWafersMultiplier
        status.learning = (state.learningWafers[spec.nodeId] ?? 0) >= threshold
    }
    if spec.requireFlagship {
        status.flagship = Engine.activeCount(state: state, modelIds: ["L3"]) >= 1
            && Engine.canSelectProduct(state: state, productId: "highperf")
    } else {
        status.flagship = true
    }
    status.all = status.research && status.node && status.learning && status.flagship
    return status
}

// MARK: - スクリプトプレイヤー

/// 研究の優先：① .unlock 系を費用の安い順、② オフライン系、③ 残りを費用の安い順
func researchTier(_ spec: ResearchSpec) -> Int {
    switch spec.effect {
    case .unlock: return 0
    case .offlineEfficiency, .offlineCap: return 1
    default: return 2
    }
}

/// 次に優先する研究（進行中の物を除き、前提が済んでいて未完了の物の先頭）
func topResearchCandidate(state: GameState) -> ResearchSpec? {
    let completed = state.research.completedIds
    let available = Catalog.research.enumerated().filter { item in
        let spec = item.element
        return !completed.contains(spec.id)
            && spec.id != state.research.inProgressId
            && (spec.prerequisiteId.map { completed.contains($0) } ?? true)
    }
    let sorted = available.sorted { a, b in
        let ta = researchTier(a.element)
        let tb = researchTier(b.element)
        if ta != tb { return ta < tb }
        if a.element.costYen != b.element.costYen { return a.element.costYen < b.element.costYen }
        return a.offset < b.offset
    }
    return sorted.first?.element
}

enum Action: String {
    case excursionHint = "異常:ヒント"
    case excursionCountermeasure = "異常:対策"
    case subsidy = "補助金申請"
    case research = "研究開始"
    case buyStopped = "移行後の買い足し"
    case nodeSwitch = "ノード移行要求"
    case product = "製品切替"
    case buyBottleneck = "律速へ増設"
    case placeStored = "倉庫から配置"
    case expand = "増床"
    case upgrade = "改良"

    /// 停滞判定で「行動」に数えるか（研究・購入・移行）
    var countsAsProgress: Bool {
        switch self {
        case .research, .buyStopped, .nodeSwitch, .buyBottleneck, .expand: return true
        default: return false
        }
    }
}

final class Player {
    var expansionTriedToolIds: Set<UUID> = []
    var actionCounts: [String: Int] = [:]
    /// プレイヤーが Engine.buy で買って配置された装置の instance id（購入順。末尾が最新）
    var purchasedToolStack: [UUID] = []
    /// 詰まり回復で倉庫へ外した装置の instance id（判断 7 の再配置の対象から外す）
    var jamRemovedToolIds: Set<UUID> = []

    static let jamRecoveryActionName = "詰まり回復:装置を外す"

    /// Engine.buy の呼び出し。購入前後の installedTools の差分で配置された新しい id を特定し、スタックに積む
    /// （倉庫行きになった購入は installedTools に現れないので積まない。verify/diag4 と同じ方法）
    private func buyTracked(state: inout GameState, modelId: String, now: Date) -> Bool {
        let before = Set(Engine.installedTools(state: state).map { $0.id })
        guard Engine.buy(state: &state, modelId: modelId, now: now) else { return false }
        for tool in Engine.installedTools(state: state) where !before.contains(tool.id) {
            purchasedToolStack.append(tool.id)
        }
        return true
    }

    /// 詰まり回復（セッション終了時に呼ぶ）：セッション中のロット完了が 0 で、ライン WPH > 0 なら、
    /// スタックの末尾からまだ配置されている装置を 1 台倉庫へ外す。外した装置はスタックから除く。外したら true
    func recoverFromJam(state: inout GameState, completedLotsInSession: Int) -> Bool {
        guard completedLotsInSession == 0, Engine.derived(state: state).lineWPH > 0 else { return false }
        let placedIds = Set(Engine.installedTools(state: state).map { $0.id })
        guard let index = purchasedToolStack.lastIndex(where: { placedIds.contains($0) }) else { return false }
        let toolId = purchasedToolStack[index]
        guard Engine.removePlacedToolToStorage(state: &state, toolId: toolId) else { return false }
        purchasedToolStack.remove(at: index)
        jamRemovedToolIds.insert(toolId)
        actionCounts[Player.jamRecoveryActionName, default: 0] += 1
        return true
    }

    /// 判断 1 回。実行した行動（無ければ nil）
    func decide(state: inout GameState, now: Date) -> Action? {
        let action = decideInner(state: &state, now: now)
        if let action {
            actionCounts[action.rawValue, default: 0] += 1
        }
        return action
    }

    private func decideInner(state: inout GameState, now: Date) -> Action? {
        // 1. 異常：候補が 1 工程になるまでヒント、1 工程になったら対策
        if state.activeExcursion != nil {
            let candidates = Engine.excursionCandidates(state: state)
            if candidates.count > 1 {
                if Engine.revealExcursionHint(state: &state) { return .excursionHint }
            } else if let process = candidates.first {
                let result = Engine.applyExcursionCountermeasure(state: &state, process: process)
                if result == .resolved || result == .wrongProcess { return .excursionCountermeasure }
            }
        }

        // 2. 補助金
        if Engine.canApplySubsidy(state: state, now: now), Engine.applySubsidy(state: &state, now: now) {
            return .subsidy
        }

        // 3. 研究（進行中でなければ、優先の先頭を費用が資金の 60% 以下なら開始）
        if state.research.inProgressId == nil, let spec = topResearchCandidate(state: state),
           spec.costYen <= state.cashYen * 0.6,
           Engine.startResearch(state: &state, researchId: spec.id, now: now) {
            return .research
        }

        // 4a・6 の購入ガード：詰まり回復で外した装置を除いて、倉庫に未配置の装置が無いこと（BRIEF-s1a4）
        let storageEmpty = state.fab.storedEquipment.allSatisfy { jamRemovedToolIds.contains($0.id) }
        let switchPending = state.fab.nodeSwitch.pendingNodeId != nil

        // 4a. 移行後：止まった工程（稼働台数 0）の最安機種を買う
        if storageEmpty && !switchPending {
            let d = Engine.derived(state: state)
            for process in ProcessType.allCases where d.units(process) == 0 {
                let cheapest = Catalog.models(for: process)
                    .filter { Engine.lockReasons(model: $0, state: state).isEmpty }
                    .min { Engine.purchasePriceYen(state: state, model: $0) < Engine.purchasePriceYen(state: state, model: $1) }
                if let model = cheapest, buyTracked(state: &state, modelId: model.id, now: now) {
                    return .buyStopped
                }
            }
        }

        // 4b. ノード移行：次のノードが解放済みで、止まる工程の最安機種の合計 × 1.2 以上の資金があれば排出モードで要求
        if !switchPending, let next = Catalog.nextNode(after: state.fab.currentNodeId),
           Engine.canSwitchNode(state: state, toNodeId: next.id) {
            var atNext = state
            atNext.fab.currentNodeId = next.id
            var required = 0.0
            var buyable = true
            for process in Engine.stoppedProcesses(state: state, atNode: next.id) {
                if let price = Engine.cheapestModelPriceYen(state: atNext, process: process) {
                    required += price
                } else {
                    buyable = false
                }
            }
            if buyable, state.cashYen >= required * 1.2,
               Engine.requestNodeSwitch(state: &state, toNodeId: next.id, mode: .drain) {
                return .nodeSwitch
            }
        }

        // 5. 製品：選べる製品のうち収入/分が最大の物へ（現製品より 5% 以上高い場合だけ）
        let current = Engine.derived(state: state)
        var best: (id: String, income: Double)? = nil
        for product in Catalog.products where Engine.canSelectProduct(state: state, productId: product.id) {
            let income = Engine.derived(state: state, asProduct: product.id).incomePerMinuteYen
            if best == nil || income > best!.income {
                best = (product.id, income)
            }
        }
        if let best, best.id != state.currentProductId, best.income > 0,
           best.income > max(current.incomePerMinuteYen, 0) * 1.05,
           Engine.switchProduct(state: &state, productId: best.id) {
            return .product
        }

        // 6. 律速への増設（買った後の資金が「次に優先する研究の費用 × 0.5」を下回るなら買わない）
        let reserve = (topResearchCandidate(state: state)?.costYen ?? 0) * 0.5
        if storageEmpty && !switchPending, let bottleneck = current.bottleneck {
            let candidates = Catalog.models(for: bottleneck)
                .filter { Engine.buyBlockReason(state: state, modelId: $0.id) == nil }
                .map { (model: $0, price: Engine.purchasePriceYen(state: state, model: $0)) }
                .sorted { $0.price < $1.price }
            if let pick = candidates.first(where: {
                Engine.lineWPHAfterAdding(state: state, modelId: $0.model.id) > current.lineWPH
            }), state.cashYen - pick.price >= reserve,
               buyTracked(state: &state, modelId: pick.model.id, now: now) {
                return .buyBottleneck
            }
        }

        // 7. 倉庫の装置：自動配置の位置があれば置く。無ければ（その装置について 1 回だけ）増床する
        //    詰まり回復で外した装置は対象にしない（倉庫にそれしか無ければ何もしない）
        if let stored = state.fab.storedEquipment.first(where: { !jamRemovedToolIds.contains($0.id) }) {
            let tool = ToolInstance(instance: stored)
            if let spot = Engine.autoPlaceOrigin(state: state, tool: tool),
               Engine.placeStoredTool(state: &state, toolId: stored.id, origin: spot.origin, rotation: spot.rotation) {
                return .placeStored
            }
            if !expansionTriedToolIds.contains(stored.id), Engine.canExpandFab(state: state),
               Engine.expandFab(state: &state) {
                expansionTriedToolIds.insert(stored.id)
                return .expand
            }
        }

        // 8. 律速工程の装置の改良（ライン WPH が上がり、費用が資金の 50% 以下の物のうち最安）
        if let bottleneck = current.bottleneck {
            let nodeId = state.fab.currentNodeId
            var pick: (id: UUID, cost: Double)? = nil
            for tool in Engine.installedTools(state: state) {
                guard let model = Catalog.model(id: tool.modelId), model.process == bottleneck,
                      Engine.isActive(model, nodeId: nodeId),
                      let cost = Engine.upgradeCostYen(state: state, instance: Engine.equipmentInstance(tool)),
                      cost <= state.cashYen * 0.5
                else { continue }
                if let p = pick, p.cost <= cost { continue }
                if Engine.lineWPHAfterUpgrading(state: state, instanceId: tool.id) > current.lineWPH {
                    pick = (tool.id, cost)
                }
            }
            if let pick, Engine.upgrade(state: &state, instanceId: pick.id) {
                return .upgrade
            }
        }
        return nil
    }
}

// MARK: - 1 本の実行

struct RunResult {
    var phase: String
    var type: String
    var seed: UInt64
    var days: Int
    var tCeil: Double?
    var reach14: Double?
    var reach7: Double?
    var l3: Double?
    var allResearch: Double?
    var stagnation: Double?
    var lastProgressAtStagnation: Double?
    var wallSeconds: Double
    var finalStatus: CeilingStatus
    var finalNode: String
    var finalCash: Double
    var finalResearchDone: Int
    var researchTotal: Int
    var stuckStored: Int
    var excursionsStarted: Int
    var excursionsResolved: Int
    var actionCounts: [String: Int]
}

let epoch = Date(timeIntervalSince1970: 1_800_000_000)

func num(_ value: Double, _ digits: Int = 2) -> String {
    String(format: "%.\(digits)f", value)
}

func runOne(phase: String, style: PlayStyle, seed: UInt64, days: Int, spec: CeilingSpec, outDir: String) -> RunResult {
    let wallStart = Date()
    let excursionRNG = SplitMix64(seed: seed &* 0x1000_0001 &+ 0xA5A5)
    let eventRNG = SplitMix64(seed: seed &* 0x2000_0003 &+ 0x5A5A)
    Engine.excursionRandomUnit = { excursionRNG.unit() }
    Engine.eventRandomUnit = { eventRNG.unit() }

    var state = GameState.initial(now: epoch)
    let player = Player()
    let firstStart = style.sessions[0].startOfDay
    // 0 日目の 0 時（最初のセッションの開始が epoch になるように置く）
    let midnight0 = epoch.timeIntervalSince1970 - firstStart
    let endTime = epoch.timeIntervalSince1970 + Double(days) * 86_400

    var result = RunResult(
        phase: phase, type: style.name, seed: seed, days: days,
        tCeil: nil, reach14: nil, reach7: nil, l3: nil, allResearch: nil, stagnation: nil,
        lastProgressAtStagnation: nil, wallSeconds: 0, finalStatus: CeilingStatus(), finalNode: "",
        finalCash: 0, finalResearchDone: 0, researchTotal: spec.researchIds.count, stuckStored: 0,
        excursionsStarted: 0, excursionsResolved: 0, actionCounts: [:]
    )
    var researchDoneAt: [String: Double] = [:]
    var lastProgress = epoch.timeIntervalSince1970
    var lastExcursionKey: String? = nil

    var csv = "elapsed_h,day,mode,cash_yen,node,research_done,line_wph,line_yield,income_per_min_yen,tools_placed,tools_stored,excursions_started,excursions_resolved,product\n"
    func rel(_ t: Double) -> Double { t - epoch.timeIntervalSince1970 }

    func record(_ t: Double, mode: String) {
        let d = Engine.derived(state: state)
        let elapsed = rel(t)
        csv += "\(num(elapsed / 3_600, 4)),\(Int(elapsed / 86_400)),\(mode),\(num(state.cashYen, 0)),\(state.fab.currentNodeId),"
        csv += "\(state.research.completedIds.count),\(num(d.lineWPH, 3)),\(num(d.lineYield, 4)),\(num(d.incomePerMinuteYen, 0)),"
        csv += "\(Engine.installedTools(state: state).count),\(state.fab.storedEquipment.count),"
        csv += "\(result.excursionsStarted),\(state.stats.excursionsResolved),\(state.currentProductId)\n"
    }

    /// 研究・補助金を仮想時刻で精算する（研究の完了時刻は期限の正確な値で残す）
    func settle(_ t: Double) {
        if let id = state.research.inProgressId, let started = state.research.inProgressStartedAt,
           let researchSpec = Catalog.research(id: id) {
            let due = started.timeIntervalSince1970 + researchSpec.durationSeconds
            if Engine.settleResearchIfDue(state: &state, now: Date(timeIntervalSince1970: t)) != nil {
                researchDoneAt[id] = due
            }
        }
        Engine.settleSubsidyIfDue(state: &state, now: Date(timeIntervalSince1970: t))
    }

    func trackExcursion() {
        if let excursion = state.activeExcursion {
            let key = "\(excursion.specId)@\(excursion.startedAtGameHours)"
            if key != lastExcursionKey {
                result.excursionsStarted += 1
                lastExcursionKey = key
            }
        } else {
            lastExcursionKey = nil
        }
    }

    /// 天井・補助時刻・停滞を確かめる
    func observe(_ t: Double) {
        let elapsed = rel(t)
        if result.reach14 == nil && state.fab.currentNodeId == "n14" { result.reach14 = elapsed }
        if result.reach7 == nil && state.fab.currentNodeId == "n7" { result.reach7 = elapsed }
        if result.l3 == nil && Engine.ownedCount(state: state, modelIds: ["L3"]) >= 1 { result.l3 = elapsed }
        if result.allResearch == nil && spec.researchIds.allSatisfy({ state.research.completedIds.contains($0) }) {
            let latest = spec.researchIds.compactMap { researchDoneAt[$0] }.max() ?? t
            result.allResearch = rel(latest)
        }
        if result.tCeil == nil && ceilingStatus(state: state, spec: spec).all { result.tCeil = elapsed }
        if result.stagnation == nil && t - lastProgress >= 86_400 {
            result.stagnation = rel(lastProgress + 86_400)
            result.lastProgressAtStagnation = rel(lastProgress)
        }
    }

    var lastEnd: Double? = nil
    let sampleInterval = 300
    var finished = false
    dayLoop: for day in 0..<days {
        for (index, session) in style.sessions.enumerated() {
            let start = midnight0 + Double(day) * 86_400 + session.startOfDay
            if start >= endTime { break dayLoop }
            let sessionLength = (day == 0 && index == 0) ? style.firstSessionDuration : session.duration
            // 不在：研究・補助金を先に精算してからオフライン進行（GameStore と同じ順）
            if let end = lastEnd {
                let gap = start - end
                settle(start)
                if gap > 60 {
                    _ = Engine.offlineProgress(state: &state, elapsedRealSeconds: gap)
                } else if gap > 0 {
                    Engine.tick(state: &state, dtRealSeconds: gap)
                }
                trackExcursion()
            }
            observe(start)
            record(start, mode: "session_start")
            // 詰まり回復の判定用：このセッション開始時点（不在の精算後）のロット完了累計
            let lotsAtSessionStart = state.stats.completedLots
            // プレイ：1 秒 tick、5 秒ごとに判断
            let seconds = Int(sessionLength)
            for s in 0..<seconds {
                Engine.tick(state: &state, dtRealSeconds: 1.0)
                let t = start + Double(s + 1)
                settle(t)
                trackExcursion()
                if (s + 1) % 5 == 0 {
                    if let action = player.decide(state: &state, now: Date(timeIntervalSince1970: t)),
                       action.countsAsProgress {
                        lastProgress = t
                    }
                    trackExcursion()
                    observe(t)
                }
                if (s + 1) % sampleInterval == 0 && s + 1 < seconds {
                    record(t, mode: "play")
                }
            }
            let end = start + sessionLength
            lastEnd = end
            // 詰まり回復：セッション中にロットが 1 つも完了せず、ライン WPH > 0 なら最後に買った装置を 1 台外す。
            // 購入ではないが、プレイヤーの行動なので停滞判定の lastProgress は更新する
            if player.recoverFromJam(state: &state, completedLotsInSession: state.stats.completedLots - lotsAtSessionStart) {
                lastProgress = end
                record(end, mode: "jam_recovery")
            }
            record(end, mode: "session_end")
            // 天井と停滞の両方が記録できたら打ち切り
            if result.tCeil != nil && result.stagnation != nil {
                finished = true
                break dayLoop
            }
        }
    }
    // 打ち切り時点（30 日目の終わり、または天井＋停滞の記録後）の状態
    let stopTime = finished ? (lastEnd ?? endTime) : endTime
    if !finished {
        // 最後のセッションの後から打ち切りまでの不在も進めてから、達成状況を出す
        if let end = lastEnd, stopTime > end {
            settle(stopTime)
            _ = Engine.offlineProgress(state: &state, elapsedRealSeconds: stopTime - end)
        }
        observe(stopTime)
        record(stopTime, mode: "cutoff")
    }

    result.finalStatus = ceilingStatus(state: state, spec: spec)
    result.finalNode = state.fab.currentNodeId
    result.finalCash = state.cashYen
    result.finalResearchDone = spec.researchIds.filter { state.research.completedIds.contains($0) }.count
    result.stuckStored = state.fab.storedEquipment.count
    result.excursionsResolved = state.stats.excursionsResolved
    result.actionCounts = player.actionCounts
    result.wallSeconds = Date().timeIntervalSince(wallStart)

    let base = "\(outDir)/\(phase)-\(style.name)-\(seed)"
    do {
        try csv.write(toFile: base + ".csv", atomically: true, encoding: .utf8)
        try resultText(result).write(toFile: base + ".result", atomically: true, encoding: .utf8)
    } catch {
        print("書き込みに失敗: \(base) \(error)")
    }
    return result
}

// MARK: - 結果ファイル（key=value）

func opt(_ value: Double?) -> String {
    value.map { num($0, 1) } ?? "NA"
}

func resultText(_ r: RunResult) -> String {
    var lines: [String] = []
    lines.append("phase=\(r.phase)")
    lines.append("type=\(r.type)")
    lines.append("seed=\(r.seed)")
    lines.append("days=\(r.days)")
    lines.append("t_ceil_s=\(opt(r.tCeil))")
    lines.append("reach14_s=\(opt(r.reach14))")
    lines.append("reach7_s=\(opt(r.reach7))")
    lines.append("l3_s=\(opt(r.l3))")
    lines.append("all_research_s=\(opt(r.allResearch))")
    lines.append("stagnation_s=\(opt(r.stagnation))")
    lines.append("last_progress_at_stagnation_s=\(opt(r.lastProgressAtStagnation))")
    lines.append("wall_s=\(num(r.wallSeconds, 2))")
    lines.append("final_a_research=\(r.finalStatus.research)")
    lines.append("final_b_node=\(r.finalStatus.node)")
    lines.append("final_c_learning=\(r.finalStatus.learning)")
    lines.append("final_d_flagship=\(r.finalStatus.flagship)")
    lines.append("final_node=\(r.finalNode)")
    lines.append("final_cash_yen=\(num(r.finalCash, 0))")
    lines.append("final_research_done=\(r.finalResearchDone)/\(r.researchTotal)")
    lines.append("stuck_stored=\(r.stuckStored)")
    lines.append("excursions_started=\(r.excursionsStarted)")
    lines.append("excursions_resolved=\(r.excursionsResolved)")
    let actions = r.actionCounts.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: " ")
    lines.append("actions=\(actions)")
    return lines.joined(separator: "\n") + "\n"
}

func readResults(outDir: String, phase: String) -> [[String: String]] {
    let files = (try? FileManager.default.contentsOfDirectory(atPath: outDir)) ?? []
    var results: [[String: String]] = []
    for file in files.sorted() where file.hasPrefix(phase + "-") && file.hasSuffix(".result") {
        guard let text = try? String(contentsOfFile: outDir + "/" + file, encoding: .utf8) else { continue }
        var dict: [String: String] = [:]
        for line in text.split(separator: "\n") {
            guard let eq = line.firstIndex(of: "=") else { continue }
            dict[String(line[..<eq])] = String(line[line.index(after: eq)...])
        }
        if dict["phase"] == phase { results.append(dict) }
    }
    return results
}

// MARK: - 集約（summary-<段階>.md）

func median(_ values: [Double]) -> Double? {
    guard !values.isEmpty else { return nil }
    let s = values.sorted()
    let n = s.count
    return n % 2 == 1 ? s[n / 2] : (s[n / 2 - 1] + s[n / 2]) / 2
}

func duration(_ seconds: Double?) -> String {
    guard let seconds else { return "—" }
    let hours = seconds / 3_600
    let days = Int(hours / 24)
    let rest = hours - Double(days) * 24
    return "\(days)日\(num(rest, 1))時間（\(num(hours, 1)) h）"
}

func writeSummary(outDir: String, phase: String, spec: CeilingSpec, days: Int) {
    let results = readResults(outDir: outDir, phase: phase)
    var md = "# 寿命実測 summary（段階: \(phase)）\n\n"
    md += "- 生成: LifetimeProbe（`HeadlessCheck/LifetimeProbe/main.swift`）。設計書 `design/improvement-plan-2026-12-06.md` §2.1.5。\n"
    md += "- 時刻はすべて、最初のセッションの開始（仮想時刻 1_800_000_000）からの経過。不在中に満たされた条件は次のセッション開始の時刻で記録（全研究完了だけは研究期限の正確な値）。\n"
    md += "- 天井の条件: (a) 研究 \(spec.researchIds.count) 件すべて完了、(b) 現ノード \(spec.nodeId)、(c) learningWafers[\(spec.nodeId)] ≥ 3 × learnWafers × 学習倍率"
    md += spec.requireFlagship ? "、(d) L3 稼働 ＋ 高性能チップ選択可\n" : "、(d) なし\n"
    md += "- 打ち切り: 仮想 \(days) 日。停滞 = 研究開始・購入・増床・ノード移行要求・詰まり回復が 24 仮想時間続けて無かった最初の時刻（最後の行動 ＋ 24 時間）。\n"
    md += "- 乱数: 異常・市場イベントは SplitMix64（シード別）。市況のランダムウォークと装置 UUID は固定できないので、同じシードでも揺れる。\n\n"

    let types = ["standard", "idle"].filter { t in results.contains { $0["type"] == t } }
    let metrics: [(key: String, label: String)] = [
        ("t_ceil_s", "T_ceil（天井到達）"),
        ("reach14_s", "14nm 到達"),
        ("reach7_s", "7nm 到達"),
        ("l3_s", "L3 導入"),
        ("all_research_s", "全研究完了"),
        ("stagnation_s", "停滞時刻"),
        ("last_progress_at_stagnation_s", "停滞前の最後の行動"),
    ]
    for type in types {
        let rows = results.filter { $0["type"] == type }
        let label = playStyles[type ?? ""]?.label ?? type ?? "?"
        md += "## \(label)（\(type)）— \(rows.count) 本\n\n"
        md += "| 指標 | 到達 | 中央値 | 最小 | 最大 |\n|---|---|---|---|---|\n"
        for metric in metrics {
            let values = rows.compactMap { $0[metric.key].flatMap { Double($0) } }
            md += "| \(metric.label) | \(values.count)/\(rows.count) | \(duration(median(values))) | \(duration(values.min())) | \(duration(values.max())) |\n"
        }
        md += "\n各シード:\n\n"
        md += "| シード | T_ceil | 14nm | 全研究 | 停滞 | 打ち切り時 (a)(b)(c)(d) | 研究 | 最終ノード | 置けずに残った装置 | 異常 発生/解決 | 実行時間 |\n"
        md += "|---|---|---|---|---|---|---|---|---|---|---|\n"
        for row in rows.sorted(by: { (UInt64($0["seed"] ?? "") ?? 0) < (UInt64($1["seed"] ?? "") ?? 0) }) {
            func h(_ key: String) -> String {
                guard let v = row[key].flatMap({ Double($0) }) else { return "未到達" }
                return "\(num(v / 3_600, 1)) h"
            }
            func mark(_ key: String) -> String { row[key] == "true" ? "○" : "×" }
            md += "| \(row["seed"] ?? "?") | \(h("t_ceil_s")) | \(h("reach14_s")) | \(h("all_research_s")) | \(h("stagnation_s")) | "
            md += "\(mark("final_a_research"))\(mark("final_b_node"))\(mark("final_c_learning"))\(mark("final_d_flagship")) | "
            md += "\(row["final_research_done"] ?? "?") | \(row["final_node"] ?? "?") | \(row["stuck_stored"] ?? "?") | "
            md += "\(row["excursions_started"] ?? "?")/\(row["excursions_resolved"] ?? "?") | \(row["wall_s"] ?? "?") 秒 |\n"
        }
        md += "\n"
        let notReached = rows.filter { $0["t_ceil_s"] == "NA" }.count
        if notReached > 0 {
            md += "- \(notReached) 本は \(days) 日以内に天井未到達（打ち切り時の達成状況は上の表の ○×）。\n\n"
        }
        md += "行動の回数（シード別）:\n\n"
        for row in rows.sorted(by: { (UInt64($0["seed"] ?? "") ?? 0) < (UInt64($1["seed"] ?? "") ?? 0) }) {
            md += "- シード \(row["seed"] ?? "?"): \(row["actions"] ?? "")\n"
        }
        md += "\n"
    }

    let walls = results.compactMap { $0["wall_s"].flatMap { Double($0) } }
    md += "## プローブの実行時間\n\n"
    md += "- 1 本あたり: 中央値 \(num(median(walls) ?? 0, 1)) 秒、最小 \(num(walls.min() ?? 0, 1)) 秒、最大 \(num(walls.max() ?? 0, 1)) 秒（\(walls.count) 本、合計 \(num(walls.reduce(0, +), 1)) 秒）\n"
    do {
        try md.write(toFile: "\(outDir)/summary-\(phase).md", atomically: true, encoding: .utf8)
        print("summary: \(outDir)/summary-\(phase).md")
    } catch {
        print("summary の書き込みに失敗: \(error)")
    }
}

// MARK: - C-1 の参考計測（S3、design/improvement-plan-2026-12-06.md §2.3.7）
// 復帰時のオフライン精算（OfflineProgress.advance）の所要時間を、上限 12 時間・効率 100% の状態で測る。
// 状態は 2 つ：①新規ゲームに全研究（S3 の 4 件を含む）を完了させた物、②HeadlessCheck R3 の性能用レイアウト
// （48×48・装置 60 台・レール 300 セル以上。main.swift の「R3. 性能計測」の組み立てを写した物）に同じ研究を完了させた物。
// それぞれ 43,200 秒の不在を 3 回（毎回同じ状態の写しから）測り、最小と中央値を出す。値はこの VM（Linux）のもので、実機の値ではない。

/// 全研究を完了済みにする（研究の効果だけが要るので、completedIds に直接入れる）
func offlineTimingCompleteAllResearch(_ state: inout GameState) {
    state.research.completedIds = Set(Catalog.research.map { $0.id })
    state.research.inProgressId = nil
    state.research.inProgressStartedAt = nil
}

/// HeadlessCheck R3 の性能用レイアウト（main.swift「R3. 性能計測（48×48・装置60台）」と同じ組み立て）。ウォームアップ 400 tick 済み
func offlineTimingR3State() -> GameState {
    var state = GameState.initial()
    guard var layout = state.fab.layout else {
        print("R3 状態：新規ゲームに layout が無い")
        exit(1)
    }
    var parcels = Set<ParcelCoord>()
    for y in 0...2 {
        for x in 0...2 {
            parcels.insert(ParcelCoord(x: x, y: y))
        }
    }
    layout.parcels = parcels

    // レール：同じ位置のセルは先に置いたものを残す
    var rails: [RailCell] = []
    var railSeen = Set<GridPoint>()
    func rail(_ x: Int, _ y: Int, _ direction: RailDirection, _ kind: RailCellKind) {
        let point = GridPoint(x: x, y: y)
        guard railSeen.insert(point).inserted else { return }
        rails.append(RailCell(point: point, direction: direction, kind: kind))
    }
    let laneYs = [5, 11, 19, 27, 35, 43]
    for (index, y) in laneYs.enumerated() {
        let eastbound = index % 2 == 0
        for x in 0...46 {
            if eastbound {
                if x == 46 { rail(x, y, .south, .corner) } else { rail(x, y, .east, .straight) }
            } else {
                if x == 0 { rail(x, y, .south, .corner) } else { rail(x, y, .west, .straight) }
            }
        }
        if index + 1 < laneYs.count {
            let nextY = laneYs[index + 1]
            let turnX = eastbound ? 46 : 0
            for turnY in (y + 1)..<nextY {
                rail(turnX, turnY, .south, .straight)
            }
            rail(turnX, nextY, eastbound ? .west : .east, .corner)
        }
    }
    rail(0, 44, .south, .straight)
    rail(0, 45, .east, .corner)
    for x in 1...46 { rail(x, 45, .east, .straight) }
    rail(47, 45, .north, .corner)
    for y in stride(from: 44, through: 6, by: -1) { rail(47, y, .north, .straight) }
    rail(47, 5, .west, .corner)
    layout.rails = rails
    layout.stocker = Stocker(origin: GridPoint(x: 3, y: 6))
    layout.entry = EntryPort(origin: GridPoint(x: 1, y: 6))
    layout.shipping = ShippingPort(origin: GridPoint(x: 9, y: 9))

    // 装置：パス1はレールに4近傍で接する原点だけ、パス2は通常の first-fit（いずれも y → x・回転 0）
    let fillerIds = ["L4", "L3", "L2", "D2", "E3", "I2", "C2", "Q3", "P3", "D3", "E2", "Q2", "P2",
                     "L1", "D1", "E1", "I1", "C1", "Q1", "P1",
                     "L1", "D1", "E1", "I1", "C1", "Q1", "P1",
                     "L1", "D1", "E1", "I1", "C1", "Q1", "P1",
                     "L1", "D1", "E1", "I1", "C1", "Q1", "P1", "D1",
                     "L1", "D1", "E1", "I1", "C1", "Q1", "P1"]
    let railPoints = Set(layout.rails.map { $0.point })
    let width = ((layout.parcels.map { $0.x }.max() ?? 0) + 1) * FloorLayout.parcelSize
    let height = ((layout.parcels.map { $0.y }.max() ?? 0) + 1) * FloorLayout.parcelSize
    func touchesRail(_ tool: ToolInstance, origin: GridPoint) -> Bool {
        let footprint = FloorLayout.cells(origin: origin, size: FloorLayout.footprintSize(modelId: tool.modelId, rotation: 0))
        return footprint.contains { cell in RailDirection.ordered.contains { railPoints.contains(cell.moved($0)) } }
    }
    var placed = state.fab.placed
    var newTools: [ToolInstance] = []
    var leftovers: [ToolInstance] = []
    for tool in fillerIds.map({ ToolInstance(instance: EquipmentInstance(modelId: $0)) }) {
        var result: ToolInstance? = nil
        pass1: for y in 0..<height {
            for x in 0..<width {
                let origin = GridPoint(x: x, y: y)
                guard touchesRail(tool, origin: origin) else { continue }
                if let candidate = layout.placed(tool, origin: origin, rotation: 0, among: placed) {
                    result = candidate
                    break pass1
                }
            }
        }
        if let placedTool = result {
            placed.append(placedTool)
            newTools.append(placedTool)
        } else {
            leftovers.append(tool)
        }
    }
    for tool in leftovers {
        pass2: for y in 0..<height {
            for x in 0..<width {
                if let candidate = layout.placed(tool, origin: GridPoint(x: x, y: y), rotation: 0, among: placed) {
                    placed.append(candidate)
                    newTools.append(candidate)
                    break pass2
                }
            }
        }
    }
    for tool in newTools {
        state.fab.equipment.append(EquipmentInstance(id: tool.id, modelId: tool.modelId))
    }
    state.fab.placed = placed
    state.fab.layout = layout
    state.fab.sim = nil
    // ウォームアップ 400 tick（実100秒。R3 と同じ）
    for _ in 0..<400 {
        Engine.tick(state: &state, dtRealSeconds: 0.25)
    }
    print("  R3 状態: 区画 \(layout.parcels.count)  レール \(layout.rails.count)セル  配置 \(state.fab.placed.count)台  ロット \(state.fab.sim?.lots.count ?? 0)")
    return state
}

func offlineTimingSeconds(_ d: Duration) -> Double {
    Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
}

func runOfflineTiming(outDir: String) {
    let elapsed = 43_200.0
    let runs = 3
    var md = "# C-1 参考計測：オフライン精算の所要時間（S3）\n\n"
    md += "- **この VM（Linux）の値で、実機の値ではない。** 実機の計測は申し送り（設計 §3.4）。\n"
    md += "- 生成: LifetimeProbe `--offline-timing`（`HeadlessCheck/LifetimeProbe/main.swift`）。設計書 `design/improvement-plan-2026-12-06.md` §2.3.7。\n"
    md += "- 計測: `OfflineProgress.advance(state:elapsedRealSeconds: 43_200)` を \(runs) 回（毎回同じ状態の写しから）、`ContinuousClock` で測る。\n\n"
    md += "| 状態 | 上限 | 効率 | 本シミュレーション | 外挿 | 最小 | 中央値 | 各回 |\n|---|---|---|---|---|---|---|---|\n"

    // ウォームアップ中に異常・市場イベントが起きないようにする（HeadlessCheck R3 と同じ乱数固定。計測する advance は乱数を使わない）
    Engine.excursionRandomUnit = { 0.999_999 }
    Engine.eventRandomUnit = { 0.999_999 }
    var initialState = GameState.initial()
    offlineTimingCompleteAllResearch(&initialState)
    print("== C-1 参考計測（この VM の値で、実機の値ではない） ==")
    var r3State = offlineTimingR3State()
    offlineTimingCompleteAllResearch(&r3State)

    let clock = ContinuousClock()
    for (label, base) in [("①新規ゲーム＋全研究", initialState), ("②R3 性能レイアウト＋全研究", r3State)] {
        var times: [Double] = []
        var lastReport: SimOfflineReport? = nil
        for _ in 0..<runs {
            var copy = base
            var report: SimOfflineReport? = nil
            let d = clock.measure {
                report = OfflineProgress.advance(state: &copy, elapsedRealSeconds: elapsed)
            }
            times.append(offlineTimingSeconds(d))
            lastReport = report
        }
        let cap = Engine.offlineCapSeconds(state: base)
        let efficiency = Engine.offlineEfficiency(state: base)
        let minTime = times.min() ?? 0
        let medianTime = median(times) ?? 0
        let simMin = lastReport?.simulatedGameMinutes ?? 0
        let extMin = lastReport?.extrapolatedGameMinutes ?? 0
        let each = times.map { num($0, 3) + "秒" }.joined(separator: "・")
        print("  \(label): 上限 \(num(cap, 0))秒  効率 \(num(efficiency * 100, 0))%  本シミュレーション \(num(simMin, 0))分  外挿 \(num(extMin, 0))分  "
            + "最小 \(num(minTime, 3))秒  中央値 \(num(medianTime, 3))秒（\(each)）")
        md += "| \(label) | \(num(cap, 0))秒 | \(num(efficiency * 100, 0))% | \(num(simMin, 0))分 | \(num(extMin, 0))分 | "
            + "\(num(minTime, 3))秒 | \(num(medianTime, 3))秒 | \(each) |\n"
    }

    do {
        try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
        let path = (outDir as NSString).appendingPathComponent("offline-timing.md")
        try md.write(toFile: path, atomically: true, encoding: .utf8)
        print("  書き出し: \(path)")
    } catch {
        print("結果を書けない: \(outDir) \(error)")
        exit(1)
    }
}

// MARK: - main

let options = parseOptions()
if options.offlineTiming {
    runOfflineTiming(outDir: options.outDir)
    exit(0)
}
let spec = ceilingSpec(phase: options.phase)
do {
    try FileManager.default.createDirectory(atPath: options.outDir, withIntermediateDirectories: true)
} catch {
    print("出力先を作れない: \(options.outDir) \(error)")
    exit(1)
}

if !options.summarizeOnly {
    for type in options.types {
        guard let style = playStyles[type] else { continue }
        for seed in options.seeds {
            let r = runOne(phase: options.phase, style: style, seed: seed, days: options.days, spec: spec,
                           outDir: options.outDir)
            print("\(options.phase) \(type) seed=\(seed): T_ceil=\(duration(r.tCeil)) 14nm=\(duration(r.reach14)) "
                + "全研究=\(duration(r.allResearch)) 停滞=\(duration(r.stagnation)) 実行時間=\(num(r.wallSeconds, 1))秒")
        }
    }
}
writeSummary(outDir: options.outDir, phase: options.phase, spec: spec, days: options.days)
