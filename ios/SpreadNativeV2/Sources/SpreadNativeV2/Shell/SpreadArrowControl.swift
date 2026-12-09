#if os(iOS)
import SwiftUI

/// Slower first, faster later. Holding is bounded by the gesture lifetime;
/// the arrow never generates an unbounded calendar jump from one tap.
enum SpreadHoldPace {
    static let initialDelayMilliseconds = 440

    static func repeatDelayMilliseconds(afterStep index: Int) -> Int {
        if index < 5 { return 270 }
        if index < 14 { return 165 }
        return 105
    }
}

/// A 44pt accessible arrow used by calendar and budget value controls.
/// A brief touch advances once; optional press-and-hold repeats until release.
/// Default VoiceOver/keyboard button action remains a single step.
struct SpreadArrowButton: View {
    let direction: Int
    let label: String
    var disabled = false
    var repeatsOnHold = false
    let onStep: () -> Void

    @State private var touching = false
    @State private var repeated = false
    @State private var holdTask: Task<Void, Never>?

    var body: some View {
        Button(action: onStep) {
            SpreadIcon(name: direction < 0 ? "lucide-chevron-left" : "lucide-chevron-right", size: 20)
                .font(.body.weight(.semibold))
                .foregroundStyle(disabled ? Spread.secondary : Spread.ink)
                .frame(width: Spread.minimumTarget, height: Spread.minimumTarget)
                .background(refinedChip)
                .frame(width: Spread.minimumTarget, height: 52)
                .contentShape(Rectangle())
        }
        .buttonStyle(.spreadPress)
        .disabled(disabled)
        // Touch handling owns the gesture, so releasing after a hold never
        // emits a stray extra week. VoiceOver still activates the real button.
        .highPriorityGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in beginTouch() }
                .onEnded { _ in endTouch() }
        )
        .accessibilityLabel(label)
        .accessibilityHint(repeatsOnHold ? "Touch and hold to move faster" : "Adjust one step")
        .onDisappear { cancelTouch() }
    }

    /// A raised 44 pt chip with a hairline edge, so the arrow reads as a control rather than as text.
    private var refinedChip: some View {
        Circle()
            .fill(LinearGradient(colors: [Spread.elevated, Spread.inset], startPoint: .top, endPoint: .bottom))
            .overlay(Circle().strokeBorder(Spread.line, lineWidth: 1))
            .shadow(color: Spread.shadow, radius: 3, y: 2)
            .opacity(disabled ? 0.45 : 1)
    }

    private func beginTouch() {
        guard !disabled, !touching else { return }
        touching = true
        repeated = false
        guard repeatsOnHold else { return }
        holdTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .milliseconds(SpreadHoldPace.initialDelayMilliseconds))
            } catch { return }
            var index = 0
            while !Task.isCancelled && touching {
                repeated = true
                onStep()
                do {
                    try await Task.sleep(for: .milliseconds(SpreadHoldPace.repeatDelayMilliseconds(afterStep: index)))
                } catch { return }
                index += 1
            }
        }
    }

    private func endTouch() {
        guard touching else { return }
        let wasRepeating = repeated
        cancelTouch()
        if !wasRepeating && !disabled { onStep() }
    }

    private func cancelTouch() {
        touching = false
        holdTask?.cancel()
        holdTask = nil
        repeated = false
    }
}

/// Same left / centered value / right affordance for hours and calendar.
/// The centered value remains an accessible button when it opens direct entry.
struct SpreadArrowValueControl: View {
    let value: String
    var detail: String? = nil
    var onValue: (() -> Void)? = nil
    var valueIdentifier = "arrow-current-value"
    var guideValue: Bool? = nil
    var guideIncrease: Bool? = nil
    var leftDisabled = false
    var rightDisabled = false
    var repeatsOnHold = false
    var leftLabel = "Decrease"
    var rightLabel = "Increase"
    let onMove: (Int) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 0) {
            SpreadArrowButton(direction: -1, label: leftLabel,
                              disabled: leftDisabled, repeatsOnHold: repeatsOnHold) { onMove(-1) }
                .firstWeekSpotlight(guideValue == true || guideIncrease == true ? false : nil)
            Button { onValue?() } label: {
                VStack(spacing: 2) {
                    // Standard sizes may shrink a little to fit. Accessibility sizes wrap instead, so text is never scaled down.
                    Text(value)
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .multilineTextAlignment(.center)
                        .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                        .minimumScaleFactor(typeSize.isAccessibilitySize ? 1 : 0.8)
                        .foregroundStyle(Spread.ink)
                    if let detail {
                        Text(detail)
                            .font(.caption2)
                            .foregroundStyle(Spread.secondary)
                            .multilineTextAlignment(.center)
                            .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                            .minimumScaleFactor(typeSize.isAccessibilitySize ? 1 : 0.8)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 52)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(onValue == nil)
            .accessibilityLabel(value + (detail.map { ", " + $0 } ?? ""))
            .accessibilityIdentifier(valueIdentifier)
            .firstWeekSpotlight(guideValue, radius: 24)
            SpreadArrowButton(direction: 1, label: rightLabel,
                              disabled: rightDisabled, repeatsOnHold: repeatsOnHold) { onMove(1) }
                .firstWeekSpotlight(guideIncrease ?? (guideValue == true ? false : nil), radius: 22)
        }
        .frame(maxWidth: .infinity, minHeight: 54)
        .padding(3)
        // Refined: an inset capsule with a hairline edge, holding raised arrow chips.
        .background(Capsule().fill(Spread.inset))
        .overlay(Capsule().strokeBorder(Spread.line, lineWidth: 1))
        .accessibilityElement(children: .contain)
    }
}
#endif
