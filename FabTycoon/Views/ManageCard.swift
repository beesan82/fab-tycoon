import SwiftUI

// MARK: - 経営カード（ドック「経営」で開く下部カード、高さ約 220pt）
// 設計書 design/ui-redesign-2026-12-02.md §3.5。2×2 のタイル（研究・製品・販売・補助金、各 72pt 高）と下段のアイコン 3 つ。
// 「必ず 44pt 以上で押せる入口」。タイルの行き先は ResearchCard・EntryCard・ShippingCard・SubsidyCard（U2）。

enum ManageTile: Hashable {
    case research, product, sales, subsidy
}

struct ManageCard: View {
    @EnvironmentObject private var store: GameStore
    /// 数字オーバーレイ（ContentView・MapScene と同じキー。UserDefaults に保存、セーブには入れない）
    @AppStorage("showNumbersOverlay") private var showNumbers = false

    var onClose: () -> Void
    var onSelectTile: (ManageTile) -> Void
    var onOpenOffice: () -> Void
    var onOpenSettings: () -> Void

    var body: some View {
        // body は store の更新（tick）ごとに再評価されるので、残り時間は Date() で求めてよい
        let now = Date()
        MapCardContainer(onClose: onClose) {
            VStack(spacing: 10) {
                Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                    GridRow {
                        tile(.research, title: "研究", systemImage: "flask.fill") { researchContent(now: now) }
                        tile(.product, title: "製品", systemImage: "cpu") { productContent }
                    }
                    GridRow {
                        tile(.sales, title: "販売", systemImage: "shippingbox.fill") { salesContent }
                        tile(.subsidy, title: "補助金", systemImage: "yensign.circle.fill") { subsidyContent(now: now) }
                    }
                }
                HStack(spacing: 16) {
                    Spacer()
                    IconButton44(systemImage: "chart.bar.doc.horizontal", label: "事務所", action: onOpenOffice)
                    IconButton44(systemImage: "textformat.123", label: "数字", isSelected: showNumbers) {
                        showNumbers.toggle()
                    }
                    IconButton44(systemImage: "gearshape", label: "設定", action: onOpenSettings)
                    Spacer()
                }
            }
        }
    }

    // MARK: タイル

    private func tile<Content: View>(_ kind: ManageTile, title: String, systemImage: String,
                                     @ViewBuilder content: () -> Content) -> some View {
        Button {
            onSelectTile(kind)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: systemImage)
                        .foregroundStyle(Color.accentColor)
                    Text(title)
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                }
                content()
                    .font(.caption.monospacedDigit())
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 72, maxHeight: 72, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.06)))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }

    /// 研究中：名前＋進捗バー＋残り時間。完了未読：緑のチェック。空き：plus.circle
    @ViewBuilder
    private func researchContent(now: Date) -> some View {
        let research = store.state.research
        if let id = research.inProgressId, let spec = Catalog.research(id: id) {
            let remaining = Engine.researchRemainingSeconds(state: store.state, now: now) ?? 0
            VStack(alignment: .leading, spacing: 2) {
                Text(spec.name)
                ProgressView(value: spec.durationSeconds > 0
                             ? min(max(1 - remaining / spec.durationSeconds, 0), 1) : 1)
                Text(MoneyFormat.duration(remaining))
                    .foregroundStyle(.orange)
            }
        } else if research.hasUnseenCompletion {
            Image(systemName: "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(.green)
        } else {
            Image(systemName: "plus.circle")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
        }
    }

    /// 現ノード名＋製品の shortName。排出中は hourglass＋残り WIP（ライン上のロット数）
    @ViewBuilder
    private var productContent: some View {
        let state = store.state
        let node = Catalog.node(id: state.fab.currentNodeId)?.displayName ?? state.fab.currentNodeId
        let product = Catalog.product(id: state.currentProductId)?.shortName ?? state.currentProductId
        VStack(alignment: .leading, spacing: 2) {
            Text(node)
                .font(.subheadline.bold())
            if state.fab.nodeSwitch.pendingNodeId != nil {
                HStack(spacing: 4) {
                    Image(systemName: "hourglass")
                    Text("\(state.fab.sim?.lots.count ?? 0)")
                }
                .foregroundStyle(.orange)
            } else {
                Text(product)
            }
        }
    }

    /// 在庫 %、単価、市況の矢印
    private var salesContent: some View {
        let state = store.state
        let derived = store.derived
        let ratio = min(max(state.fab.inventoryChips / Engine.inventoryCap, 0), 1)
        let condition = derived.marketCondition
        return VStack(alignment: .leading, spacing: 2) {
            Text(MoneyFormat.percent(ratio, digits: 0))
                .font(.subheadline.bold())
                .foregroundStyle(ratio >= 1 ? Color.red : (ratio >= 0.9 ? Color.orange : Color.primary))
            HStack(spacing: 4) {
                Text(MoneyFormat.yen(derived.currentPriceYen))
                Image(systemName: condition.symbolName)
                    .foregroundStyle(condition.color)
            }
        }
    }

    /// 申請可：金額（緑）。審査中：hourglass＋残り。待ち：clock＋残り。どれでもない時は申請可能額を灰色で
    @ViewBuilder
    private func subsidyContent(now: Date) -> some View {
        let state = store.state
        if Engine.canApplySubsidy(state: state, now: now) {
            Text(MoneyFormat.yen(Engine.subsidyCapYen(state: state)))
                .font(.subheadline.bold())
                .foregroundStyle(.green)
        } else if let remaining = Engine.subsidyReviewRemainingSeconds(state: state, now: now) {
            HStack(spacing: 4) {
                Image(systemName: "hourglass")
                Text(MoneyFormat.duration(remaining))
            }
            .foregroundStyle(.orange)
        } else if let remaining = Engine.subsidyCooldownRemainingSeconds(state: state, now: now) {
            HStack(spacing: 4) {
                Image(systemName: "clock")
                Text(MoneyFormat.duration(remaining))
            }
            .foregroundStyle(.secondary)
        } else {
            Text(MoneyFormat.yen(Engine.subsidyCapYen(state: state)))
                .foregroundStyle(.secondary)
        }
    }
}
