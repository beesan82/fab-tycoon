import SwiftUI

// MARK: - クイックチップ（ドックのすぐ上、右寄せ、最大 3 個）
// 設計書 design/ui-redesign-2026-12-02.md §3.3。GameStore.quickActions の先頭 3 件を出す。
// チップは「カードを開く」だけ。お金が動く操作は必ずカード側（U1 時点では既存シート）のボタンで確定する。
// 表示はアイコンと数値だけ。意味は accessibilityLabel に入れる。

struct QuickActionChips: View {
    let actions: [QuickAction]
    var onTap: (QuickAction) -> Void

    static let maxVisible = 3

    var body: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            ForEach(Array(actions.prefix(Self.maxVisible).enumerated()), id: \.offset) { _, action in
                chip(action)
            }
        }
        .padding(.horizontal, 12)
    }

    private func chip(_ action: QuickAction) -> some View {
        let look = Self.look(action)
        return Button {
            onTap(action)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: look.icon)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(look.tint)
                    .overlay(alignment: .bottomTrailing) {
                        if case .research(completed: true) = action {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption2)
                                .foregroundStyle(.green)
                                .background(Circle().fill(.background))
                                .offset(x: 5, y: 4)
                        }
                    }
                if let secondary = look.secondaryIcon {
                    Image(systemName: secondary)
                        .font(.caption.weight(.semibold))
                }
                if let value = look.value {
                    Text(value)
                        .font(.subheadline.bold().monospacedDigit())
                        .foregroundStyle(look.valueColor)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 14)
            .frame(minWidth: 44, minHeight: 44)
            .background(Capsule().fill(.regularMaterial))
            .overlay(Capsule().strokeBorder(look.tint.opacity(0.4)))
            .shadow(color: .black.opacity(0.12), radius: 4, y: 1)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(look.value.map { "\(look.label) \($0)" } ?? look.label))
    }

    private struct Look {
        let icon: String
        var secondaryIcon: String? = nil
        let tint: Color
        var value: String? = nil
        var valueColor: Color = .primary
        let label: String
    }

    private static func look(_ action: QuickAction) -> Look {
        switch action {
        case .emergencySubsidy(let yen):
            return Look(icon: "cross.case.fill", tint: .red, value: "+" + MoneyFormat.yen(yen), valueColor: .red,
                        label: "緊急補助金")
        case .deadlock:
            return Look(icon: "exclamationmark.octagon.fill", tint: .red, label: "詰まり")
        case .excursion(let lossPt):
            return Look(icon: "waveform.path.ecg", tint: .orange,
                        value: "−\(MoneyFormat.decimal(lossPt, digits: 1))pt", valueColor: .orange,
                        label: "歩留まり異常")
        case .sell(let valueYen, let nearFull):
            return Look(icon: "shippingbox.fill", tint: nearFull ? .orange : .accentColor,
                        value: MoneyFormat.signedYen(valueYen), valueColor: nearFull ? .orange : .primary,
                        label: "在庫を売る")
        case .subsidy(let yen):
            return Look(icon: "yensign.circle.fill", tint: .green, value: MoneyFormat.yen(yen), valueColor: .green,
                        label: "補助金")
        case .research(let completed):
            return Look(icon: "flask.fill", tint: completed ? .green : .accentColor,
                        label: completed ? "研究完了" : "研究")
        case .buyBottleneck(let process, _, let priceYen):
            return Look(icon: "plus.circle.fill", secondaryIcon: process.symbolName, tint: .accentColor,
                        value: MoneyFormat.yen(priceYen), label: "律速に増設")
        }
    }
}

// MARK: - 常設の「戻す」（trackDRAG S0、design/connect-drag-plan-2026-12-07.md §1.8）
// クイックチップの行の左端に置く丸ボタン。アイコンと段数だけ（新しい文字は無い）。
// 末尾の段が「購入の段だが倉庫へ落ちる」時は、アイコンの右下に倉庫のアイコンを小さく重ねる。
// 新しいファイルを作らない（pbxproj を触らない）ため、チップと同じファイルに置く

struct UndoStackButton: View {
    /// スタックの段数
    let count: Int
    /// 末尾の段を戻すと装置が倉庫へ落ちる（代金は戻らない）
    let dropsToStorage: Bool
    var onTap: () -> Void

    var body: some View {
        Button {
            onTap()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.uturn.backward")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .overlay(alignment: .bottomTrailing) {
                        if dropsToStorage {
                            Image(systemName: "archivebox.fill")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                                .background(Circle().fill(.background))
                                .offset(x: 6, y: 5)
                        }
                    }
                Text("\(count)")
                    .font(.subheadline.bold().monospacedDigit())
                    .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .frame(minWidth: 44, minHeight: 44)
            .background(Capsule().fill(.regularMaterial))
            .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.4)))
            .shadow(color: .black.opacity(0.12), radius: 4, y: 1)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("戻す \(count)"))
        .accessibilityAddTraits(.isButton)
    }
}
