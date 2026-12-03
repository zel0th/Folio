import SwiftUI

/// Cover sections keep the same usable width as the ungrouped cover grid;
/// the native disclosure indentation would otherwise shrink each level.
struct LibraryCoverDisclosureStyle: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { configuration.isExpanded.toggle() } label: {
                HStack(spacing: 8) {
                    Image(systemName: configuration.isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12)
                        .accessibilityHidden(true)
                    configuration.label
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(configuration.isExpanded ? L("Развёрнуто") : L("Свёрнуто"))
            if configuration.isExpanded { configuration.content }
        }
    }
}
