import SwiftUI

struct Badge: View {
    let text: String
    var symbol: String?
    let style: BadgeStyle
    var large = false
    var fixedWidth: CGFloat?
    var minWidth: CGFloat?
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        let inverted = prominence == .increased
        let foreground = inverted ? Color.white : Color(nsColor: style.foreground)
        HStack(spacing: PWSpace.s1) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: large ? 10 : 8, weight: .bold))
            }
            Text(verbatim: text).font(large ? PWFont.badgeLarge : PWFont.badge).lineLimit(1)
        }
        .foregroundStyle(foreground)
        .padding(.horizontal, large ? PWSpace.s2 : PWSpace.s1)
        .frame(height: large ? 20 : 16)
        .frame(minWidth: fixedWidth ?? minWidth, maxWidth: fixedWidth, alignment: .center)
        .background {
            RoundedRectangle(cornerRadius: PWRadius.badge)
                .fill(inverted ? Color.white.opacity(0.14) : (style.background.map { Color(nsColor: $0) } ?? .clear))
        }
        .overlay {
            if style.outlined && !inverted {
                RoundedRectangle(cornerRadius: PWRadius.badge)
                    .strokeBorder(PWColor.borderStrong, lineWidth: 1)
            }
        }
    }
}

struct MethodBadge: View {
    let method: String

    var body: some View {
        Text(verbatim: method.uppercased())
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .foregroundStyle(Color(nsColor: PWSemantic.methodColor(method)))
    }
}

struct StatusBadge: View {
    let record: FlowRecord
    var large = false

    var body: some View {
        let presentation = PWSemantic.status(record)
        Group {
            if presentation.isPending {
                HStack(spacing: PWSpace.s1) {
                    ProgressView().controlSize(.mini)
                    Text(verbatim: presentation.label).font(large ? PWFont.badgeLarge : PWFont.badge)
                }
                .foregroundStyle(PWColor.textSecondary)
            } else {
                Badge(
                    text: large ? largeLabel(presentation) : presentation.label,
                    symbol: presentation.symbol,
                    style: presentation.style,
                    large: large,
                    minWidth: large ? nil : 44
                )
            }
        }
        .help(presentation.tooltip)
    }

    private func largeLabel(_ presentation: StatusPresentation) -> String {
        guard !record.isConnect, presentation.symbol == nil || record.statusClass != nil, let code = record.flow.response?.statusCode else { return presentation.label }
        return String(code) + " " + HTTPStatusText.phrase(for: code)
    }
}

struct ChipToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        ChipBody(configuration: configuration)
    }

    private struct ChipBody: View {
        let configuration: Configuration
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            Button {
                configuration.isOn.toggle()
            } label: {
                HStack(spacing: PWSpace.s1) {
                    if configuration.isOn {
                        Image(systemName: "checkmark").font(.system(size: 9, weight: .bold))
                    }
                    configuration.label.font(PWFont.chip)
                }
                .foregroundStyle(configuration.isOn ? PWColor.accentText : PWColor.textSecondary)
                .padding(.horizontal, PWSpace.s2)
                .frame(height: 22)
                .background {
                    RoundedRectangle(cornerRadius: PWRadius.control)
                        .fill(configuration.isOn ? PWColor.accentTint : (hovering ? PWColor.textPrimary.opacity(0.06) : .clear))
                }
                .contentShape(RoundedRectangle(cornerRadius: PWRadius.control))
            }
            .buttonStyle(.plain)
            .opacity(isEnabled ? 1 : 0.4)
            .onHover { hovering = $0 }
            .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
        }
    }
}

struct InlineBanner<Actions: View>: View {
    let symbol: String
    let text: Text
    let foreground: Color
    let background: Color
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: PWSpace.s2) {
            Image(systemName: symbol).foregroundStyle(foreground)
            text.font(.system(size: 12)).foregroundStyle(PWColor.textPrimary).lineLimit(2)
            Spacer(minLength: PWSpace.s2)
            actions.controlSize(.small)
        }
        .padding(.horizontal, PWSpace.s3)
        .frame(minHeight: 32)
        .background(background)
    }
}

struct SectionLabel: View {
    let text: String

    var body: some View {
        Text(verbatim: text.prefix(1).uppercased() + text.dropFirst())
            .font(PWFont.sectionHeader)
            .foregroundStyle(PWColor.textTertiary)
    }
}

struct IconButton: View {
    let symbol: String
    let label: String
    var color: Color = PWColor.textSecondary
    var role: ButtonRole?
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(label)
        .accessibilityLabel(Text(verbatim: label))
    }
}
