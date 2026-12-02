import SwiftUI

// MARK: - 下部カードの共通部品（design/ui-redesign-2026-12-02.md §3 冒頭）
// MapCardContainer：下部カードの外枠。MetricCell：アイコン＋数値。IconButton44：44pt のアイコンボタン。FromTo：8.3→10.1。
// mapCardBackground() と MapCardText は LotCard.swift から移した（中身は変えていない）。

/// 下部カードの外枠。上端にグラバー、右上に閉じる（44×44pt）。下スワイプでも閉じる
struct MapCardContainer<Content: View>: View {
    var onClose: () -> Void
    @ViewBuilder var content: () -> Content

    @State private var dragOffset: CGFloat = 0

    /// この距離（pt）以上下へスワイプしたら閉じる
    static var dismissDistance: CGFloat { 60 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topTrailing) {
                Capsule()
                    .fill(Color.secondary.opacity(0.4))
                    .frame(width: 40, height: 5)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 2)
                    .accessibilityHidden(true)
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, -12)
                .padding(.trailing, -8)
                .accessibilityLabel(Text("閉じる"))
            }
            .frame(height: 20)
            content()
        }
        .mapCardBackground()
        .offset(y: dragOffset)
        .gesture(
            DragGesture(minimumDistance: 12)
                .onChanged { value in
                    dragOffset = max(value.translation.height, 0)
                }
                .onEnded { value in
                    if value.translation.height >= Self.dismissDistance {
                        onClose()
                    }
                    withAnimation(.easeOut(duration: 0.15)) { dragOffset = 0 }
                }
        )
    }
}

/// アイコン（.caption）＋数値（.subheadline.bold().monospacedDigit()）。ラベル文字は出さず accessibilityLabel に入れる
struct MetricCell: View {
    let systemImage: String
    let value: String
    let label: String
    var tint: Color = .secondary
    var valueColor: Color = .primary

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.caption)
                .foregroundStyle(tint)
            Text(value)
                .font(.subheadline.bold().monospacedDigit())
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(label) \(value)"))
    }
}

/// 44×44pt のアイコンボタン。下に .caption2 の数値を 1 行だけ置ける（価格など）
struct IconButton44: View {
    let systemImage: String
    let label: String
    var caption: String? = nil
    var tint: Color = .accentColor
    var captionColor: Color = .secondary
    var isSelected: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: systemImage)
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.white : tint)
                    .frame(width: 44, height: 44)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(isSelected ? tint : tint.opacity(0.12))
                    )
                if let caption {
                    Text(caption)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(captionColor)
                        .lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
    }
}

/// 「8.3→10.1」。上がる時は緑、下がる時は赤、変わらない時は .secondary。ラベルは前にアイコンで付ける
struct FromTo: View {
    let from: Double
    let to: Double
    var digits: Int = 1
    var systemImage: String? = nil
    /// a11y 用のラベル（画面には出さない）
    var label: String? = nil
    /// 数値の書式（円・% など）。nil なら小数 digits 桁（U2 で追加）
    var format: ((Double) -> String)? = nil

    private func formatted(_ value: Double) -> String {
        format?(value) ?? MoneyFormat.decimal(value, digits: digits)
    }

    private var color: Color {
        if formatted(from) == formatted(to) { return .secondary }
        return to > from ? .green : .red
    }

    var body: some View {
        let text = "\(formatted(from))→\(formatted(to))"
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption)
            }
            Text(text)
                .monospacedDigit()
        }
        .foregroundStyle(color)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label.map { "\($0) \(text)" } ?? text))
    }
}

// MARK: - フロア上カード共通の文言（LotCard・RailCard・StockerCard。ui-redesign U3 で §3.13 に短縮）

enum MapCardText {
    /// 設置済み装置の表示名「E1 #2」（ID＋通し番号だけ。機種名は付けない、ui-redesign §3.13）。
    /// 通し番号は ToolCardInfo と同じ（同モデルの購入順、1 始まり）
    static func toolName(state: GameState, toolId: UUID) -> String {
        let installed = Engine.installedTools(state: state)
        guard let tool = installed.first(where: { $0.id == toolId }) else { return "撤去済み" }
        let sameModel = installed
            .filter { $0.modelId == tool.modelId }
            .sorted { ($0.purchasedAt, $0.id.uuidString) < ($1.purchasedAt, $1.id.uuidString) }
        let serial = (sameModel.firstIndex(where: { $0.id == toolId }) ?? 0) + 1
        return "\(tool.modelId) #\(serial)"
    }

    /// 装置の工程（撤去済み・不明なら nil）。RailCard の増設ボタンに使う
    static func toolProcess(state: GameState, toolId: UUID) -> ProcessType? {
        Engine.installedTools(state: state)
            .first(where: { $0.id == toolId })
            .flatMap { Catalog.model(id: $0.modelId)?.process }
    }

    /// ロットの行き先の装置 id（destinationToolId を優先し、無ければレール搬送の destination が装置のとき）
    static func destinationToolId(lot: Lot) -> UUID? {
        if let toolId = lot.destinationToolId { return toolId }
        if case .tool(let toolId)? = lot.destination { return toolId }
        return nil
    }

    /// ロットの行き先（destinationToolId を優先し、無ければレール搬送の destination）
    static func destinationText(state: GameState, lot: Lot) -> String {
        if let toolId = lot.destinationToolId {
            return toolName(state: state, toolId: toolId)
        }
        switch lot.destination {
        case .tool(let toolId):
            return toolName(state: state, toolId: toolId)
        case .stocker:
            return "ストッカー"
        case .shipping:
            return "出荷口"
        case nil:
            return "未定"
        }
    }

    /// ゲーム内の分を「12.5h」に
    static func hoursText(_ gameMin: Double) -> String {
        "\(MoneyFormat.decimal(max(gameMin, 0) / 60, digits: 1))h"
    }
}

// MARK: - フロア上カードの外枠（ProblemsPopover と同じ角丸パネル、下部オーバーレイ前提）

extension View {
    func mapCardBackground() -> some View {
        padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16).fill(.regularMaterial))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.08)))
            .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
            .padding(.horizontal, 12)
    }
}
