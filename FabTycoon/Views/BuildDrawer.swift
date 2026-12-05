import SwiftUI

// MARK: - 建設ドロワー
// 設計書 design/ui-redesign-2026-12-02.md §3.9。ドック「建設」から下に出す自前オーバーレイ（シートにしない）。
// 高さ 240pt 固定（ヘッダ 48＋フィルタ 48＋タイル列 132＋余白）。表示中もマップは触れる。
// ヘッダは 装置／倉庫／レール の 3 択。レールは説明を挟まずドロワーを閉じてレールモードに入る。
// タイルをタップすると placement をセットして閉じ、ゴーストは MapScene が出す。長押しで機種名と From→To を吹き出しで出す。

struct BuildDrawer: View {
    @EnvironmentObject private var store: GameStore

    @Binding var placement: PlacementRequest?
    var onClose: () -> Void
    var onEnterRailMode: () -> Void

    /// ドロワーの高さ（§3.9）
    static let height: CGFloat = 240

    var body: some View {
        VStack(spacing: 0) {
            header
            switch store.buildDrawerTab {
            case .storage:
                BuildStorageRow(placement: $placement, onClose: onClose)
            case .shop, .rail:
                BuildShopRow(placement: $placement, onClose: onClose)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
        .background(RoundedRectangle(cornerRadius: 18).fill(.regularMaterial))
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .shadow(color: .black.opacity(0.15), radius: 8, y: -2)
        .padding(.horizontal, 8)
    }

    // MARK: ヘッダ（3 択のアイコンセグメント＋閉じる）

    private var header: some View {
        let stored = store.state.fab.storedEquipment.count
        let showsTab = store.buildDrawerTab == .storage ? BuildDrawerTab.storage : BuildDrawerTab.shop
        return HStack(spacing: 8) {
            HStack(spacing: 4) {
                segment(systemImage: "cube.fill", label: "装置", isSelected: showsTab == .shop) {
                    store.buildDrawerTab = .shop
                }
                segment(systemImage: "archivebox.fill", label: "倉庫", badge: stored,
                        isSelected: showsTab == .storage) {
                    store.buildDrawerTab = .storage
                }
                // ミッション段 4（レールでつなぐ）の間はレール区分に橙の点（§3.2）
                segment(systemImage: "point.topleft.down.to.point.bottomright.curvepath", label: "レール",
                        dot: Self.isRailMission(store.goal) ? Color.orange : nil, isSelected: false) {
                    onEnterRailMode()
                }
            }
            .padding(2)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(.tertiarySystemFill)))
            Spacer(minLength: 0)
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
        .padding(.horizontal, 10)
        .frame(height: 48)
    }

    private func segment(systemImage: String, label: String, badge: Int = 0, dot: Color? = nil,
                         isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.body)
                if badge > 0 {
                    Text("\(badge)")
                        .font(.caption.bold().monospacedDigit())
                }
            }
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .frame(minWidth: 56, minHeight: 40)
            .padding(.horizontal, 4)
            .background(RoundedRectangle(cornerRadius: 10).fill(isSelected ? Color.accentColor : Color.clear))
            .overlay(alignment: .topTrailing) {
                if let dot {
                    Circle().fill(dot).frame(width: 8, height: 8).padding(4)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private static func isRailMission(_ goal: GoalDisplay) -> Bool {
        if case .mission(let step) = goal { return step == 4 }
        return false
    }
}

// MARK: - 装置（工程フィルタ＋タイル列）

private struct BuildShopRow: View {
    @EnvironmentObject private var store: GameStore
    @Binding var placement: PlacementRequest?
    var onClose: () -> Void

    /// 長押し中の機種（吹き出しを出す）
    @State private var inspectedModelId: String?

    var body: some View {
        let state = store.state
        let derived = store.derived
        let bottleneck = derived.bottleneck
        let models = Self.orderedModels(filter: store.shopProcessFilter, bottleneck: bottleneck)
        VStack(spacing: 0) {
            filterBar(bottleneck: bottleneck)
                .frame(height: 48)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    ForEach(models) { model in
                        let block = Engine.buyBlockReason(state: state, modelId: model.id)
                        // 律速の工程の機種だけ、買うとライン WPH がどれだけ上がるかを見る（派生状態を作り直すので絞る）
                        let gain: Double? = model.process == bottleneck && !Self.isLockedOut(block)
                            ? Engine.lineWPHAfterAdding(state: state, modelId: model.id) - derived.lineWPH
                            : nil
                        BuildModelTile(model: model, block: block, gain: gain,
                                       onSelect: { select(model, block: block) },
                                       onInspect: { inspecting in
                                           inspectedModelId = inspecting ? model.id : nil
                                       })
                    }
                }
                .padding(.horizontal, 10)
            }
            .frame(height: 132)
        }
        .overlay(alignment: .top) {
            if let id = inspectedModelId, let model = Catalog.model(id: id) {
                BuildModelInfoBubble(model: model)
                    .padding(.horizontal, 10)
                    .transition(.opacity)
            }
        }
    }

    /// タップ：ロック中はバナーに lockReasons を 1 行。それ以外はゴースト配置へ（資金不足は確定ボタン側で止める）
    private func select(_ model: EquipmentModel, block: BuyBlockReason?) {
        if case .locked(let reasons)? = block {
            store.enqueue(.info(reasons.joined(separator: "／"), isError: true))
            return
        }
        guard !Self.isLockedOut(block) else { return }
        placement = .purchase(modelId: model.id)
        onClose()
    }

    private func filterBar(bottleneck: ProcessType?) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                BuildProcessChip(systemImage: "square.grid.2x2", color: .accentColor, label: "全て",
                                 isSelected: store.shopProcessFilter == nil, isBottleneck: false) {
                    store.shopProcessFilter = nil
                }
                ForEach(Self.orderedProcesses(state: store.state)) { process in
                    BuildProcessChip(systemImage: process.symbolName, color: process.accent,
                                     label: process.displayName,
                                     isSelected: store.shopProcessFilter == process,
                                     isBottleneck: process == bottleneck) {
                        store.shopProcessFilter = process
                    }
                }
            }
            .padding(.horizontal, 10)
        }
    }

    /// 工程フィルタのチップの並び（line-build U7）：ルートの工程順（RouteStepOrder.ranks、①成膜 ②露光 …）。
    /// ルートに現れない工程は後ろに ProcessType.allCases の順で置く。チップに番号は描かない（文字を増やさない）
    static func orderedProcesses(state: GameState) -> [ProcessType] {
        let ranks = RouteStepOrder.ranks(node: Engine.currentNode(state: state),
                                         lithoClass: Engine.topLithoClass(state: state))
        let all = ProcessType.allCases
        return all.enumerated().sorted { a, b in
            let ra = ranks[a.element] ?? Int.max
            let rb = ranks[b.element] ?? Int.max
            if ra != rb { return ra < rb }
            return a.offset < b.offset
        }.map { $0.element }
    }

    /// 絞り込み後の機種。「全て」の時は律速の工程の機種を先頭に並べる
    static func orderedModels(filter: ProcessType?, bottleneck: ProcessType?) -> [EquipmentModel] {
        if let filter { return Catalog.models(for: filter) }
        guard let bottleneck else { return Catalog.equipment }
        let first = Catalog.equipment.filter { $0.process == bottleneck }
        let rest = Catalog.equipment.filter { $0.process != bottleneck }
        return first + rest
    }

    /// ロック・不明な機種はゴースト配置へ進ませない（資金不足は進めて、確定ボタン側で止める）
    static func isLockedOut(_ reason: BuyBlockReason?) -> Bool {
        guard let reason else { return false }
        switch reason {
        case .locked, .unknownModel: return true
        default: return false
        }
    }
}

/// 工程フィルタのチップ（44×40pt）。律速の工程には赤い点
private struct BuildProcessChip: View {
    let systemImage: String
    let color: Color
    let label: String
    let isSelected: Bool
    let isBottleneck: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.body)
                .foregroundStyle(isSelected ? Color.white : color)
                .frame(width: 44, height: 40)
                .background(RoundedRectangle(cornerRadius: 10).fill(isSelected ? color : color.opacity(0.15)))
                .overlay(alignment: .topTrailing) {
                    if isBottleneck {
                        Circle().fill(Color.red).frame(width: 8, height: 8).padding(3)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// 機種タイル（104×124pt）：スプライト 56pt、ID＋工程色の帯、価格、公称 WPH と所持台数。
/// 律速の工程で買うとライン WPH が上がる機種は右上に緑の ↑＋増分
private struct BuildModelTile: View {
    @EnvironmentObject private var store: GameStore
    let model: EquipmentModel
    let block: BuyBlockReason?
    /// 買った後のライン WPH の増分（律速の工程の機種だけ。それ以外は nil）
    let gain: Double?
    let onSelect: () -> Void
    /// 長押しの開始（true）と終了（false）
    let onInspect: (Bool) -> Void

    var body: some View {
        let state = store.state
        let isLocked: Bool = {
            switch block {
            case .locked?, .unknownModel?: return true
            default: return false
            }
        }()
        let isShort: Bool = {
            if case .insufficientCash? = block { return true }
            return false
        }()
        let owned = Engine.ownedCount(state: state, modelIds: [model.id])
        VStack(spacing: 3) {
            EquipmentThumbnail(model: model)
                .frame(width: 56, height: 56)
                .grayscale(isLocked ? 1 : 0)
                .overlay(alignment: .bottomTrailing) {
                    if isLocked {
                        Image(systemName: "lock.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(Text("ロック中"))
                    }
                }
            Text(model.id)
                .font(.subheadline.bold())
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .background(Rectangle().fill(model.process.accent.opacity(0.25)))
            Text(MoneyFormat.yen(Engine.purchasePriceYen(state: state, model: model)))
                .font(.caption.bold().monospacedDigit())
                .foregroundStyle(isShort ? Color.red : Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            HStack(spacing: 4) {
                Image(systemName: "speedometer")
                Text(MoneyFormat.decimal(model.nominalWPH, digits: 0))
                Text("×\(owned)")
                    .accessibilityLabel(Text("所持 \(owned)"))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .padding(6)
        .frame(width: 104, height: 124)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemGroupedBackground).opacity(0.85)))
        .overlay(alignment: .topTrailing) {
            if let gain, gain > 1e-9 {
                HStack(spacing: 1) {
                    Image(systemName: "arrow.up")
                    Text("+\(MoneyFormat.decimal(gain, digits: 1))")
                }
                .font(.caption2.bold().monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.green))
                .padding(4)
            }
        }
        .opacity(isLocked ? 0.65 : 1)
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onLongPressGesture(minimumDuration: 0.4, perform: { onInspect(true) },
                            onPressingChanged: { pressing in
                                if !pressing { onInspect(false) }
                            })
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, onSelect)
    }
}

/// 長押しの吹き出し：機種名と From→To 2 つ（ライン WPH、工程歩留まり。検査は検出率も）
private struct BuildModelInfoBubble: View {
    @EnvironmentObject private var store: GameStore
    let model: EquipmentModel

    var body: some View {
        let state = store.state
        let derived = store.derived
        let percent: (Double) -> String = { MoneyFormat.percent($0) }
        VStack(alignment: .leading, spacing: 4) {
            Text(model.name)
                .font(.subheadline.bold())
                .lineLimit(1)
            HStack(spacing: 12) {
                FromTo(from: derived.lineWPH, to: Engine.lineWPHAfterAdding(state: state, modelId: model.id),
                       systemImage: "speedometer")
                FromTo(from: derived.processYields[model.process] ?? 0,
                       to: Engine.processYieldAfterAdding(state: state, modelId: model.id),
                       systemImage: "checkmark.seal.fill", format: percent)
                if model.process == .inspection {
                    FromTo(from: derived.detectionRate,
                           to: Engine.detectionRateAfterAdding(state: state, modelId: model.id),
                           systemImage: "magnifyingglass", format: percent)
                }
            }
            .font(.caption.bold())
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(.thickMaterial))
        .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
    }
}

// MARK: - 倉庫（同じタイル列）

private struct BuildStorageRow: View {
    @EnvironmentObject private var store: GameStore
    @Binding var placement: PlacementRequest?
    var onClose: () -> Void

    var body: some View {
        let stored = store.state.fab.storedEquipment
        Group {
            if stored.isEmpty {
                VStack(spacing: 4) {
                    Image(systemName: "archivebox")
                        .font(.title)
                    Text("空")
                        .font(.subheadline.bold())
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) {
                        ForEach(stored) { instance in
                            Button {
                                placement = .stored(toolId: instance.id)
                                onClose()
                            } label: {
                                storedTile(instance)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 8)
                }
            }
        }
        .frame(height: 180)
    }

    private func storedTile(_ instance: EquipmentInstance) -> some View {
        let model = Catalog.model(id: instance.modelId)
        return VStack(spacing: 4) {
            if let model {
                EquipmentThumbnail(model: model)
                    .frame(width: 56, height: 56)
            }
            Text(instance.modelId)
                .font(.subheadline.bold())
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .background(Rectangle().fill((model?.process.accent ?? .gray).opacity(0.25)))
            Text("Lv\(instance.level)")
                .font(.caption.bold())
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Capsule().fill(Color.accentColor.opacity(0.15)))
        }
        .padding(6)
        .frame(width: 104, height: 124)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemGroupedBackground).opacity(0.85)))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 装置サムネ（建設ドロワー・ToolCard 共用）

/// ドット絵スプライトがある機種はスプライト、無い機種はベクタの EquipmentIllustration
struct EquipmentThumbnail: View {
    let model: EquipmentModel

    var body: some View {
        if let sprite = EquipmentSprites.meta(modelId: model.id) {
            Image(sprite.orientations.front.body.image)
                .resizable()
                .interpolation(.none)
                .scaledToFit()
                .accessibilityLabel(Text(model.name))
        } else {
            EquipmentIllustration(model: model)
        }
    }
}
