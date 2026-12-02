import SwiftUI

// MARK: - HUD（上端 2 段、高さ 64pt）
// 設計書 design/ui-redesign-2026-12-02.md §3.1。
// 1 段目：所持金／収入/分／市場イベント（最大 2）／問題。2 段目：WPH／歩留まり／在庫（3 等分）。
// 画面に出す文字は「/分」だけ。ほかはアイコンと数値で、意味は accessibilityLabel に入れる。
// タップは任意の近道（WPH・歩留まり・在庫・問題）。どれもドック側に同じ入口がある。

struct HUDView: View {
    let state: GameState
    let derived: DerivedState
    /// ContentView.problemSummary の結果
    let problems: (count: Int, critical: Bool)
    var onTapThroughput: () -> Void
    var onTapYield: () -> Void
    var onTapInventory: () -> Void
    var onTapProblems: () -> Void

    /// MapScene.hudHeight と揃える
    static let height: CGFloat = 64

    var body: some View {
        VStack(spacing: 0) {
            topRow
                .frame(height: Self.height / 2)
            bottomRow
                .frame(height: Self.height / 2)
        }
        .monospacedDigit()
        .padding(.horizontal, 12)
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial)
    }

    // MARK: 1 段目

    private var topRow: some View {
        let income = derived.incomePerMinuteYen
        return HStack(spacing: 8) {
            Text(MoneyFormat.yen(state.cashYen))
                .font(.headline.bold())
                .lineLimit(1)
                .fixedSize()
                .accessibilityLabel(Text("所持金 \(MoneyFormat.yen(state.cashYen))"))
            Text("\(MoneyFormat.signedYen(income))/分")
                .font(.caption.weight(.semibold))
                .foregroundStyle(income >= 0 ? Color.green : Color.red)
                .lineLimit(1)
                .fixedSize()
                .accessibilityLabel(Text("収入 \(MoneyFormat.signedYen(income))"))
            ForEach(Array(state.market.activeEvents.prefix(2)), id: \.specId) { active in
                marketEventChip(active)
            }
            Spacer(minLength: 0)
            problemsButton
        }
    }

    /// 市場イベント：megaphone.fill＋残り分の数字だけ。汚染事故（yieldPenalty）は赤
    @ViewBuilder
    private func marketEventChip(_ active: ActiveMarketEvent) -> some View {
        if let spec = Catalog.marketEvent(id: active.specId) {
            let isPenalty = spec.kind == .yieldPenalty
            HStack(spacing: 2) {
                Image(systemName: "megaphone.fill")
                Text("\(Self.remainingMinutes(active.remainingRealSeconds))")
            }
            .font(.caption2.bold())
            .foregroundStyle(isPenalty ? Color.red : Color.accentColor)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(
                Capsule().fill(isPenalty ? Color.red.opacity(0.15) : Color.accentColor.opacity(0.15))
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("市場イベント \(spec.name) \(Self.remainingMinutes(active.remainingRealSeconds))"))
        }
    }

    /// 問題：件数（critical は赤、ほかは橙）。0 件なら緑のチェックを小さく
    private var problemsButton: some View {
        Button(action: onTapProblems) {
            Group {
                if problems.count > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "exclamationmark.triangle.fill")
                        Text("\(problems.count)")
                    }
                    .font(.subheadline.bold())
                    .foregroundStyle(problems.critical ? Color.red : Color.orange)
                } else {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
            }
            .frame(minWidth: 32, minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel(Text("問題 \(problems.count)件"))
    }

    // MARK: 2 段目

    private var bottomRow: some View {
        HStack(spacing: 0) {
            Button(action: onTapThroughput) {
                MetricCell(systemImage: "speedometer",
                           value: MoneyFormat.decimal(state.fab.sim?.throughputEMA ?? 0, digits: 1),
                           label: "スループット")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button(action: onTapYield) {
                yieldCell
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button(action: onTapInventory) {
                inventoryCell
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    /// 歩留まり：異常中は赤＋arrow.down、学習中は橙＋arrow.up.right、それ以外は .primary
    private var yieldCell: some View {
        let color: Color
        let trend: String?
        if state.activeExcursion != nil {
            color = .red
            trend = "arrow.down"
        } else if derived.isLearning {
            color = .orange
            trend = "arrow.up.right"
        } else {
            color = .primary
            trend = nil
        }
        return HStack(spacing: 2) {
            MetricCell(systemImage: "checkmark.seal.fill",
                       value: MoneyFormat.percent(derived.lineYield, digits: 1),
                       label: "歩留まり",
                       tint: color == .primary ? .secondary : color,
                       valueColor: color)
            if let trend {
                Image(systemName: trend)
                    .font(.caption2.bold())
                    .foregroundStyle(color)
                    .accessibilityHidden(true)
            }
        }
    }

    /// 在庫：幅 36pt のバー＋%。自動販売中はバーの代わりに緑の循環アイコン。90% 以上は橙、100% は赤
    private var inventoryCell: some View {
        let ratio = min(max(state.fab.inventoryChips / Engine.inventoryCap, 0), 1)
        let color: Color = ratio >= 1 ? .red : (ratio >= 0.9 ? .orange : .primary)
        let autoSell = state.fab.autoSellEnabled
        let percent = MoneyFormat.percent(ratio, digits: 0)
        return HStack(spacing: 4) {
            Image(systemName: "shippingbox.fill")
                .font(.caption)
                .foregroundStyle(color == .primary ? .secondary : color)
            if autoSell {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.caption.bold())
                    .foregroundStyle(.green)
            } else {
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.25))
                    Capsule()
                        .fill(color == .primary ? Color.accentColor : color)
                        .frame(width: 36 * ratio)
                }
                .frame(width: 36, height: 6)
            }
            Text(percent)
                .font(.subheadline.bold().monospacedDigit())
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(autoSell ? "在庫 \(percent) 自動販売中" : "在庫 \(percent)"))
    }

    // MARK: 共通

    /// 残り分（実秒を切り上げ。1 分未満は 1）
    static func remainingMinutes(_ seconds: Double) -> Int {
        let minutes = seconds.isFinite ? Int((max(seconds, 0) / 60).rounded(.up)) : 0
        return max(minutes, 1)
    }

    /// 「Day 3 07:30」形式のゲーム内時計（事務所が使う）
    static func clockText(gameHours: Double) -> String {
        let totalMinutes = Int(max(gameHours, 0) * 60)
        let day = totalMinutes / 1440 + 1
        let hour = (totalMinutes / 60) % 24
        let minute = totalMinutes % 60
        return "Day \(day) \(String(format: "%02d", hour)):\(String(format: "%02d", minute))"
    }
}
