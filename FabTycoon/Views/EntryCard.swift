import SwiftUI

// MARK: - 投入口カード（下部カード、高さ約 250pt、2 面）
// 設計書 design/ui-redesign-2026-12-02.md §3.6(a)。旧 EntrySheet・NodeSwitchSheet（FacilitySheets.swift）のロジックを移した。
// 面 1：ノード（移行・戻す・排出中の中止）、学習の進み、製品の切替。面 2：ノード移行の確認。
// 面 2 は MapCard.nodeSwitch(nodeId:) で表す（ContentView が targetNodeId を渡す）。
// リトルの法則ライブは資料室（LibrarySheet）、学習の脚注は事務所（StatsView の歩留まり節）へ移した（§2.3）。

struct EntryCard: View {
    @EnvironmentObject private var store: GameStore

    /// 面 2（移行の確認）の移行先。nil なら面 1
    let targetNodeId: String?
    var onClose: () -> Void
    /// 面 1 ⇄ 面 2 の切替（nil で面 1 へ戻る）
    var onShowNodeSwitch: (String?) -> Void
    /// 研究が要るノードの鍵ボタン：ResearchCard を、その研究行へスクロールした状態で開く
    var onOpenResearch: (String?) -> Void

    /// 面 1 で選んだ製品タイル（切替ボタンの対象）
    @State private var selectedProductId: String?
    /// 面 2 の移行方式
    @State private var mode: NodeSwitchMode = .drain

    /// 「移行」は面 1 の矢印の a11y と面 2 の確定ボタンで同じ語を使う
    private static let switchNodeLabel = "移行"

    var body: some View {
        MapCardContainer(onClose: onClose) {
            if let targetNodeId {
                nodeSwitchFace(targetNodeId: targetNodeId)
            } else {
                mainFace
            }
        }
        .onChange(of: targetNodeId) { _, _ in mode = .drain }
    }

    // MARK: - 面 1

    private var mainFace: some View {
        let state = store.state
        let node = Engine.currentNode(state: state)
        return VStack(alignment: .leading, spacing: 10) {
            nodeRow(state: state, node: node)
            learningRow(state: state, node: node)
            productTiles(state: state)
            productSwitchRow(state: state)
        }
    }

    private func previousNode(before id: String) -> NodeSpec? {
        guard let index = Catalog.nodes.firstIndex(where: { $0.id == id }), index > 0 else { return nil }
        return Catalog.nodes[index - 1]
    }

    // MARK: 上段：ノード

    @ViewBuilder
    private func nodeRow(state: GameState, node: NodeSpec) -> some View {
        let next = Catalog.nextNode(after: node.id)
        let previous = previousNode(before: node.id)
        HStack(spacing: 8) {
            if let pendingNodeId = state.fab.nodeSwitch.pendingNodeId {
                // 排出中：hourglass＋移行先名＋残り WIP 数＋中止
                nodeChip(node.displayName, current: true)
                Image(systemName: "hourglass")
                    .foregroundStyle(.orange)
                Text(Catalog.node(id: pendingNodeId)?.displayName ?? pendingNodeId)
                    .font(.subheadline.bold())
                Text("\(state.fab.sim?.lots.count ?? 0)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.orange)
                Spacer(minLength: 0)
                IconButton44(systemImage: "xmark.circle", label: "中止", tint: .red) {
                    store.cancelNodeSwitch()
                }
            } else {
                // 戻せる時は左に戻すボタン
                if let previous, Engine.canSwitchNode(state: state, toNodeId: previous.id) {
                    IconButton44(systemImage: "arrow.uturn.backward.circle", label: "戻す", tint: .secondary) {
                        onShowNodeSwitch(previous.id)
                    }
                }
                nodeChip(node.displayName, current: true)
                if let next {
                    Image(systemName: "arrow.right")
                        .foregroundStyle(.secondary)
                    nodeChip(next.displayName, current: false)
                    Spacer(minLength: 0)
                    nextNodeButton(state: state, next: next)
                } else {
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func nodeChip(_ name: String, current: Bool) -> some View {
        Text(name)
            .font(.subheadline.bold().monospacedDigit())
            .foregroundStyle(current ? Color.blue : Color.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule().fill((current ? Color.blue : Color.gray).opacity(0.15)))
    }

    /// 移行できる → 面 2 へ。研究が要る → 鍵＋フラスコで ResearchCard。未実装 → 鍵のみ（無効）
    @ViewBuilder
    private func nextNodeButton(state: GameState, next: NodeSpec) -> some View {
        if Engine.canSwitchNode(state: state, toNodeId: next.id) {
            Button {
                onShowNodeSwitch(next.id)
            } label: {
                Image(systemName: "arrow.up.forward.circle.fill")
                    .font(.title2)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityLabel(Text(Self.switchNodeLabel))
        } else if Catalog.isPlayable(nodeId: next.id) && !Engine.isNodeUnlocked(state: state, nodeId: next.id) {
            Button {
                onOpenResearch(Engine.nodeUnlockResearch(nodeId: next.id)?.id)
            } label: {
                HStack(spacing: 2) {
                    Image(systemName: "lock.fill")
                    Image(systemName: "flask.fill")
                }
                .font(.body)
                .frame(minWidth: 44, minHeight: 44)
                .padding(.horizontal, 4)
            }
            .buttonStyle(.bordered)
            .accessibilityLabel(Text("研究で解放"))
        } else {
            Image(systemName: "lock.fill")
                .font(.body)
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 44)
                .accessibilityLabel(Text("未解放"))
        }
    }

    // MARK: 中段：学習の進み

    private func learningRow(state: GameState, node: NodeSpec) -> some View {
        let learned = state.learningWafers[node.id] ?? 0
        let progress = node.learnWafers > 0 ? min(max(learned / node.learnWafers, 0), 1) : 1
        let text = "\(MoneyFormat.count(learned))/\(MoneyFormat.count(node.learnWafers))"
        return HStack(spacing: 8) {
            Image(systemName: "graduationcap.fill")
                .font(.caption)
                .foregroundStyle(.blue)
            ProgressView(value: progress)
                .tint(.blue)
            Text(text)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("学習 \(text)"))
    }

    // MARK: 下段：製品

    private func productTiles(state: GameState) -> some View {
        let current = store.derived
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Catalog.products) { product in
                    productTile(product, state: state, current: current)
                }
            }
        }
    }

    private func productTile(_ product: ProductSpec, state: GameState, current: DerivedState) -> some View {
        let isCurrent = product.id == state.currentProductId
        let locked = !isCurrent && !Engine.productBlockReasons(state: state, productId: product.id).isEmpty
        let isSelected = selectedProductId == product.id
        return Button {
            selectedProductId = isCurrent ? nil : product.id
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Text(product.shortName)
                        .font(.caption.bold())
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                    if isCurrent {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.purple)
                            .accessibilityLabel(Text("製造中"))
                    } else if locked {
                        Image(systemName: "lock.fill")
                            .foregroundStyle(.secondary)
                    }
                }
                Text(MoneyFormat.yen(Engine.diePriceYen(state: state, productId: product.id)))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                if !isCurrent {
                    let preview = Engine.derived(state: state, asProduct: product.id)
                    FromTo(from: current.incomePerMinuteYen, to: preview.incomePerMinuteYen,
                           label: "収入/分", format: MoneyFormat.signedYen)
                        .font(.caption2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .frame(width: 132, height: 88, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.06)))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 2)
            )
            .saturation(locked ? 0 : 1)
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }

    /// カード最下段の「切替」。作れないタイルを選んだ時だけ productBlockReasons を 2 行で出す
    @ViewBuilder
    private func productSwitchRow(state: GameState) -> some View {
        let selected = selectedProductId.flatMap { id in Catalog.products.first { $0.id == id } }
        let reasons = selected.map { Engine.productBlockReasons(state: state, productId: $0.id) } ?? []
        if !reasons.isEmpty {
            Text(reasons.joined(separator: "／"))
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(2)
        }
        Button {
            guard let selected else { return }
            if store.switchProduct(selected.id) {
                selectedProductId = nil
            }
        } label: {
            Text("切替")
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .disabled(selected == nil || selected?.id == state.currentProductId || !reasons.isEmpty)
    }

    // MARK: - 面 2：ノード移行の確認

    private func nodeSwitchFace(targetNodeId: String) -> some View {
        let state = store.state
        let from = store.derived
        let to = Engine.derived(state: state, asNode: targetNodeId)
        let fromNode = Engine.currentNode(state: state)
        let target = Catalog.node(id: targetNodeId) ?? Catalog.defaultNode
        let stopped = Engine.stoppedProcesses(state: state, atNode: targetNodeId)
        let warnings = Engine.nodeSwitchWarnings(state: state, toNodeId: targetNodeId)
        let blockReason = Engine.nodeSwitchBlockReason(state: state, toNodeId: targetNodeId)
        let targetLearned = state.learningWafers[target.id] ?? 0
        let wipLots = state.fab.sim?.lots.count ?? 0
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                nodeChip(fromNode.displayName, current: true)
                Image(systemName: "arrow.right")
                    .foregroundStyle(.secondary)
                nodeChip(target.displayName, current: false)
                Spacer(minLength: 0)
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow {
                    FromTo(from: from.lineWPH, to: to.lineWPH, digits: 1,
                           systemImage: "speedometer", label: "WPH")
                    FromTo(from: from.lineYield, to: to.lineYield, systemImage: "checkmark.seal.fill",
                           label: "歩留まり", format: { MoneyFormat.percent($0) })
                }
                GridRow {
                    FromTo(from: from.incomePerMinuteYen, to: to.incomePerMinuteYen, systemImage: "yensign.circle",
                           label: "収入/分", format: MoneyFormat.signedYen)
                    FromTo(from: from.detectionRate, to: to.detectionRate, systemImage: "magnifyingglass",
                           label: "検出率", format: { MoneyFormat.percent($0) })
                }
            }
            .font(.subheadline.bold())
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            // 学習：移行先の学習枚数。0 枚なら初期歩留まりを添える
            HStack(spacing: 6) {
                Image(systemName: "graduationcap.fill")
                    .foregroundStyle(.blue)
                Text("\(MoneyFormat.count(targetLearned))/\(MoneyFormat.count(target.learnWafers))")
                    .monospacedDigit()
                if targetLearned <= 0 {
                    Text(MoneyFormat.percent(target.yieldInit))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption)
            .accessibilityElement(children: .combine)
            if !stopped.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.octagon.fill")
                        Text("停止")
                            .bold()
                        ForEach(stopped, id: \.self) { process in
                            Image(systemName: process.symbolName)
                                .accessibilityLabel(Text(process.displayName))
                        }
                    }
                    .font(.subheadline)
                    .foregroundStyle(.red)
                    if !warnings.isEmpty {
                        Text(warnings.joined(separator: "／"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
            } else if !warnings.isEmpty {
                Text(warnings.joined(separator: "／"))
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            }
            modePicker(wipLots: wipLots)
            if let blockReason {
                Text(blockReason)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(1)
            }
            HStack(spacing: 8) {
                IconButton44(systemImage: "chevron.left", label: "戻る", tint: .secondary) {
                    onShowNodeSwitch(nil)
                }
                Button {
                    if store.switchNode(targetNodeId, mode: mode) {
                        onShowNodeSwitch(nil)
                    }
                } label: {
                    Text(Self.switchNodeLabel)
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.borderedProminent)
                .disabled(blockReason != nil)
            }
        }
    }

    /// 方式：2 択のセグメント（排出 n／廃棄 n）。n はライン上のロット数
    private func modePicker(wipLots: Int) -> some View {
        HStack(spacing: 8) {
            modeButton(.drain, title: "排出 \(wipLots)", systemImage: "hourglass")
            modeButton(.immediate, title: "廃棄 \(wipLots)", systemImage: "trash")
        }
    }

    private func modeButton(_ value: NodeSwitchMode, title: String, systemImage: String) -> some View {
        let isSelected = mode == value
        return Button {
            mode = value
        } label: {
            Label(title, systemImage: systemImage)
                .font(.subheadline.bold().monospacedDigit())
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(isSelected ? Color.accentColor : Color.primary.opacity(0.06))
                )
                .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
