import SwiftUI

// MARK: - 研究カード（下部カード、高さは画面の 56% まで。行はスクロール）
// 設計書 design/ui-redesign-2026-12-02.md §3.6(c)。旧 ResearchView（ContentView.swift）を移した。
// learningText は行の book ボタンで、その行の下に開く（件数も文面も減らさない）。
// 脚注「研究は同時に1件まで…」は削除（§2.4）。

struct ResearchCard: View {
    @EnvironmentObject private var store: GameStore

    /// 開いた時にスクロールして強調する研究（ノードの鍵・研究完了バナーから）
    let focusId: String?
    var onClose: () -> Void

    @State private var branch: ResearchBranch = .production
    /// learningText を開いている行
    @State private var expandedIds: Set<String> = []
    /// 無効の行をタップした時だけ不可理由を出す
    @State private var reasonShownId: String?

    static let maxHeightFraction: CGFloat = 0.56

    var body: some View {
        // body は store の更新（tick）ごとに再評価されるので、残り時間は Date() で求めてよい
        let now = Date()
        MapCardContainer(onClose: onClose) {
            VStack(alignment: .leading, spacing: 10) {
                inProgressHeader(now: now)
                Picker("", selection: $branch) {
                    ForEach(ResearchBranch.allCases) { branch in
                        Text(branch.displayName).tag(branch)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                rows
            }
        }
        // ToolCard の展開段と同じ測り方（ContentView の領域に対する割合）
        .containerRelativeFrame(.vertical, alignment: .bottom) { length, _ in
            length * Self.maxHeightFraction
        }
        .onAppear {
            store.markResearchCompletionSeen()
            if let focusId, let spec = Catalog.research(id: focusId) {
                branch = spec.branch
            }
        }
        .onChange(of: focusId) { _, newValue in
            if let newValue, let spec = Catalog.research(id: newValue) {
                branch = spec.branch
            }
        }
    }

    // MARK: 上端：研究中

    @ViewBuilder
    private func inProgressHeader(now: Date) -> some View {
        if let id = store.state.research.inProgressId, let spec = Catalog.research(id: id) {
            let remaining = Engine.researchRemainingSeconds(state: store.state, now: now) ?? 0
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "hourglass")
                        .foregroundStyle(.orange)
                    Text(spec.name)
                        .font(.subheadline.bold())
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("あと \(MoneyFormat.duration(remaining))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.orange)
                }
                ProgressView(value: spec.durationSeconds > 0
                             ? min(max(1 - remaining / spec.durationSeconds, 0), 1) : 1)
                    .tint(.orange)
            }
        }
    }

    // MARK: 行

    private var rows: some View {
        let specs = Catalog.research.filter { $0.branch == branch }
        return ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(specs) { spec in
                        researchRow(spec)
                            .id(spec.id)
                        Divider()
                    }
                }
            }
            .onAppear { scrollToFocus(reader) }
            .onChange(of: branch) { _, _ in scrollToFocus(reader) }
        }
    }

    private func scrollToFocus(_ reader: ScrollViewProxy) {
        guard let focusId, Catalog.research(id: focusId)?.branch == branch else { return }
        DispatchQueue.main.async {
            withAnimation(.easeOut(duration: 0.2)) { reader.scrollTo(focusId, anchor: .center) }
        }
    }

    private func researchRow(_ spec: ResearchSpec) -> some View {
        let research = store.state.research
        let isCompleted = research.completedIds.contains(spec.id)
        let isInProgress = research.inProgressId == spec.id
        let canStart = Engine.canStartResearch(state: store.state, researchId: spec.id)
        let isExpanded = expandedIds.contains(spec.id)
        let isFocused = spec.id == focusId
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                statusIcon(spec, isCompleted: isCompleted, isInProgress: isInProgress)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(spec.name)
                        .font(.subheadline.bold())
                        .lineLimit(1)
                    Text(spec.effectText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Button {
                    withAnimation(.easeOut(duration: 0.15)) {
                        if isExpanded { expandedIds.remove(spec.id) } else { expandedIds.insert(spec.id) }
                    }
                } label: {
                    Image(systemName: isExpanded ? "book.fill" : "book")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .accessibilityLabel(Text("解説"))
                if !isCompleted && !isInProgress {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("\(MoneyFormat.yen(spec.costYen))／\(MoneyFormat.duration(spec.durationSeconds))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(store.state.cashYen < spec.costYen ? Color.red : Color.secondary)
                            .lineLimit(1)
                        Button {
                            if store.startResearch(spec.id) { reasonShownId = nil }
                        } label: {
                            Text("開始")
                                .font(.subheadline.bold())
                                .frame(minWidth: 56, minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!canStart)
                    }
                }
            }
            .frame(minHeight: 60)
            .contentShape(Rectangle())
            .onTapGesture {
                // 無効の行をタップした時だけ不可理由を出す（もう一度で消す）
                guard !isCompleted && !isInProgress && !canStart else { return }
                reasonShownId = reasonShownId == spec.id ? nil : spec.id
            }
            if reasonShownId == spec.id, !canStart,
               let reason = Engine.researchBlockReason(state: store.state, researchId: spec.id) {
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
            if isExpanded {
                Text(spec.learningText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 6)
            }
        }
        .padding(.horizontal, 4)
        .background(isFocused ? Color.accentColor.opacity(0.08) : Color.clear)
    }

    /// 完了 checkmark.circle.fill 緑／研究中 hourglass 橙／前提不足 lock.fill／着手可は無し
    @ViewBuilder
    private func statusIcon(_ spec: ResearchSpec, isCompleted: Bool, isInProgress: Bool) -> some View {
        if isCompleted {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .accessibilityLabel(Text("完了"))
        } else if isInProgress {
            Image(systemName: "hourglass")
                .foregroundStyle(.orange)
                .accessibilityLabel(Text("研究中"))
        } else if let prerequisiteId = spec.prerequisiteId,
                  !store.state.research.completedIds.contains(prerequisiteId) {
            Image(systemName: "lock.fill")
                .foregroundStyle(.secondary)
                .accessibilityLabel(Text("前提不足"))
        } else {
            Color.clear
        }
    }
}
