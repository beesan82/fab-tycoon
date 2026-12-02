import SwiftUI

// MARK: - ドック（下端 4 ボタン、高さ 64pt）
// 設計書 design/ui-redesign-2026-12-02.md §3.4。建設／問題／経営／資料。
// 同じボタンをもう一度押すと閉じる（開閉は ContentView が判定する）。ミッション段 3・4 の間は「建設」を橙に脈動させる。

enum DockItem: Hashable {
    case build, problems, manage, library
}

struct DockView: View {
    /// 開いている行き先（強調表示に使う）
    let selected: DockItem?
    /// 倉庫の台数
    let buildBadge: Int
    let problemsCount: Int
    /// デッドロック／ライン停止なら赤、それ以外は橙バッジ
    let problemsCritical: Bool
    /// 研究完了未読＋補助金申請可
    let manageBadge: Int
    /// 図鑑の NEW＋このセッションで出た現場ノート
    let libraryBadge: Int
    /// 「建設」を脈動させる（ミッション段 3・4）
    let pulseBuild: Bool
    var onSelect: (DockItem) -> Void

    @State private var pulsing = false

    var body: some View {
        HStack(spacing: 0) {
            dockButton(.build, title: "建設", systemImage: "hammer.fill", badge: buildBadge, badgeColor: .orange)
            dockButton(.problems, title: "問題", systemImage: "exclamationmark.triangle.fill", badge: problemsCount,
                       badgeColor: problemsCritical ? .red : .orange)
            dockButton(.manage, title: "経営", systemImage: "briefcase.fill", badge: manageBadge, badgeColor: .orange)
            dockButton(.library, title: "資料", systemImage: "books.vertical.fill", badge: libraryBadge,
                       badgeColor: .orange)
        }
        .frame(height: 64)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial)
        .onChange(of: pulseBuild, initial: true) { _, isOn in
            if isOn {
                withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { pulsing = true }
            } else {
                withAnimation(.easeOut(duration: 0.2)) { pulsing = false }
            }
        }
    }

    private func dockButton(_ item: DockItem, title: String, systemImage: String, badge: Int,
                            badgeColor: Color) -> some View {
        let isSelected = selected == item
        let isPulsing = item == .build && pulseBuild
        let tint: Color = isPulsing ? .orange : (isSelected ? .accentColor : .primary)
        return Button {
            onSelect(item)
        } label: {
            VStack(spacing: 2) {
                Image(systemName: systemImage)
                    .font(.title3.weight(.semibold))
                    .frame(height: 26)
                    .opacity(isPulsing && pulsing ? 0.35 : 1)
                    .overlay(alignment: .topTrailing) {
                        if badge > 0 {
                            Text(badge > 99 ? "99+" : "\(badge)")
                                .font(.caption2.bold())
                                .monospacedDigit()
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(badgeColor))
                                .fixedSize()
                                .offset(x: 14, y: -6)
                        }
                    }
                Text(title)
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
                    .padding(4)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityValue(badge > 0 ? Text("\(badge)") : Text(""))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
