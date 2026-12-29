import SSHRuntime
import SwiftUI

/// Where a connection stands that Kitbag keeps in the background, for tunnels or the overview.
enum ServerLink: Equatable {
    case connecting
    case open
    /// It was lost and is tried again by itself.
    case waiting(String)
    case needsSignIn(CloudflareSignIn)
    /// A key that asks before each use, by name.
    case needsApproval(String)
    case needsVault
    case failed(String)

    /// Only the user can go on.
    var needsUser: Bool { switch self { case .connecting, .open, .waiting: false; default: true } }

    /// Thrown while connecting when it takes the user to go on.
    struct Pause: Error { let state: ServerLink }

    /// What is wrong, in words.
    func text(afterUnlock: String) -> String? {
        switch self {
        case .connecting, .open: nil
        case .waiting(let reason): "No connection. Kitbag keeps trying. \(reason)"
        case .needsSignIn(let place): "Cloudflare wants you to sign in to \(place.hostname)."
        case .needsApproval(let key): "The key “\(key)” asks before each use."
        case .needsVault: "The key is in the vault. \(afterUnlock)"
        case .failed(let reason): reason
        }
    }
}

/// What the user can do about it.
struct ServerLinkButton: View {
    let model: AppModel
    let state: ServerLink
    /// Connects now, with the user there to answer.
    let open: () -> Void

    var body: some View {
        switch state {
        case .connecting, .open: EmptyView()
        case .waiting: Button("Try Now", action: open).glassButton()
        case .needsSignIn(let place): Button(model.isSigningIn ? "Waiting for the Browser…" : "Sign In…") { model.signIn(to: place, then: open) }.glassButton().disabled(model.isSigningIn)
        case .needsApproval: Button("Allow…", action: open).glassButton()
        case .needsVault: Button("Unlock the Vault…") { model.page = .vault }.glassButton()
        case .failed: Button("Try Again", action: open).glassButton()
        }
    }
}
