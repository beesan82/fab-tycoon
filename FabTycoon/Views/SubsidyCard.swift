import SwiftUI

// MARK: - 補助金カード（下部カード、高さ約 150pt）
// 設計書 design/ui-redesign-2026-12-02.md §3.6(d)。旧 StatsView の subsidySection・emergencySubsidy・subsidyStatus を移した。
// 国庫補助金の解説（学習本文、§2.3）は文面を変えず、右上の book で開く折りたたみに置いた。

struct SubsidyCard: View {
    @EnvironmentObject private var store: GameStore

    var onClose: () -> Void

    @State private var showsExplanation = false

    var body: some View {
        let subsidy = store.state.subsidy
        MapCardContainer(onClose: onClose) {
            VStack(alignment: .leading, spacing: 12) {
                // 1 行目：累計投資・受給累計・申請可能額＋解説
                HStack(spacing: 12) {
                    MetricCell(systemImage: "building.2", value: MoneyFormat.yen(subsidy.totalInvestedYen),
                               label: "累計投資")
                    MetricCell(systemImage: "tray.and.arrow.down", value: MoneyFormat.yen(subsidy.totalReceivedYen),
                               label: "受給累計")
                    MetricCell(systemImage: "yensign.circle", value: MoneyFormat.yen(Engine.subsidyCapYen(state: store.state)),
                               label: "申請可能額", tint: .green)
                    Spacer(minLength: 0)
                    Button {
                        withAnimation(.easeOut(duration: 0.15)) { showsExplanation.toggle() }
                    } label: {
                        Image(systemName: showsExplanation ? "book.fill" : "book")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityLabel(Text("解説"))
                }
                if showsExplanation {
                    ScrollView {
                        // 学習本文（§2.3）。文面を変えない
                        Text("資金繰りに詰まったときの救済措置。実際の半導体産業でも、国がファブ建設を支援するのは珍しくない。TSMCの熊本工場（JASM）やRapidusなどには国から巨額の補助金が交付されており、補助率は設備投資のおおむね1/3程度が目安とされることが多いようだ。このゲームでも、交付上限は累計設備投資の1/3としている。")
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxHeight: 160)
                }
                // 2 行目：状態で 1 つだけ
                statusRow
            }
        }
    }

    @ViewBuilder
    private var statusRow: some View {
        let state = store.state
        // body は store の更新（tick）ごとに再評価されるので、残り時間は Date() で求めてよい
        let now = Date()
        if let amount = Engine.emergencyGrantYen(state: state) {
            // 緊急救済枠（ラインが停止し、買い戻す資金もないときだけ）
            VStack(spacing: 4) {
                Button(role: .destructive) {
                    _ = store.applyEmergencySubsidy()
                } label: {
                    Text("受け取る \(MoneyFormat.signedYen(amount))")
                        .font(.headline.monospacedDigit())
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                Text("審査なしで即時交付")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else if let remaining = Engine.subsidyReviewRemainingSeconds(state: state, now: now) {
            HStack(spacing: 8) {
                Image(systemName: "hourglass")
                Text(MoneyFormat.yen(state.subsidy.pendingGrantYen))
                    .bold()
                Spacer(minLength: 0)
                Text(MoneyFormat.duration(remaining))
            }
            .font(.subheadline.monospacedDigit())
            .foregroundStyle(.orange)
            .frame(minHeight: 44)
        } else if let remaining = Engine.subsidyCooldownRemainingSeconds(state: state, now: now) {
            HStack(spacing: 8) {
                Image(systemName: "clock")
                Text(MoneyFormat.duration(remaining))
                Spacer(minLength: 0)
            }
            .font(.subheadline.monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(minHeight: 44)
        } else if let reason = Engine.subsidyBlockReason(state: state, now: now) {
            Text(reason)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        } else {
            Button {
                _ = store.applySubsidy()
            } label: {
                Text("申請 \(MoneyFormat.signedYen(Engine.subsidyCapYen(state: state)))")
                    .font(.headline.monospacedDigit())
                    .frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(.borderedProminent)
        }
    }
}
