import SwiftUI

struct StatsView: View {
    @EnvironmentObject private var store: GameStore

    // 事務所シート（ui-redesign §3.15）。操作は置かず、数値を見るだけの場所。
    // 節の順：現在 → 歩留まり → 期間損益 → 目標 → 累計 → 市場イベント。
    // ミッション節は GoalStrip、国庫補助金節は SubsidyCard、異常の案内 2 文は HUD とクイックチップへ移した。
    var body: some View {
        let stats = store.state.stats
        let derived = store.derived
        let currentProduct = Engine.currentProduct(state: store.state)
        List {
            Section("現在") {
                row("時刻", HUDView.clockText(gameHours: store.state.gameHoursElapsed))
                row("ノード", Engine.currentNode(state: store.state).displayName)
                NavigationLink {
                    ProductsView()
                        .navigationTitle("製品")
                        .navigationBarTitleDisplayMode(.inline)
                } label: {
                    row("製品", currentProduct.name)
                }
                row("ラインWPH", MoneyFormat.decimal(derived.lineWPH, digits: 2))
                row("チップ単価", MoneyFormat.yen(derived.currentPriceYen))
                row("収入/分", MoneyFormat.signedYen(derived.incomePerMinuteYen))
                row("ボトルネック", derived.bottleneck?.displayName ?? "—")
                row("市況指数", "\(MoneyFormat.decimal(derived.marketIndex, digits: 2))（\(derived.marketCondition.label)）")
            }
            yieldSection(derived: derived, currentProduct: currentProduct)
            profitSection(stats: stats)
            Section("目標") {
                ForEach(Catalog.milestones) { spec in
                    milestoneRow(spec, derived: derived)
                }
            }
            Section("累計") {
                row("図鑑の解放", "\(Engine.glossaryUnlockedCount(state: store.state))/\(Catalog.glossaryEntryCount)")
                row("売上", MoneyFormat.yen(stats.totalGrossSalesYen))
                row("売上原価", MoneyFormat.yen(stats.totalCogsYen))
                row("粗利", MoneyFormat.yen(stats.totalRevenueYen))
                row("投入ウェハ", "\(MoneyFormat.decimal(stats.totalWafersInput, digits: 1)) 枚")
                row("良品チップ", "\(MoneyFormat.count(stats.totalGoodChips)) 個")
                row("欠陥チップ（検査で廃棄）", "\(MoneyFormat.count(stats.totalDefectChips)) 個")
                row("欠陥による損失", MoneyFormat.yen(stats.defectLossYen))
                row("出荷チップ", "\(MoneyFormat.count(stats.totalShippedChips)) 個")
                row("市場不良チップ", "\(MoneyFormat.count(stats.totalMarketDefectChips)) 個")
                row("市場不良ペナルティ", MoneyFormat.yen(stats.totalMarketPenaltyYen))
                row("解決した歩留まり異常", "\(stats.excursionsResolved) 件")
                row("総稼働", "\(MoneyFormat.decimal(store.state.gameHoursElapsed / 24, digits: 0))日（ゲーム内）")
                row("プレイ時間", MoneyFormat.duration(stats.playSeconds))
            }
            Section("市場イベント") {
                let activeEvents = store.state.market.activeEvents
                if activeEvents.isEmpty {
                    row("発生中のイベント", "なし")
                } else {
                    ForEach(activeEvents, id: \.specId) { active in
                        marketEventRow(active)
                    }
                }
                row("現在のイベント単価倍率", multiplierText(derived.eventPriceFactor))
            }
        }
    }

    // MARK: 歩留まり

    private func yieldSection(derived: DerivedState, currentProduct: ProductSpec) -> some View {
        Section {
            learningRows(derived: derived)
            ForEach(ProcessType.allCases) { process in
                row(process.displayName, MoneyFormat.percent(derived.processYields[process] ?? 0))
            }
            // ライン歩留まりの内訳 = 1 − (1 − 工程歩留まりの積) × 欠陥の残存率 → 製品倍率を欠陥側に適用
            breakdownHeader("ライン歩留まりの内訳")
            breakdownRow("工程歩留まりの積", MoneyFormat.percent(derived.processYieldProduct))
            breakdownRow("学習による欠陥縮小", "欠陥の残存率 \(MoneyFormat.percent(derived.learningDefectScale))")
            breakdownRow("製品の歩留まり倍率", multiplierText(currentProduct.yieldMultiplier))
            if store.state.activeExcursion != nil {
                breakdownRow("歩留まり異常による悪化", "−\(MoneyFormat.decimal(derived.excursionYieldLoss * 100, digits: 1))pt")
            }
            row("＝ ライン歩留まり（検査前）", MoneyFormat.percent(derived.lineYield))
            // 検出率の内訳 = 基礎検出率 ＋ 余裕度ボーナス（上限あり）
            breakdownHeader("検査検出率の内訳")
            breakdownRow("基礎検出率", MoneyFormat.percent(derived.detectionBase))
            breakdownRow("検査能力の余裕度", "×" + MoneyFormat.decimal(derived.detectionHeadroom, digits: 1))
            breakdownRow("余裕度ボーナス", "+" + MoneyFormat.percent(derived.detectionHeadroomBonus))
            if derived.detectionBase + derived.detectionHeadroomBonus > Engine.maxDetectionRate {
                Text("上限\(MoneyFormat.percent(Engine.maxDetectionRate, digits: 0))で頭打ち")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            row("＝ 検査検出率", MoneyFormat.percent(derived.detectionRate))
            row("出荷良品率", MoneyFormat.percent(derived.shippedYield))
            row("市場不良率", MoneyFormat.percent(derived.marketDefectRate))
        } header: {
            Text("歩留まり")
        } footer: {
            learningFootnote
        }
    }

    /// 学習の進み（旧 EntrySheet.learningSection の数値とバー、ui-redesign §3.15）
    @ViewBuilder
    private func learningRows(derived: DerivedState) -> some View {
        let state = store.state
        let node = Engine.currentNode(state: state)
        let learned = state.learningWafers[node.id] ?? 0
        let span = node.yieldMax - node.yieldInit
        let progress = span > 0 ? min(max((derived.learnedYield - node.yieldInit) / span, 0), 1) : 1
        let waferProgress = node.learnWafers > 0 ? min(max(learned / node.learnWafers, 0), 1) : 1
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(node.displayName)の学習")
                Spacer()
                Text(MoneyFormat.percent(derived.learnedYield))
                    .monospacedDigit()
                    .foregroundStyle(derived.isLearning ? Color.orange : Color.green)
            }
            ProgressView(value: progress)
                .tint(derived.isLearning ? .orange : .green)
            Text("\(MoneyFormat.percent(node.yieldInit)) → \(MoneyFormat.percent(node.yieldMax))")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        // 学習枚数の進捗（§4.2）
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("累計投入")
                Spacer()
                Text("\(MoneyFormat.count(learned)) ／ \(MoneyFormat.count(node.learnWafers)) 枚")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: waferProgress)
                .tint(.blue)
        }
        .padding(.vertical, 4)
    }

    /// 学習の脚注（ui-redesign §2.3 の学習本文 2 件。文面は旧 EntrySheet・NodeSwitchSheet のまま）。
    /// ノード移行の 2 文は、移行先を「次のノード」、移行元を「いまのノード」として読む
    @ViewBuilder
    private var learningFootnote: some View {
        let state = store.state
        let fromNode = Engine.currentNode(state: state)
        let fromLearned = state.learningWafers[fromNode.id] ?? 0
        VStack(alignment: .leading, spacing: 6) {
            Text("新しいノードはウェハを流すほど欠陥が減り、歩留まりが上がります。ノードごとの学習枚数は、移行して戻しても保持されます。")
            if let target = Catalog.nextNode(after: fromNode.id), Catalog.isPlayable(nodeId: target.id) {
                let targetLearned = state.learningWafers[target.id] ?? 0
                Text(targetLearned > 0
                     ? "\(target.displayName)では、これまでに流した累計\(MoneyFormat.count(targetLearned))枚分の学習から再開します。"
                     : "\(target.displayName)では歩留まりが初期値 \(MoneyFormat.percent(target.yieldInit)) から学習し直しになります。新しいノードはウェハを流すほど歩留まりが上がります。")
            }
            Text("\(fromNode.displayName)の学習進捗（累計\(MoneyFormat.count(fromLearned))枚）は保持され、戻したときはそこから再開します。")
        }
    }

    // MARK: 期間損益（3 列の表：項目／当期／前期、ui-redesign §3.15）

    private func profitSection(stats: Stats) -> some View {
        let hasPrevious = [stats.plPrevGrossYen, stats.plPrevCogsYen, stats.plPrevPenaltyYen, stats.plPrevNetYen]
            .contains(where: { $0 != 0 })
        let rows: [(String, Double, Double)] = [
            ("売上", stats.plGrossYen, stats.plPrevGrossYen),
            ("売上原価", stats.plCogsYen, stats.plPrevCogsYen),
            ("市場不良ペナルティ", stats.plPenaltyYen, stats.plPrevPenaltyYen),
            ("粗利", stats.plNetYen, stats.plPrevNetYen),
        ]
        return Section("期間損益（ゲーム内24時間）") {
            Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Color.clear
                        .gridCellUnsizedAxes([.horizontal, .vertical])
                    Text("当期")
                    Text("前期")
                }
                .font(.caption.bold())
                .foregroundStyle(.secondary)
                ForEach(rows, id: \.0) { item in
                    GridRow {
                        Text(item.0)
                            .gridColumnAlignment(.leading)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        Text(MoneyFormat.yen(item.1))
                            .monospacedDigit()
                        Text(hasPrevious ? MoneyFormat.yen(item.2) : "—")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    /// 発生中の市場イベント 1 件（名前・残り実時間・効果説明）
    @ViewBuilder
    private func marketEventRow(_ active: ActiveMarketEvent) -> some View {
        let spec = Catalog.marketEvent(id: active.specId)
        VStack(alignment: .leading, spacing: 2) {
            row(spec?.name ?? active.specId, "あと \(MoneyFormat.duration(active.remainingRealSeconds))")
            if let spec {
                Text(spec.effectText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }

    // MARK: 内訳

    private func breakdownHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption.bold())
            .foregroundStyle(.secondary)
    }

    /// 内訳の1行（字下げして小さく表示）
    private func breakdownRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .font(.subheadline)
        .padding(.leading, 12)
    }

    /// 倍率表示（例：×2.8、×1）。ProductsView と同じ形式
    private func multiplierText(_ value: Double) -> String {
        String(format: "×%g", value)
    }

    // MARK: 目標

    @ViewBuilder
    private func milestoneRow(_ spec: MilestoneSpec, derived: DerivedState) -> some View {
        if let hours = store.state.stats.achievedMilestones[spec.id] {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(spec.title)
                        .font(.subheadline.bold())
                    Spacer()
                    // 達成時の gameHoursElapsed をゲーム内時計と同じ「Day N」に換算する
                    Text("Day \(Int(max(hours, 0) / 24) + 1) 達成")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Text(spec.learningNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 2)
        } else {
            let texts = Engine.milestoneProgressTexts(state: store.state, derived: derived, spec: spec)
            VStack(alignment: .leading, spacing: 4) {
                Text(spec.title)
                    .font(.subheadline)
                ProgressView(value: Engine.milestoneProgress(state: store.state, derived: derived, spec: spec))
                Text("現在 \(texts.current) ／ 目標 \(texts.target)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
        }
    }
}

struct ProductsView: View {
    @EnvironmentObject private var store: GameStore

    var body: some View {
        let currentProduct = Engine.currentProduct(state: store.state)
        List {
            Section("製造製品") {
                row("製造中", currentProduct.name)
                ForEach(Catalog.products) { product in
                    productCard(product)
                }
            }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }

    // MARK: 製造製品

    private func productCard(_ product: ProductSpec) -> some View {
        let isCurrent = product.id == store.state.currentProductId
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(product.name)
                    .font(.headline)
                if isCurrent {
                    BadgeView(text: "製造中", systemImage: "checkmark", color: .purple)
                }
            }
            Text(product.description)
                .font(.caption)
                .foregroundStyle(.secondary)
            // 単価・原価率は現在ノードの倍率・加算を反映した値
            Text("ダイ単価 \(MoneyFormat.yen(Engine.diePriceYen(state: store.state, productId: product.id))) × \(product.diesPerWafer)個/ウェハ／歩留まり \(multiplierText(product.yieldMultiplier))／ペナルティ \(multiplierText(product.marketPenaltyMultiplier))／原価率 \(MoneyFormat.percent(Engine.cogsRate(state: store.state, productId: product.id)))")
                .font(.caption.weight(.semibold))
                .monospacedDigit()
            ForEach(product.requirements, id: \.label) { requirement in
                requirementRow(requirement)
            }
            if !isCurrent {
                productSwitchArea(product)
            }
        }
        .padding(.vertical, 4)
    }

    private func requirementRow(_ requirement: ProductRequirement) -> some View {
        let satisfied = Engine.isSatisfied(state: store.state, requirement: requirement)
        let active = requirement.options
            .map { Engine.activeCount(state: store.state, modelIds: $0.modelIds) }
            .max() ?? 0
        return HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: satisfied ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(satisfied ? Color.green : Color.red)
            Text("\(requirement.label)（稼働 \(active)台）")
        }
        .font(.caption)
    }

    private func productSwitchArea(_ product: ProductSpec) -> some View {
        let current = store.derived
        let preview = Engine.derived(state: store.state, asProduct: product.id)
        // 切替の操作は EntryCard へ移した（事務所は見るだけ、ui-redesign §3.15）。ここは比較だけ
        return VStack(alignment: .leading, spacing: 6) {
            fromToRow("単価",
                      from: MoneyFormat.yen(current.currentPriceYen),
                      to: MoneyFormat.yen(preview.currentPriceYen),
                      improved: preview.currentPriceYen > current.currentPriceYen + 1e-9)
            fromToRow("ライン歩留まり",
                      from: MoneyFormat.percent(current.lineYield),
                      to: MoneyFormat.percent(preview.lineYield),
                      improved: preview.lineYield > current.lineYield + 1e-9)
        }
    }

    /// From→To 行。改善時のみ緑
    private func fromToRow(_ title: String, from: String, to: String, improved: Bool) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text("\(from) → \(to)")
                .monospacedDigit()
                .bold()
                .foregroundStyle(improved ? Color.green : Color.secondary)
        }
        .font(.subheadline)
    }

    /// 倍率表示（例：×2.8、×1）
    private func multiplierText(_ value: Double) -> String {
        String(format: "×%g", value)
    }
}

// MARK: - 図鑑

struct GlossaryView: View {
    @EnvironmentObject private var store: GameStore

    var body: some View {
        let entries = Engine.glossaryEntries(state: store.state)
        let unlockedCount = entries.filter { $0.unlocked }.count
        NavigationStack {
            List {
                Section {
                    HStack {
                        Text("解放")
                        Spacer()
                        Text("\(unlockedCount)/\(entries.count)")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("装置は所有すると、用語は目標の達成や出来事で解放されます。")
                }
                entrySection("装置", entries.filter { $0.kind == .equipment })
                entrySection("工程", entries.filter { $0.kind == .process })
                entrySection("用語", entries.filter { $0.kind == .term })
            }
            .navigationTitle("図鑑")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: String.self) { entryId in
                GlossaryDetailView(entryId: entryId)
            }
        }
    }

    private func entrySection(_ title: String, _ entries: [GlossaryEntryInfo]) -> some View {
        Section(title) {
            ForEach(entries) { entry in
                entryRow(entry)
            }
        }
    }

    @ViewBuilder
    private func entryRow(_ entry: GlossaryEntryInfo) -> some View {
        if entry.unlocked {
            NavigationLink(value: entry.id) {
                HStack(spacing: 8) {
                    Text(entry.title)
                    if !entry.isRead {
                        BadgeView(text: "NEW", systemImage: nil, color: .orange)
                    }
                    Spacer()
                    if let term = Catalog.glossaryTerm(id: entry.id) {
                        Text(term.category)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } else {
            // 未解放は本文を見せない（リンクにしない）
            HStack(spacing: 8) {
                Image(systemName: "lock.fill")
                    .foregroundStyle(.secondary)
                Text(entry.title)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("未解放")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct GlossaryDetailView: View {
    @EnvironmentObject private var store: GameStore

    let entryId: String

    private var model: EquipmentModel? {
        Catalog.equipment.first { Catalog.equipmentGlossaryId($0.id) == entryId }
    }

    private var process: ProcessType? {
        ProcessType.allCases.first { Catalog.processGlossaryId($0) == entryId }
    }

    private var term: GlossaryTerm? {
        Catalog.glossaryTerm(id: entryId)
    }

    private var title: String {
        model?.name ?? process?.displayName ?? term?.term ?? "図鑑"
    }

    var body: some View {
        List {
            if let model {
                equipmentContent(model)
            } else if let process {
                processContent(process)
            } else if let term {
                termContent(term)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            store.markGlossaryRead(entryId)
        }
    }

    @ViewBuilder
    private func equipmentContent(_ model: EquipmentModel) -> some View {
        Section("装置") {
            row("モデル名", model.name)
            row("価格", MoneyFormat.yen(model.priceYen))
            row("公称WPH", "\(MoneyFormat.decimal(model.nominalWPH, digits: 0)) WPH")
            row("対応工程", model.process.displayName)
        }
        if let education = Catalog.education(for: model.id) {
            Section("概要") {
                bodyText(education.summary)
            }
            Section("しくみ") {
                bodyText(education.mechanism)
            }
            Section("豆知識") {
                bodyText(education.trivia)
            }
            Section("主なメーカー") {
                bodyText(education.makers.joined(separator: "、"))
            }
        }
    }

    @ViewBuilder
    private func processContent(_ process: ProcessType) -> some View {
        Section("工程について") {
            bodyText(process.educationText)
        }
        Section("前後の工程とのつながり") {
            bodyText(process.connectionNote)
        }
        Section("現実の所要時間") {
            bodyText(process.realDurationText)
        }
    }

    @ViewBuilder
    private func termContent(_ term: GlossaryTerm) -> some View {
        Section {
            BadgeView(text: term.category, systemImage: "book", color: .blue)
            bodyText(term.body)
        }
    }

    private func bodyText(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }
}
