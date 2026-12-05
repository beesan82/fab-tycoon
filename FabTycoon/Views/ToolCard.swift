import SwiftUI

// MARK: - ToolCard（装置をタップしたときの下部カード）
// 設計書 design/ui-redesign-2026-12-02.md §3.8。シートにせず ContentView の自前オーバーレイで出す。
// 段は 2 つ（コンパクト 168pt／展開 56%）。上端グラバーのドラッグかタップで切り替える。
// コンパクト面：見出し（サムネ・ID・Lv・状態）、MetricCell 3 つ、固定 5 ボタン（検査装置で異常中は欠陥分析を足して 6）。
// 展開面：数値だけの 2 列グリッド。売却はカード下段を確認の行に差し替える（confirmationDialog は使わない）。
// 状態の判定（ToolCardInfo・ToolCardStatus）は MapScene の FloorDrawData のランプ判定と同じ順で、変えていない。

/// ToolCard の高さの段
enum ToolCardDetent: Int {
    case compact
    case expanded
}

struct ToolCard: View {
    @EnvironmentObject private var store: GameStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let toolId: UUID
    var onClose: () -> Void
    var onMove: (UUID) -> Void
    var onOpenGlossary: (String) -> Void
    var onOpenBuild: (ProcessType?) -> Void
    /// 欠陥分析（検査工程の装置からだけ開く）。DefectCard を開く（§3.6(e) の入口の 1 つ）
    var onOpenDefect: () -> Void
    /// 次工程アシスト（line-build U5）：この装置の次の工程のゴーストを下流の置き場の候補に出す。引数は (この装置, 次の工程)
    var onNextProcess: (UUID, ProcessType) -> Void = { _, _ in }

    @State private var detent: ToolCardDetent = .compact
    @State private var showsLearnPage = false
    /// 売却の確認中（カード下段を確認の行に差し替える）
    @State private var confirmsSell = false
    /// 回転・倉庫が失敗したときの 1 行（数秒で消す）
    @State private var actionMessage: String?
    @State private var actionMessageNonce = 0
    /// 失敗でカードを横に振る回数
    @State private var shakeCount: CGFloat = 0

    static let compactHeight: CGFloat = 168
    static let expandedFraction: CGFloat = 0.56
    static let actionMessageSeconds: Double = 3

    var body: some View {
        if let info = ToolCardInfo(state: store.state, derived: store.derived, toolId: toolId) {
            card(info)
        } else {
            EmptyView()
        }
    }

    // MARK: カード本体

    private func card(_ info: ToolCardInfo) -> some View {
        VStack(spacing: 0) {
            grabber
            if showsLearnPage {
                learnPage(info)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    header(info)
                    metricsRow(info)
                }
                .padding(.horizontal, 12)
                if detent == .expanded {
                    ScrollView {
                        detailGrid(info)
                            .padding(12)
                    }
                } else {
                    Spacer(minLength: 0)
                }
                Group {
                    if confirmsSell {
                        sellConfirmRow(info)
                    } else {
                        actionRow(info)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }
        }
        .frame(maxWidth: .infinity)
        .modifier(ToolCardHeightModifier(detent: detent))
        .background(RoundedRectangle(cornerRadius: 18).fill(.regularMaterial))
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .overlay(alignment: .top) {
            if let actionMessage {
                Label(actionMessage, systemImage: "exclamationmark.circle")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.red.opacity(0.9)))
                    .padding(.top, 18)
                    .onTapGesture { withAnimation { self.actionMessage = nil } }
                    .transition(.opacity)
            }
        }
        .shadow(color: .black.opacity(0.15), radius: 8, y: -2)
        .modifier(ToolCardShake(animatableData: shakeCount))
        .padding(.horizontal, 8)
        .task(id: actionMessageNonce) {
            guard actionMessage != nil else { return }
            try? await Task.sleep(for: .seconds(Self.actionMessageSeconds))
            guard !Task.isCancelled else { return }
            withAnimation { actionMessage = nil }
        }
        .onChange(of: toolId) { _, _ in
            // 別の装置へ移ったら本体の面に戻す（高さは保つ）
            showsLearnPage = false
            confirmsSell = false
            actionMessage = nil
        }
    }

    /// 上端のグラバー（上へドラッグで展開、下へで縮める。コンパクトで下へなら閉じる。タップでも切り替え）と閉じる（44pt）
    private var grabber: some View {
        ZStack {
            Capsule()
                .fill(Color.secondary.opacity(0.5))
                .frame(width: 40, height: 5)
                .frame(maxWidth: .infinity)
                .frame(height: 24)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 8)
                        .onEnded { value in
                            let dy = value.translation.height
                            if dy < -40 {
                                setDetent(.expanded)
                            } else if dy > 40 {
                                if detent == .compact {
                                    onClose()
                                } else {
                                    setDetent(.compact)
                                }
                            }
                        }
                )
                .onTapGesture {
                    setDetent(detent == .compact ? .expanded : .compact)
                }
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(Text("高さ切替"))
            HStack {
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("閉じる"))
            }
            .padding(.trailing, 2)
        }
        .frame(height: 24)
        .frame(maxWidth: .infinity)
    }

    private func setDetent(_ next: ToolCardDetent) {
        withAnimation(.easeOut(duration: 0.2)) { detent = next }
    }

    // MARK: コンパクト面

    /// 1 行目：サムネ 48pt、ID＋Lv、状態ランプ＋アイコン、律速なら flame。2 行目に機種名（.caption）
    private func header(_ info: ToolCardInfo) -> some View {
        HStack(alignment: .center, spacing: 10) {
            EquipmentThumbnail(model: info.model)
                .frame(width: 48, height: 48)
                .grayscale(info.status == .standby ? 1 : 0)
                .opacity(info.status == .standby ? 0.5 : 1)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("\(info.model.id) #\(info.serial)")
                        .font(.headline.monospacedDigit())
                        .lineLimit(1)
                    Text("Lv\(info.tool.level)")
                        .font(.caption.bold())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                    statusMark(info.status)
                    if info.isBottleneck {
                        Image(systemName: "flame.fill")
                            .foregroundStyle(.red)
                            .accessibilityLabel(Text("律速"))
                    }
                    Spacer(minLength: 0)
                }
                Text(info.model.name)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    /// 状態ランプ＋状態アイコン。ラベル文字はコンパクト面では a11y にだけ使う
    private func statusMark(_ status: ToolCardStatus) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(status.lampColor)
                .overlay(Circle().stroke(Color.gray.opacity(status == .idle ? 0.8 : 0), lineWidth: 1))
                .frame(width: 10, height: 10)
            if let symbol = status.symbolName {
                Image(systemName: symbol)
                    .font(.caption)
                    .foregroundStyle(status.lampColor == .white ? Color.secondary : status.lampColor)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(status.label))
    }

    /// 2 行目：稼働率・待ち FOUP・工程 WPH
    private func metricsRow(_ info: ToolCardInfo) -> some View {
        let process = info.model.process
        return HStack(spacing: 16) {
            MetricCell(systemImage: "gauge.with.dots.needle.50percent",
                       value: MoneyFormat.percent(info.utilization, digits: 0), label: Copy.utilization)
            MetricCell(systemImage: "hourglass", value: "\(info.waitingLots)", label: ToolCardStatus.waiting.label)
            MetricCell(systemImage: "speedometer",
                       value: MoneyFormat.decimal(store.derived.wph(process), digits: 1), label: Copy.processWPH)
            Spacer(minLength: 0)
        }
    }

    /// 3 行目：固定 5 ボタン（改良・移動・回転・倉庫・その他）。検査装置で異常中は先頭に欠陥分析を足す。
    /// ルートに次の工程がある装置は「次工程」を足す（line-build U5。⑦PKG では出さない）
    private func actionRow(_ info: ToolCardInfo) -> some View {
        let state = store.state
        let showsDefect = info.model.process == .inspection && state.activeExcursion != nil
        let nextProcess = LinePlanner.nextProcess(after: info.model.process, state: state)
        return HStack(alignment: .top, spacing: 8) {
            if showsDefect {
                IconButton44(systemImage: "waveform.path.ecg", label: Copy.defect, tint: .orange, isSelected: true) {
                    onOpenDefect()
                }
            }
            if let nextProcess {
                nextProcessButton(info, next: nextProcess)
            }
            upgradeButton(info)
            IconButton44(systemImage: "arrow.up.and.down.and.arrow.left.and.right", label: Copy.move) {
                onMove(info.tool.id)
            }
            IconButton44(systemImage: "rotate.right", label: Copy.rotate) {
                rotate(info)
            }
            IconButton44(systemImage: "archivebox", label: Copy.storage,
                         tint: info.status == .standby ? .orange : .accentColor) {
                if store.removePlacedToolToStorage(toolId: info.tool.id) {
                    onClose()
                } else {
                    fail(Copy.stockerFull)
                }
            }
            moreMenu(info, showsDefect: showsDefect)
        }
        .frame(maxWidth: .infinity)
    }

    /// 次工程（line-build U5・§4.2）：次の工程のアイコン＋右下に plus（44pt、工程色）。文字は出さず a11y「次工程」
    private func nextProcessButton(_ info: ToolCardInfo, next: ProcessType) -> some View {
        Button {
            onNextProcess(info.tool.id, next)
        } label: {
            Image(systemName: next.symbolName)
                .font(.title3)
                .foregroundStyle(next.accent)
                .frame(width: 44, height: 44)
                .background(RoundedRectangle(cornerRadius: 10).fill(next.accent.opacity(0.12)))
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "plus.circle.fill")
                        .font(.caption.bold())
                        .foregroundStyle(next.accent)
                        .background(Circle().fill(Color(.systemBackground)))
                        .offset(x: 3, y: 3)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(Copy.nextProcess))
    }

    /// 改良：prominent のアイコン、下に価格、その下にライン WPH の FromTo。最大 Lv は「MAX」で無効
    private func upgradeButton(_ info: ToolCardInfo) -> some View {
        let state = store.state
        let cost = info.upgradeCostYen
        let canUpgrade = cost.map { state.cashYen >= $0 } ?? false
        return VStack(spacing: 2) {
            Button {
                store.upgrade(info.tool.id)
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title3)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!canUpgrade)
            .accessibilityLabel(Text(Copy.upgrade))
            if let cost {
                Text(MoneyFormat.yen(cost))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(canUpgrade ? Color.secondary : Color.red)
                    .lineLimit(1)
                FromTo(from: store.derived.lineWPH,
                       to: Engine.lineWPHAfterUpgrading(state: state, instanceId: info.tool.id))
                    .font(.caption2)
                    .lineLimit(1)
            } else {
                Text("MAX")
                    .font(.caption2.bold())
                    .foregroundStyle(.secondary)
            }
        }
        .fixedSize()
    }

    /// その他：売却（＋返金額）／学ぶ／この工程を買う。平常時の検査装置は欠陥分析もここに入れる
    private func moreMenu(_ info: ToolCardInfo, showsDefect: Bool) -> some View {
        Menu {
            Button(role: .destructive) {
                withAnimation(.easeOut(duration: 0.15)) { confirmsSell = true }
            } label: {
                Label("\(Copy.sell) +\(MoneyFormat.yen(Engine.sellRefundYen(instance: info.instance)))",
                              systemImage: "yensign.circle")
            }
            Button {
                withAnimation(.easeOut(duration: 0.2)) { showsLearnPage = true }
            } label: {
                Label("学ぶ", systemImage: "book")
            }
            Button {
                onOpenBuild(info.model.process)
            } label: {
                Label("この工程を買う", systemImage: "plus.circle")
            }
            if info.model.process == .inspection && !showsDefect {
                Button {
                    onOpenDefect()
                } label: {
                    Label(Copy.defect, systemImage: "waveform.path.ecg")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .frame(width: 44, height: 44)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.12)))
                .contentShape(Rectangle())
        }
        .accessibilityLabel(Text("その他"))
    }

    // MARK: 売却の確認（カード下段を差し替える）

    private func sellConfirmRow(_ info: ToolCardInfo) -> some View {
        let state = store.state
        let derived = store.derived
        let process = info.model.process
        let refund = Engine.sellRefundYen(instance: info.instance)
        let after = Engine.lineWPHAfterSelling(state: state, instanceId: info.tool.id)
        let unitsAfter = Engine.activeUnitsAfterSelling(state: state, instanceId: info.tool.id)
        // 稼働台数が 0 になる、またはライン WPH が 0 になる売却は「ライン停止」（旧 sellMessage と同じ 2 条件）
        let emptiesProcess = derived.units(process) > 0 && unitsAfter == 0
        let stopsLine = emptiesProcess || (after <= 0 && derived.lineWPH > 0)
        // 買い戻せない：工程が空になり、売った後の資金でこの工程の最安機種が買えない（旧 sellMessage と同じ判定）
        let cannotBuyBack: Bool = {
            guard emptiesProcess, let cheapest = Engine.cheapestModelPriceYen(state: state, process: process) else {
                return false
            }
            return state.cashYen + refund < cheapest
        }()
        return VStack(alignment: .leading, spacing: 6) {
            if stopsLine {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.octagon.fill")
                    Text("ライン停止")
                    if cannotBuyBack {
                        Text("買い戻し不可")
                    }
                }
                .font(.caption.bold())
                .foregroundStyle(.red)
            }
            HStack(spacing: 8) {
                IconButton44(systemImage: "chevron.left", label: Copy.back, tint: .secondary) {
                    withAnimation(.easeOut(duration: 0.15)) { confirmsSell = false }
                }
                FromTo(from: derived.lineWPH, to: after, systemImage: "speedometer")
                    .font(.subheadline.bold())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Button(role: .destructive) {
                    if store.sellEquipment(info.tool.id) {
                        onClose()
                    }
                } label: {
                    Text("\(Copy.sell) +\(MoneyFormat.yen(refund))")
                        .font(.headline.monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            }
        }
    }

    // MARK: 失敗

    private func rotate(_ info: ToolCardInfo) {
        guard !store.rotatePlacedTool(toolId: info.tool.id) else { return }
        fail(Self.rotateFailureReason(state: store.state, toolId: info.tool.id))
    }

    /// カードを横に振る＋触覚フィードバック＋1 行
    private func fail(_ text: String) {
        withAnimation { actionMessage = text }
        actionMessageNonce += 1
        withAnimation(.linear(duration: 0.4)) { shakeCount += 1 }
        UINotificationFeedbackGenerator().notificationOccurred(.error)
    }

    /// rotatePlacedTool は Bool しか返さないので、失敗の種類は同じ検証（配置エラー → ロット退避）をなぞって決める。
    /// 文言は「回転できない」「ストッカー満杯」の 2 種（toolPlacementError の文は付け足さない、§3.8）
    static func rotateFailureReason(state: GameState, toolId: UUID) -> String {
        guard let layout = state.fab.layout,
              let tool = state.fab.placed.first(where: { $0.id == toolId })
        else { return Copy.cannotRotate }
        let rotation = (((tool.rotation % 360) + 360) % 360 + 90) % 360
        let others = state.fab.placed.filter { $0.id != toolId }
        if layout.toolPlacementError(tool, origin: tool.origin, rotation: rotation, among: others) != nil {
            return Copy.cannotRotate
        }
        return Copy.stockerFull
    }

    // MARK: 展開面（数値だけの 2 列グリッド）

    private func detailGrid(_ info: ToolCardInfo) -> some View {
        let state = store.state
        let derived = store.derived
        let process = info.model.process
        let standby = Engine.standbyCount(state: state, process: process)
        let unit = Engine.unitWPH(model: info.model, level: info.tool.level, state: state)
        let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
        return LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
            gridCell("speedometer", Copy.processWPH, MoneyFormat.decimal(derived.wph(process), digits: 2))
            gridCell("square.stack", "台数", standby > 0 ? "\(derived.units(process)) +\(standby)" : "\(derived.units(process))")
            gridCell("repeat", "パス", "\(info.passes)")
            gridCell("checkmark.seal.fill", "歩留まり", MoneyFormat.percent(derived.processYields[process] ?? 0))
            if process == .inspection {
                gridCell("magnifyingglass", "検出率", MoneyFormat.percent(derived.detectionRate))
            }
            gridCell("gauge.with.dots.needle.33percent", "1台",
                     MoneyFormat.decimal(info.status == .standby ? 0 : unit, digits: 2))
            gridCell("tray.full", "ポート", "\(info.portLots)/\(info.tool.ports.count)")
        }
    }

    /// アイコン＋ラベル（4 字以内）＋値
    private func gridCell(_ systemImage: String, _ label: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 16)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(value)
                .font(.subheadline.bold().monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: 学ぶ面（現行のまま。入口が「その他」メニューに移っただけ）

    private func learnPage(_ info: ToolCardInfo) -> some View {
        let glossaryId = Self.glossaryEntryId(for: info.model, state: store.state)
        return VStack(spacing: 0) {
            HStack {
                Button {
                    withAnimation(.easeOut(duration: 0.2)) { showsLearnPage = false }
                } label: {
                    Label(Copy.back, systemImage: "chevron.left")
                        .font(.subheadline)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.borderless)
                Spacer()
                Text(info.model.name)
                    .font(.subheadline.bold())
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                if let glossaryId {
                    Button {
                        onOpenGlossary(glossaryId)
                    } label: {
                        Label("図鑑で読む", systemImage: "books.vertical")
                            .font(.subheadline)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 6)
            ScrollView {
                Group {
                    if let education = Catalog.education(for: info.model.id) {
                        ToolEducationBlock(education: education)
                    } else {
                        Text("この装置の解説はまだありません")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
        }
    }

    /// 装置の図鑑エントリ（Catalog.equipmentGlossaryId、Engine.glossaryEntries に解放済みで載っているときだけ）
    static func glossaryEntryId(for model: EquipmentModel, state: GameState) -> String? {
        let id = Catalog.equipmentGlossaryId(model.id)
        let entry = Engine.glossaryEntries(state: state).first { $0.id == id && $0.kind == .equipment }
        return entry?.unlocked == true ? id : nil
    }

    // MARK: 文言（同じ語を a11y と表示で使い回す）

    private enum Copy {
        static let utilization = "稼働率"
        static let processWPH = "工程WPH"
        static let upgrade = "改良"
        static let move = "移動"
        static let rotate = "回転"
        static let storage = "倉庫"
        static let sell = "売却"
        static let defect = "欠陥分析"
        static let nextProcess = "次工程"
        static let back = "戻る"
        static let cannotRotate = "回転できない"
        static let stockerFull = "ストッカー満杯"
    }
}

// MARK: - 状態

/// 装置の状態（MapScene のランプ色と対応：緑＝稼働、黄＝待ち、青＝行き先なし、灰＝未接続／非対応、赤＝異常の原因）
enum ToolCardStatus: Equatable {
    /// 歩留まり異常（activeExcursion）の原因装置
    case excursion
    /// 入口・出口のどちらかがレールにつながっていない
    case unconnected
    /// 現在ノード非対応で稼働しない
    case standby
    /// 処理済みロットの行き先が無い
    case noDestination
    /// 処理中のポートがある
    case running
    /// 処理待ち・払い出し待ちのロットだけ
    case waiting
    /// ポートが空
    case idle

    /// 短いラベル（§3.8 の表）。コンパクト面では a11y にだけ使う
    var label: String {
        switch self {
        case .excursion: return "異常"
        case .unconnected: return "未接続"
        case .standby: return "非対応"
        case .noDestination: return "行き先なし"
        case .running: return "稼働"
        case .waiting: return "待ち"
        case .idle: return "空き"
        }
    }

    /// ランプの横に出すアイコン（稼働・空きは無し）
    var symbolName: String? {
        switch self {
        case .excursion: return "exclamationmark.triangle.fill"
        case .unconnected: return "powerplug"
        case .standby: return "moon.zzz"
        case .noDestination: return "arrow.uturn.right"
        case .running, .idle: return nil
        case .waiting: return "hourglass"
        }
    }

    var lampColor: Color {
        switch self {
        case .excursion: return .red
        case .unconnected, .standby: return .gray
        case .noDestination: return .blue
        case .running: return .green
        case .waiting: return .yellow
        case .idle: return .white
        }
    }
}

/// カード 1 枚分の表示データ。配置は fab.placed、ポート・稼働率は fab.sim の装置を正とする（FloorDrawData と同じ）
struct ToolCardInfo {
    let tool: ToolInstance
    let model: EquipmentModel
    let instance: EquipmentInstance
    /// 同モデルの通し番号（購入順、1 始まり）
    let serial: Int
    let status: ToolCardStatus
    /// 処理待ち（.waiting）のポート数
    let waitingLots: Int
    /// ロットが載っているポート数
    let portLots: Int
    /// 直近24ゲーム時間の稼働率（busyEMA、0〜1）
    let utilization: Double
    let unconnectedInput: Bool
    let unconnectedOutput: Bool
    /// ルートで工程が最初に現れる順位（工程順バッジ）
    let stepRank: Int?
    /// 現在ノードでのパス数
    let passes: Int
    /// 律速：工程が derived.bottleneck と一致し、待ちがある
    let isBottleneck: Bool
    let upgradeCostYen: Double?

    init?(state: GameState, derived: DerivedState, toolId: UUID) {
        let installed = Engine.installedTools(state: state)
        guard var tool = installed.first(where: { $0.id == toolId }),
              let model = Catalog.model(id: tool.modelId)
        else { return nil }
        let sim = state.fab.sim
        if let simTool = sim?.tools.first(where: { $0.id == toolId }) {
            tool.ports = simTool.ports
            tool.busyEMA = simTool.busyEMA
        }
        let instance = Engine.equipmentInstance(tool)
        self.tool = tool
        self.model = model
        self.instance = instance

        let sameModel = installed
            .filter { $0.modelId == tool.modelId }
            .sorted { ($0.purchasedAt, $0.id.uuidString) < ($1.purchasedAt, $1.id.uuidString) }
        serial = (sameModel.firstIndex(where: { $0.id == toolId }) ?? 0) + 1

        var input = false
        var output = false
        for problem in Engine.layoutProblems(state: state) {
            switch problem {
            case .unconnectedInput(let id, _) where id == toolId:
                input = true
            case .unconnectedOutput(let id, _) where id == toolId:
                output = true
            default:
                break
            }
        }
        unconnectedInput = input
        unconnectedOutput = output

        let nodeId = state.fab.currentNodeId
        let isStandby = !Engine.isActive(model, nodeId: nodeId)
        let states = tool.ports.map { $0.state }
        let stuckDone = tool.ports.contains { port in
            guard port.state == .done, let lotId = port.lotId else { return false }
            return sim?.lots.first(where: { $0.id == lotId })?.destination == nil
        }
        // 原因装置の判定は FloorDrawData の赤ランプと条件を揃える（R2、設計書 §3.1・§7-13、案 A）：
        // ヒント 3 段階目まで進み、かつ現ノードで稼働する Q3 があるときだけ。満たさなければ通常の判定へ
        let hasActiveQ3 = installed.contains { placed in
            guard placed.modelId == "Q3", let q3 = Catalog.model(id: placed.modelId) else { return false }
            return Engine.isActive(q3, nodeId: nodeId)
        }
        let causeToolId = (state.activeExcursion?.hintsRevealed ?? 0) >= 3 && hasActiveQ3
            ? state.activeExcursion?.causeToolId
            : nil
        // 判定順は FloorDrawData のランプと同じ
        if let causeToolId, causeToolId == toolId {
            status = .excursion
        } else if input || output {
            status = .unconnected
        } else if isStandby {
            status = .standby
        } else if stuckDone {
            status = .noDestination
        } else if states.contains(.processing) {
            status = .running
        } else if states.contains(.waiting) || states.contains(.done) {
            status = .waiting
        } else {
            status = .idle
        }

        let waiting = tool.ports.filter { $0.state == .waiting }.count
        waitingLots = waiting
        portLots = tool.ports.filter { $0.lotId != nil }.count
        utilization = min(max(tool.busyEMA, 0), 1)

        let node = Engine.currentNode(state: state)
        let lithoClass = Engine.topLithoClass(state: state)
        stepRank = RouteStepOrder.ranks(node: node, lithoClass: lithoClass)[model.process]
        passes = Engine.passCount(for: model.process, node: node, topLitho: lithoClass)
        isBottleneck = derived.bottleneck == model.process && waiting > 0
        upgradeCostYen = Engine.upgradeCostYen(state: state, instance: instance)
    }
}

// MARK: - この装置について（学ぶ面。旧 EquipmentEducationBlock 相当、§2.3 で文面を変えない）

private struct ToolEducationBlock: View {
    let education: EquipmentEducation

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("概要")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Text(education.summary)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("しくみ")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Text(education.mechanism)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Label("豆知識", systemImage: "lightbulb.fill")
                    .font(.caption.bold())
                    .foregroundStyle(.orange)
                Text(education.trivia)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("代表メーカー：\(education.makers.joined(separator: "、"))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(.tertiarySystemFill)))
    }
}

// MARK: - 失敗時の横振れ

private struct ToolCardShake: GeometryEffect {
    var animatableData: CGFloat

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 8 * sin(animatableData * .pi * 4), y: 0))
    }
}

// MARK: - 高さの段

/// コンパクト＝最小 168pt（中身が収まらない時は伸ばす）、展開＝画面の 56%
private struct ToolCardHeightModifier: ViewModifier {
    let detent: ToolCardDetent

    @ViewBuilder
    func body(content: Content) -> some View {
        switch detent {
        case .compact:
            content.frame(minHeight: ToolCard.compactHeight)
        case .expanded:
            content.containerRelativeFrame(.vertical, alignment: .bottom) { length, _ in
                length * ToolCard.expandedFraction
            }
        }
    }
}
