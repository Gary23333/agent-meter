import SwiftUI

/// 账户额度页与消耗页顶部的年终总结入口卡片；可用期外由调用方不再渲染。
struct YearSummaryEntryCard: View {
    @Environment(\.panelTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    private var edge: Color { theme.accent[0] }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: cornerRadius, style: .continuous) }
    private var iconShape: RoundedRectangle { RoundedRectangle(cornerRadius: 8, style: .continuous) }

    private var cornerRadius: CGFloat {
        switch theme {
        case .minimal: return 0
        case .native: return 11
        case .porcelain, .aurora: return 13
        case .titanium: return 12
        case .neon: return 7
        case .prism: return 10
        }
    }

    private var iconForeground: Color {
        switch theme {
        case .minimal: return theme.textColor(.primary, scheme: scheme)
        case .titanium: return Color(red: 0.055, green: 0.08, blue: 0.11)
        case .neon, .prism: return Color(red: 0.025, green: 0.035, blue: 0.06)
        case .native, .porcelain, .aurora: return .white
        }
    }

    var body: some View {
        Button {
            YearSummaryWindow.show()
        } label: {
            HStack(spacing: 10) {
                iconTile
                VStack(alignment: .leading, spacing: 2) {
                    Text(YearSummaryRules.title)
                        .font(theme.font(13, weight: .semibold))
                        .themeForeground(.primary)
                        .lineLimit(1)
                    Text(YearSummaryRules.entrySubtitle)
                        .font(theme.font(10.5))
                        .themeForeground(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                HStack(spacing: 3) {
                    Text(YearSummaryRules.entryAction)
                        .font(theme.font(10.5, weight: .semibold))
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .offset(x: hovering ? 1.5 : 0)
                }
                .foregroundStyle(edge)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(edge.opacity(hovering ? 0.20 : 0.12)))
                .overlay(Capsule().strokeBorder(edge.opacity(hovering ? 0.55 : 0.28), lineWidth: 0.6))
                .fixedSize()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
            .background { cardBackground }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
        .accessibilityLabel("\(YearSummaryRules.title)，\(YearSummaryRules.entrySubtitle)")
        .help("打开\(YearSummaryRules.title)，查看\(YearSummaryRules.entrySubtitle)")
    }

    private var iconTile: some View {
        ZStack {
            if theme == .minimal {
                iconShape.fill(Color.primary.opacity(hovering ? 0.14 : 0.08))
                Image(systemName: "sparkles")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(iconForeground)
            } else {
                iconShape.fill(LinearGradient(colors: theme.accent, startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(iconShape.strokeBorder(Color.white.opacity(theme == .titanium ? 0.24 : 0.20), lineWidth: 0.6))
                Image(systemName: "sparkles")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(iconForeground)
            }
        }
        .frame(width: 30, height: 30)
        .themeGlow(edge.opacity(0.50), radius: 5, y: 1, theme: theme)
    }

    @ViewBuilder private var cardBackground: some View {
        switch theme {
        case .minimal:
            Rectangle()
                .fill(Color.primary.opacity(hovering ? 0.05 : 0))
                .overlay(alignment: .bottom) {
                    Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 0.5)
                }
        case .native:
            shape.fill(Color(nsColor: .controlBackgroundColor))
                .overlay(shape.strokeBorder(hovering ? Color.accentColor.opacity(0.55) : Color(nsColor: .separatorColor).opacity(0.75),
                                            lineWidth: hovering ? 0.8 : 0.5))
                .shadow(color: .black.opacity(scheme == .dark ? 0.20 : 0.045), radius: hovering ? 4 : 2, y: 1)
        case .porcelain:
            shape.fill(LinearGradient(colors: [Color.white.opacity(0.97), Color(red: 0.91, green: 0.93, blue: 0.96).opacity(0.96)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(0.90), edge.opacity(hovering ? 0.45 : 0.20), Color.black.opacity(0.08)],
                                                           startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.8))
                .shadow(color: Color(red: 0.20, green: 0.27, blue: 0.38).opacity(hovering ? 0.18 : 0.13), radius: hovering ? 9 : 7, y: 4)
        case .titanium:
            shape.fill(LinearGradient(colors: hovering
                                      ? [Color(red: 0.16, green: 0.20, blue: 0.25), Color(red: 0.085, green: 0.11, blue: 0.14)]
                                      : [Color(red: 0.135, green: 0.17, blue: 0.21), Color(red: 0.065, green: 0.085, blue: 0.11)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(0.24), edge.opacity(hovering ? 0.55 : 0.28), Color.black.opacity(0.34)],
                                                           startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.8))
                .overlay(alignment: .top) {
                    Capsule().fill(Color.white.opacity(0.10)).frame(height: 1).padding(.horizontal, 20).padding(.top, 3)
                }
                .shadow(color: .black.opacity(0.34), radius: 8, y: 4)
        case .aurora:
            ZStack {
                shape.fill(scheme == .dark ? Color(red: 0.075, green: 0.085, blue: 0.15).opacity(0.90) : Color.white.opacity(0.82))
                shape.fill(.thinMaterial)
                shape.fill(LinearGradient(colors: [edge.opacity(hovering ? 0.16 : 0.09), theme.accent[1].opacity(hovering ? 0.08 : 0.04), .clear],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            .overlay(shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(scheme == .dark ? 0.24 : 0.70), edge.opacity(hovering ? 0.55 : 0.32), Color.primary.opacity(0.08)],
                                                       startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.7))
            .shadow(color: .black.opacity(scheme == .dark ? 0.24 : 0.08), radius: hovering ? 10 : 8, y: 4)
        case .neon, .prism:
            let prism = theme == .prism
            shape.fill(Color(red: 0.025, green: 0.035, blue: 0.075).opacity(0.88))
                .overlay(shape.fill(LinearGradient(colors: [edge.opacity(hovering ? 0.18 : 0.10), .clear, theme.accent[1].opacity(hovering ? 0.12 : 0.06)],
                                                   startPoint: .topLeading, endPoint: .bottomTrailing)))
                .overlay(shape.strokeBorder(prism
                                            ? AnyShapeStyle(Neon.rim.opacity(hovering ? 0.72 : 0.42))
                                            : AnyShapeStyle(edge.opacity(hovering ? 0.85 : 0.50)),
                                            lineWidth: 0.8))
                .overlay {
                    if !prism {
                        CornerBrackets(length: 7).stroke(edge.opacity(hovering ? 0.95 : 0.72), lineWidth: 1.1).padding(-1)
                    }
                }
                .shadow(color: .black.opacity(0.34), radius: 8, y: 4)
                .shadow(color: edge.opacity(hovering ? 0.28 : 0.12), radius: 5)
        }
    }
}
