import SwiftUI

// MARK: - 目標ストリップ（HUD 直下、高さ 40pt、常時表示）と GoalCard
// 設計書 design/ui-redesign-2026-12-02.md §3.2。表示内容は GameStore.goal で決まる。
// ミッション短文は旧 StatsView.missionTexts の置き換え（View 側に持つ）。

enum MissionText {
    /// ミッション段 0〜4 の短文（各 9 字以内）
    static let steps: [String] = [
        "ピンチで全体を見る",
        "装置をタップ",
        "赤い装置をタップ",
        // 改善設計 §2.2.2：段 3 は律速の工程に置いて WPH を上げる、段 4 はレールを新しく敷く
        "律速に装置を置く",
        "レールを延ばす",
    ]
    /// GoalCard の段 3・4 に添える案内（改善設計 §2.2.2。ゲーム画面の句点なしの規則に合わせる）
    static let railHint = "空き地に置くとレールも引かれる"
    /// 全達成の a11y ラベル（ストリップと GoalCard で共用）
    static let allDoneLabel = "全目標達成"
}

struct GoalStrip: View {
    let goal: GoalDisplay
    var onTap: () -> Void

    static let height: CGFloat = 40

    var body: some View {
        Button(action: onTap) {
            content
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, minHeight: 36, maxHeight: 36, alignment: .leading)
                .background(Capsule().fill(.ultraThinMaterial))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .frame(height: Self.height)
    }

    @ViewBuilder
    private var content: some View {
        switch goal {
        case .mission(let step):
            HStack(spacing: 8) {
                Image(systemName: "flag.fill")
                    .foregroundStyle(.orange)
                Text(MissionText.steps[min(max(step, 0), MissionText.steps.count - 1)])
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                MissionDots(step: step)
            }
        case .milestone(_, let title, let progress):
            HStack(spacing: 8) {
                Image(systemName: "flag.fill")
                    .foregroundStyle(Color.accentColor)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                ProgressView(value: min(max(progress, 0), 1))
                    .frame(width: 60)
                Text(MoneyFormat.percent(progress, digits: 0))
                    .font(.caption.bold().monospacedDigit())
                    .fixedSize()
            }
        case .allDone:
            HStack {
                Image(systemName: "flag.checkered")
                    .foregroundStyle(.green)
                    .accessibilityLabel(Text(MissionText.allDoneLabel))
                Spacer(minLength: 0)
            }
        }
    }
}

/// ミッションの進みのドット 5 個（済＝塗り、今＝橙、先＝枠）
private struct MissionDots: View {
    let step: Int

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<MissionText.steps.count, id: \.self) { index in
                if index < step {
                    Circle().fill(Color.accentColor)
                } else if index == step {
                    Circle().fill(Color.orange)
                } else {
                    Circle().strokeBorder(Color.secondary, lineWidth: 1)
                }
            }
            .frame(width: 8, height: 8)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("ミッション \(step + 1)/\(MissionText.steps.count)"))
    }
}

// MARK: - GoalCard（目標ストリップのタップで開く下部カード）

struct GoalCard: View {
    @EnvironmentObject private var store: GameStore

    var onClose: () -> Void
    /// 事務所シートで全件を見る
    var onOpenOffice: () -> Void

    var body: some View {
        MapCardContainer(onClose: onClose) {
            switch store.goal {
            case .mission(let step):
                missionList(step: step)
            case .milestone, .allDone:
                milestoneList
            }
        }
    }

    // MARK: ミッション中：5 段の一覧

    private func missionList(step: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(MissionText.steps.indices, id: \.self) { index in
                HStack(spacing: 10) {
                    if index < step {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    } else if index == step {
                        Image(systemName: "flag.fill").foregroundStyle(.orange)
                    } else {
                        Image(systemName: "circle").foregroundStyle(.secondary)
                    }
                    Text(MissionText.steps[index])
                        .font(.subheadline.weight(index == step ? .bold : .regular))
                        .foregroundStyle(index > step ? Color.secondary : Color.primary)
                }
                .frame(minHeight: 32)
            }
            if step == 3 || step == 4 {
                Label(MissionText.railHint, systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }
        }
    }

    // MARK: それ以降：未達 3 件＋直近の達成 1 件

    private var milestoneList: some View {
        let state = store.state
        let derived = store.derived
        let pending = Catalog.milestones.filter { state.stats.achievedMilestones[$0.id] == nil }.prefix(3)
        let latest = state.stats.achievedMilestones.max { $0.value < $1.value }
            .flatMap { Catalog.milestone(id: $0.key) }
        return VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(pending)) { spec in
                let texts = Engine.milestoneProgressTexts(state: state, derived: derived, spec: spec)
                let progress = Engine.milestoneProgress(state: state, derived: derived, spec: spec)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Image(systemName: "flag.fill")
                            .foregroundStyle(Color.accentColor)
                        Text(spec.title)
                            .font(.subheadline.bold())
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(MoneyFormat.percent(progress, digits: 0))
                            .font(.caption.bold().monospacedDigit())
                    }
                    ProgressView(value: min(max(progress, 0), 1))
                    HStack(spacing: 12) {
                        Text("現在 \(texts.current)")
                        Text("目標 \(texts.target)")
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
            }
            if pending.isEmpty {
                Image(systemName: "flag.checkered")
                    .font(.title2)
                    .foregroundStyle(.green)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel(Text(MissionText.allDoneLabel))
            }
            if let latest {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(latest.title)
                            .font(.caption.bold())
                        Text(latest.learningNote)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(4)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            HStack {
                Spacer()
                IconButton44(systemImage: "chart.bar.doc.horizontal", label: "事務所", action: onOpenOffice)
            }
        }
    }
}
