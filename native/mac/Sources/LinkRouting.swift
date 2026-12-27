#if CEF_COMPARISON
import AppKit

// Let Launch Services honour the user’s browser and tab preferences. A failed
// handoff must never turn Retry into a reload of the originating document.
@MainActor @discardableResult
func openLinkInBrowser(_ raw: String) -> Bool {
  if let url = URL(string: raw), NSWorkspace.shared.open(url) { return true }
  DispatchQueue.main.async {
    let alert = NSAlert()
    alert.messageText = "macOS couldn’t open this link"
    alert.informativeText = "Try again or copy the link to open it yourself."
    alert.addButton(withTitle: "Retry")
    alert.addButton(withTitle: "Copy Link")
    alert.addButton(withTitle: "Cancel")
    switch alert.runModal() {
    case .alertFirstButtonReturn: openLinkInBrowser(raw)
    case .alertSecondButtonReturn:
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(raw, forType: .string)
    default: break
    }
  }
  return false
}

@MainActor private final class AccountPicker: NSPopUpButton {
  weak var confirm: NSButton?
  @objc func changed() { confirm?.isEnabled = indexOfSelectedItem > 0 }
}

extension Lab {
  // A link must not silently overwrite a live draft in the destination.
  func navigateSafely(_ url: String, to target: BrowserConnection) {
    Task {
      let pane = sessions[target.id]
      do {
        try await BrowserPane.checkUnload([pane].compactMap { $0 })
        guard sessions[target.id] === pane, profile.state.connections.contains(target) else {
          throw LabError("The connection changed before the link could open.")
        }
        openService(target.id)
        guard profile.selected?.id == target.id, let destination = sessions[target.id] else {
          throw LabError("The connection could not open.")
        }
        destination.wake()
        destination.navigate(url)
      } catch {
        openLinkInBrowser(url)
      }
    }
  }

  func openTeamsInvite(_ raw: String, from source: BrowserConnection, in window: NSWindow?) {
    do {
      let accounts = try profile.core.teamsCallAccounts(source: source.id)
      chooseLinkAccount(accounts, raw: raw, window: window, provider: "Teams", action: "Open Call") { account in
        do {
          let pane = try self.session(for: account)
          self.lifecycle.wakeInBackground(pane)
          pane.openTeamsInvite(raw)
        } catch { self.problem = error.localizedDescription }
      }
    } catch { problem = error.localizedDescription }
  }

  func chooseLinkAccount(_ accounts: [BrowserConnection], raw: String, window: NSWindow?,
    provider: String, action: String, selected: @escaping (BrowserConnection) -> Void) {
    func open(_ account: BrowserConnection) {
      guard profile.state.connections.contains(where: { $0.id == account.id && $0.storeId == account.storeId })
      else { return }
      selected(account)
    }
    guard let first = accounts.first else {
      openLinkInBrowser(raw)
      return
    }
    if accounts.count == 1 { open(first); return }
    guard let window, window.attachedSheet == nil else {
      problem = "Finish the current dialog and choose the account again."
      return
    }
    let alert = NSAlert()
    alert.messageText = "Choose a " + provider + " account"
    let picker = AccountPicker(frame: NSRect(x: 0, y: 0, width: 270, height: 26))
    picker.addItem(withTitle: "Choose an account…")
    for account in accounts {
      // AppKit's addItem(withTitle:) merges duplicates. Keep identically named accounts selectable.
      picker.menu?.addItem(NSMenuItem(title: account.name + " · " + account.accountLabel, action: nil, keyEquivalent: ""))
    }
    picker.selectItem(at: 0)
    picker.setAccessibilityLabel(provider + " account")
    alert.accessoryView = picker
    picker.confirm = alert.addButton(withTitle: action)
    picker.target = picker
    picker.action = #selector(AccountPicker.changed)
    picker.changed()
    alert.addButton(withTitle: "Cancel")
    alert.beginSheetModal(for: window) { answer in
      if answer == .alertFirstButtonReturn, accounts.indices.contains(picker.indexOfSelectedItem - 1) {
        open(accounts[picker.indexOfSelectedItem - 1])
      }
    }
  }
}
#endif
