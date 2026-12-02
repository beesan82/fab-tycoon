import SwiftUI

// MARK: - 出荷口カード（下部カード、高さ約 170pt）
// 設計書 design/ui-redesign-2026-12-02.md §3.6(b)。旧 ShippingSheet（FacilitySheets.swift）のロジックを移した。
// 歩留まり 4 行と脚注は削除（HUD と事務所の歩留まり節にある）。

struct ShippingCard: View {
    @EnvironmentObject private var store: GameStore

    var onClose: () -> Void

    var body: some View {
        let state = store.state
        let derived = store.derived
        let inventory = state.fab.inventoryChips
        let fill = Engine.inventoryCap > 0 ? min(max(inventory / Engine.inventoryCap, 0), 1) : 0
        // HUD の在庫と同じ色規則：90% 以上は橙、100% は赤
        let barColor: Color = fill >= 1 ? .red : (fill >= 0.9 ? .orange : .blue)
        let saleValue = Engine.inventorySaleValueYen(state: state, priceYen: derived.currentPriceYen)
        let condition = derived.marketCondition
        MapCardContainer(onClose: onClose) {
            VStack(alignment: .leading, spacing: 12) {
                // 1 行目：在庫バー＋「12,400/200,000」
                HStack(spacing: 8) {
                    Image(systemName: "shippingbox.fill")
                        .font(.caption)
                        .foregroundStyle(barColor)
                    ProgressView(value: fill)
                        .tint(barColor)
                    Text("\(MoneyFormat.count(inventory))/\(MoneyFormat.count(Engine.inventoryCap))")
                        .font(.subheadline.bold().monospacedDigit())
                        .lineLimit(1)
                }
                .accessibilityElement(children: .combine)
                // 2 行目：単価・市況
                HStack(spacing: 16) {
                    MetricCell(systemImage: "yensign.circle", value: MoneyFormat.yen(derived.currentPriceYen),
                               label: "単価")
                    MetricCell(systemImage: condition.symbolName,
                               value: MoneyFormat.decimal(derived.marketIndex, digits: 2),
                               label: "市況", tint: condition.color)
                    Spacer(minLength: 0)
                }
                // 3 行目：自動販売と一括売却
                HStack(spacing: 12) {
                    Toggle(isOn: Binding(
                        get: { store.state.fab.autoSellEnabled },
                        set: { _ in store.toggleAutoSell() }
                    )) {
                        Label("自動", systemImage: "arrow.triangle.2.circlepath")
                            .font(.subheadline.bold())
                    }
                    .fixedSize()
                    Button {
                        _ = store.sellAllInventory()
                    } label: {
                        Text("売却 \(MoneyFormat.signedYen(saleValue))")
                            .font(.headline.monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .frame(maxWidth: .infinity, minHeight: 50)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(inventory < 1)
                }
            }
        }
    }
}
