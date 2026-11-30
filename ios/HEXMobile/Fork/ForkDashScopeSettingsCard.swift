import SwiftUI

/// The fork's Qwen (DashScope) provider on Hex's main screen, after the Dropline card: opens
/// its settings page.
struct ForkDashScopeSettingsCard: View {
    @State private var hasKey = false
    @State private var isSelected = false

    var body: some View {
        SettingsCard {
            NavigationLink {
                ForkDashScopePage()
            } label: {
                HStack(spacing: 12) {
                    Text(verbatim: ForkDashScopeSettings.providerName)
                        .font(.system(size: 15, weight: .regular))
                        .foregroundStyle(HexTheme.textBase)
                    Spacer(minLength: 8)
                    Text(verbatim: status)
                        .font(.system(size: 15, weight: .regular))
                        .foregroundStyle(HexTheme.textMuted)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(HexTheme.textMuted)
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 50)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("qwen-card")
        }
        .onAppear(perform: reload)
        .task {
            for await _ in NotificationCenter.default.notifications(named: UserDefaults.didChangeNotification) {
                reload()
            }
        }
    }

    private var status: String {
        guard hasKey else { return "新增" }
        return isSelected ? "使用中" : "已關閉"
    }

    private func reload() {
        hasKey = ForkDashScopeKeychain().apiKey() != nil
        isSelected = ForkDashScopeSettings().isSelected
    }
}
