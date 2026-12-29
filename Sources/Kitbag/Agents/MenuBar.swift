import SwiftUI

/// Shows at a glance whether the vault is open.
struct MenuBarIcon: View {
    let vault: VaultModel

    var body: some View {
        let isOpen = vault.phase == .unlocked
        Image(systemName: isOpen ? "lock.open" : "lock").accessibilityLabel(isOpen ? "Kitbag, vault unlocked" : "Kitbag, vault locked")
    }
}

struct MenuBarMenu: View {
    let model: AppModel

    var body: some View {
        if model.vault.phase == .unlocked {
            Button("Lock the Vault") { model.vault.leaveDraft(orShow: { open(.secrets) }) { model.vault.leaveLogin(orShow: { open(.logins) }) { Task { await model.vault.lock() } } } }
        } else {
            Button("Unlock the Vault…") { open(.vault) }
        }
        Divider()
        Button("Open Kitbag") { model.openWindow() }
        Button("Terminal") { model.quickTerminal.show() }
        Button("Calculator") { model.quickCalculator.show() }
        Button("Agents…") { open(.agents) }
        Button(tunnels) { model.tunnels.tab = .forwards; open(.tunnels) }
        Divider()
        Button("Quit Kitbag") { NSApp.terminate(nil) }
    }

    private var tunnels: String {
        let tunnels = model.tunnels
        if tunnels.needsUser { return "Tunnels: One Needs You…" }
        return tunnels.openCount == 0 ? "Tunnels…" : "Tunnels (\(tunnels.openCount) Open)…"
    }

    private func open(_ page: SidebarPage) {
        model.openWindow()
        model.page = page
    }
}
