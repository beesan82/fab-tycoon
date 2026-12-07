import SwiftUI

// MARK: - バナー（目標ストリップの直下、1 行・高さ 36pt）
// 設計書 design/ui-redesign-2026-12-02.md §3.14。旧 FieldNoteToast・MarketEventToast を統合した。
// GameStore.banner を 1 件ずつ 5 秒出す。種別ラベルは出さず、アイコンで区別する。
// 現場ノートの本文はここに出さない（資料室で読む。読まなくても進む）。

struct BannerView: View {
    @EnvironmentObject private var store: GameStore

    let banner: Banner
    /// タップ先がある種別だけ呼ぶ（現場ノート・目標達成・研究完了）
    var onTap: (Banner) -> Void

    static let height: CGFloat = 36
    static let displaySeconds: Double = 5
    // 「戻す」は常設の丸ボタン（ContentView・UndoStackButton）へ移した（trackDRAG S0 §1.8）

    var body: some View {
        let look = self.look
        HStack(spacing: 8) {
            Image(systemName: look.icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(look.tint)
            look.content
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: Self.height)
        .background(Capsule().fill(.regularMaterial))
        .overlay(Capsule().strokeBorder(look.tint.opacity(0.35)))
        .shadow(color: .black.opacity(0.12), radius: 4, y: 1)
        .padding(.horizontal, 12)
        .contentShape(Capsule())
        .onTapGesture {
            guard isTappable else { return }
            onTap(banner)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isTappable ? .isButton : [])
        .task(id: banner) {
            try? await Task.sleep(for: .seconds(Self.displaySeconds))
            guard !Task.isCancelled, store.banner == banner else { return }
            withAnimation { store.dismissBanner() }
        }
    }

    private var isTappable: Bool {
        switch banner {
        case .fieldNote, .milestone, .researchDone: return true
        default: return false
        }
    }

    private struct Look {
        let icon: String
        let tint: Color
        let content: AnyView
    }

    private var look: Look {
        switch banner {
        case .fieldNote(let id):
            let title = Engine.fieldNoteTitle(id: id, state: store.state, derived: store.derived)
            return Look(icon: "note.text", tint: .orange, content: AnyView(Text(title)))
        case .marketStart(let specId):
            let spec = Catalog.marketEvent(id: specId)
            let text = spec.map { "\($0.name) \($0.effectText)" } ?? specId
            return Look(icon: "megaphone.fill", tint: .accentColor, content: AnyView(Text(text)))
        case .marketEnd(let specId):
            let name = Catalog.marketEvent(id: specId)?.name ?? specId
            return Look(icon: "megaphone", tint: .secondary, content: AnyView(Text("\(name) 終了")))
        case .milestone(let id):
            let title = Catalog.milestone(id: id)?.title ?? id
            return Look(icon: "flag.checkered", tint: .green, content: AnyView(Text(title)))
        case .researchDone(let id):
            let name = Catalog.research(id: id)?.name ?? id
            return Look(icon: "flask.fill", tint: .green, content: AnyView(Text(name)))
        case .placement(let feedback):
            if feedback.connected {
                return Look(icon: "checkmark.circle.fill", tint: .green,
                            content: AnyView(FromTo(from: feedback.lineWPHBefore, to: feedback.lineWPHAfter,
                                                    systemImage: "speedometer", label: "ライン")))
            }
            return Look(icon: "powerplug", tint: .orange,
                        content: AnyView(Text("未接続").foregroundStyle(.orange)))
        case .info(let text, let isError):
            return Look(icon: isError ? "exclamationmark.circle" : "info.circle",
                        tint: isError ? .red : .accentColor,
                        content: AnyView(Text(text).monospacedDigit()))
        }
    }
}
