import SwiftUI

/// Digest rows grouped by day, separated by hairlines inset to the text.
/// ↑/↓ or j/k move the selection; Return opens the selected video.
struct DigestList: View {
    @Environment(AppState.self) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let sections: [DigestSection]
    /// Pages take keyboard focus on appear; search results leave it in the search field.
    var takesFocus = true
    @State private var selection: String?
    @FocusState private var focused: Bool

    private var ids: [String] { sections.flatMap(\.items).map(\.id) }

    var body: some View {
        ScrollViewReader { proxy in
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: []) {
                ForEach(sections) { section in
                    if let day = section.day {
                        Text(day.label)
                            .sectionLabelStyle()
                            .padding(.horizontal, Theme.Digest.rowHorizontalPadding)
                            .padding(.top, Theme.Metrics.group)
                            .padding(.bottom, Theme.Metrics.compact / 2)
                            .accessibilityAddTraits(.isHeader)
                    }
                    ForEach(Array(section.items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 {
                            Rectangle().fill(Theme.hairline)
                                .frame(height: Theme.Metrics.hairline)
                                .padding(.leading, Theme.Digest.hairlineInset)
                        }
                        DigestRow(item: item, selected: focused && selection == item.id)
                            .id(item.id)
                            .simultaneousGesture(TapGesture().onEnded { selection = item.id })
                    }
                }
            }
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .onKeyPress(keys: [.upArrow, .downArrow, .return, "j", "k"]) { press in
                handle(press.key, proxy: proxy)
            }
            .onAppear { if takesFocus { focused = true } }
            // Keyboard focus is always visible: with focus and no selection,
            // the first row is selected, so Return and ↑/↓ work at once.
            .onChange(of: focused, initial: true) { _, isFocused in
                if isFocused, selection == nil { selection = ids.first }
            }
            .onChange(of: ids) { _, current in
                if let selection, !current.contains(selection) { self.selection = focused ? current.first : nil }
            }
            .onChange(of: focused ? selection : nil, initial: true) { _, row in state.selectedDigestRow = row }
            .onDisappear { state.selectedDigestRow = nil }
        }
    }

    private func handle(_ key: KeyEquivalent, proxy: ScrollViewProxy) -> KeyPress.Result {
        if key == .return {
            guard let selection else { return .ignored }
            state.open(selection)
            return .handled
        }
        let all = ids
        guard !all.isEmpty else { return .ignored }
        let step = key == .upArrow || key == "k" ? -1 : 1
        let next: Int
        if let selection, let index = all.firstIndex(of: selection) {
            next = min(max(index + step, 0), all.count - 1)
        } else {
            next = step > 0 ? 0 : all.count - 1
        }
        withAnimation(Theme.motion(reduceMotion)) {
            selection = all[next]
            proxy.scrollTo(all[next])
        }
        return .handled
    }
}

/// Page chrome for the digest: large title, one summary line, an optional
/// action, then the list or a centred empty state.
struct DigestPage<Empty: View, Accessory: View>: View {
    let title: String
    var summary: String?
    let sections: [DigestSection]
    var refreshing = false
    var onRefresh: (() -> Void)?
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var empty: Empty

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                if sections.isEmpty {
                    empty.frame(maxWidth: .infinity)
                } else {
                    DigestList(sections: sections)
                }
            }
            .frame(maxWidth: Theme.Digest.columnWidth, alignment: .leading)
            .padding(.horizontal, Theme.Metrics.wide - Theme.Digest.rowHorizontalPadding)
            .padding(.top, Theme.Metrics.group)
            .padding(.bottom, Theme.Metrics.section)
            // Centre the reading column so wide windows don't leave a dead band on the right.
            .frame(maxWidth: .infinity)
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: Theme.Digest.lineSpacing) {
                Text(title).font(Theme.Fonts.display).tracking(Theme.Digest.displayTracking).lineLimit(1)
                if let summary {
                    Text(summary).font(Theme.Fonts.callout).foregroundStyle(Theme.muted).monospacedDigit()
                }
            }
            Spacer()
            accessory
            if let onRefresh { DigestRefreshButton(refreshing: refreshing, action: onRefresh) }
        }
        .padding(.horizontal, Theme.Digest.rowHorizontalPadding)
    }
}

struct DigestRefreshButton: View {
    let refreshing: Bool
    let action: () -> Void

    var body: some View {
        // No spinner here: the sidebar footer says "Checking channels…".
        Button(action: action) { Image(systemName: "arrow.clockwise") }
        .buttonStyle(.borderless)
        .foregroundStyle(Theme.muted)
        .disabled(refreshing)
        .help("Check for new uploads")
        .accessibilityLabel(refreshing ? "Checking for new uploads" : "Check for new uploads")
    }
}
