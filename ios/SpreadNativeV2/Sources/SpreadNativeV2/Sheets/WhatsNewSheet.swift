#if os(iOS)
import SwiftUI

/// One calm, readable release-note surface for both Classic and Life.
/// It is informational only: no account, tracking, update polling or planner writes.
struct WhatsNewSheet: View {
    var showHistory = false
    /// The entries this build brought in, shown as one card until the user asks for history.
    var current: [SpreadReleaseNote] = []
    @Environment(\.dismiss) private var dismiss
    @State private var historyExpanded = false

    private var releases: [SpreadReleaseNote] {
        if showHistory || historyExpanded { return SpreadReleaseNotes.entries }
        return SpreadReleaseNotes.combined(current).map { [$0] } ?? []
    }

    var body: some View {
        SpreadSheetStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Spread.space5) {
                    VStack(alignment: .leading, spacing: 10) {
                        Image(systemName: "sparkles")
                            .font(.system(.title, weight: .medium))
                            .foregroundStyle(Spread.accent)
                            .frame(minWidth: 54, minHeight: 54)
                            .background(LifePalette.fill, in: RoundedRectangle(cornerRadius: Spread.radiusRow))
                            .accessibilityHidden(true)
                        Text("What's New")
                            .font(Spread.title)
                            .foregroundStyle(LifePalette.ink)
                            .accessibilityAddTraits(.isHeader)
                        Text("A quick look at what has changed in Spread.")
                            .font(.subheadline)
                            .foregroundStyle(LifePalette.secondary)
                    }
                    .padding(.bottom, Spread.space1)

                    if releases.isEmpty {
                        ContentUnavailableView("No release notes yet", systemImage: "doc.text",
                                               description: Text("Future updates will appear here."))
                            .frame(minHeight: 160)
                    } else {
                        ForEach(releases) { release in
                            releaseCard(release)
                        }
                    }
                    if !showHistory && !historyExpanded && SpreadReleaseNotes.entries.count > 1 {
                        Button {
                            historyExpanded = true
                        } label: {
                            Label("See past updates", systemImage: "clock.arrow.circlepath")
                                .frame(maxWidth: .infinity, minHeight: Spread.minimumTarget, alignment: .leading)
                        }
                        .foregroundStyle(Spread.accent)
                        .accessibilityIdentifier("whats-new-history")
                    }
                }
                .frame(maxWidth: 620, alignment: .leading)
                .padding(Spread.space5)
                .frame(maxWidth: .infinity)
            }
            .background(LifePalette.canvas)
            .scrollIndicators(.hidden)
            .navigationTitle("What's New")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("whats-new-done")
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("whats-new-sheet")
    }

    private func releaseCard(_ release: SpreadReleaseNote) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Version " + release.version)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Spread.accent)
                Spacer(minLength: 8)
                Text(formattedDate(release.date))
                    .font(.footnote)
                    .foregroundStyle(LifePalette.secondary)
            }
            Text(release.title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(LifePalette.ink)
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(release.changes.enumerated()), id: \.offset) { index, change in
                HStack(alignment: .top, spacing: Spread.space3) {
                    Text(String(format: "%02d", index + 1))
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(Spread.accent)
                        // A minimum, not a fixed width, so the number keeps room at larger text sizes.
                        .frame(minWidth: 28, alignment: .leading)
                        .accessibilityHidden(true)
                    Text(change)
                        .font(.body)
                        .foregroundStyle(LifePalette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LifePalette.surface, in: RoundedRectangle(cornerRadius: Spread.radiusCard))
        .overlay(RoundedRectangle(cornerRadius: Spread.radiusCard)
            .strokeBorder(LifePalette.line, lineWidth: 1))
        .accessibilityIdentifier("whats-new-release-" + release.id)
    }

    private func formattedDate(_ iso: String) -> String {
        let input = DateFormatter()
        input.dateFormat = "yyyy-MM-dd"
        input.locale = Locale(identifier: "en_US_POSIX")
        guard let date = input.date(from: iso) else { return iso }
        return date.formatted(date: .abbreviated, time: .omitted)
    }
}
#endif
