#if os(iOS)
import SwiftUI
import UIKit

extension View {
    /// Dim the other controls around the active one. The outline never handles taps.
    func firstWeekSpotlight(_ highlighted: Bool?, radius: CGFloat = Spread.radiusSmall) -> some View {
        opacity(highlighted == false ? 0.72 : 1)
            .overlay {
                if highlighted == true {
                    RoundedRectangle(cornerRadius: radius)
                        .strokeBorder(LifePalette.accent, lineWidth: 2)
                        .padding(-3)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }

    func firstWeekInstruction(_ instruction: String?, onBack: (() -> Void)? = nil,
                              backDisabled: Bool = false) -> some View {
        safeAreaInset(edge: .top, spacing: 0) {
            if let instruction {
                HStack(alignment: .center, spacing: Spread.space3) {
                    if let onBack {
                        Button(action: onBack) {
                            Image(systemName: "chevron.backward")
                                .font(.body.weight(.semibold))
                                .frame(width: Spread.minimumTarget, height: Spread.minimumTarget)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Back to the guide")
                        .accessibilityIdentifier("life-first-week-editor-back")
                        .disabled(backDisabled)
                    }
                    Text(instruction)
                        .font(.callout.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilitySortPriority(1)
                        .accessibilityIdentifier("life-first-week-instruction")
                }
                .frame(maxWidth: 620)
                .padding(.horizontal, Spread.space4)
                .padding(.vertical, Spread.space3)
                .foregroundStyle(LifePalette.ink)
                .frame(maxWidth: .infinity)
                .background(LifePalette.surface)
                .overlay(alignment: .bottom) { Divider() }
                .onChange(of: instruction, initial: true) { _, value in
                    if UIAccessibility.isVoiceOverRunning {
                        UIAccessibility.post(notification: .announcement, argument: value)
                    }
                }
            }
        }
    }
}
#endif
