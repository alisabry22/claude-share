// Claude Share: a menu bar front end for the bundled `claude-share` script.
// All account and session logic lives in the script; this file only shows it.

import AppKit

struct AccountsSummary: Decodable {
    struct Account: Decodable {
        let uuid: String
        let label: String
        let active: Bool
    }

    let activeUuid: String?
    let claudeRunning: Bool
    let accounts: [Account]
    let sharedSessions: Int
    let backgroundSync: Bool
    let lastSync: Double?
}

struct ScriptResult {
    let succeeded: Bool
    let output: String
}

enum ClaudeShareScript {
    static var scriptPath: String {
        Bundle.main.path(forResource: "claude-share", ofType: nil) ?? ""
    }

    static func run(_ arguments: [String]) -> ScriptResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [scriptPath] + arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            return ScriptResult(succeeded: false, output: error.localizedDescription)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ScriptResult(succeeded: process.terminationStatus == 0, output: output)
    }

    static func loadSummary() -> Result<AccountsSummary, Error> {
        let result = run(["accounts", "--json"])
        guard result.succeeded else {
            return .failure(NSError(domain: "ClaudeShare", code: 1, userInfo: [NSLocalizedDescriptionKey: result.output]))
        }
        let jsonLine = result.output.split(separator: "\n").last.map(String.init) ?? ""
        return Result { try JSONDecoder().decode(AccountsSummary.self, from: Data(jsonLine.utf8)) }
    }
}

final class MenuController: NSObject, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private var isBusy = false

    override init() {
        super.init()
        statusItem.button?.image = NSImage(systemSymbolName: "person.2.circle", accessibilityDescription: "Claude Share")
        menu.delegate = self
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if isBusy {
            menu.addItem(disabledItem("Working…"))
            return
        }
        switch ClaudeShareScript.loadSummary() {
        case .success(let summary):
            buildMenu(for: summary)
        case .failure(let error):
            menu.addItem(disabledItem("Could not read accounts"))
            menu.addItem(disabledItem(String(error.localizedDescription.prefix(120))))
        }
        menu.addItem(.separator())
        menu.addItem(actionItem("Quit Claude Share", #selector(quitApp), key: "q"))
    }

    // MARK: - Menu sections

    private func buildMenu(for summary: AccountsSummary) {
        menu.addItem(disabledItem("Claude desktop account"))
        for account in summary.accounts {
            let item = actionItem(account.label, #selector(switchAccount(_:)))
            item.state = account.active ? .on : .off
            item.representedObject = account
            item.toolTip = account.uuid
            menu.addItem(item)
        }
        if summary.activeUuid == nil {
            menu.addItem(disabledItem("Signed out — sign in inside Claude"))
        }
        menu.addItem(actionItem("Add Another Account…", #selector(addAccount)))
        if let active = summary.accounts.first(where: { $0.active }) {
            let rename = actionItem("Rename “\(active.label)”…", #selector(renameAccount(_:)))
            rename.representedObject = active
            menu.addItem(rename)
        }

        menu.addItem(.separator())
        menu.addItem(disabledItem("\(summary.sharedSessions) Code sessions shared across accounts"))
        menu.addItem(disabledItem("Last sync: \(lastSyncText(summary.lastSync))"))
        menu.addItem(actionItem("Sync Sessions Now", #selector(syncNow), key: "s"))
        let backgroundSync = actionItem("Sync Automatically", #selector(toggleBackgroundSync(_:)))
        backgroundSync.state = summary.backgroundSync ? .on : .off
        backgroundSync.representedObject = summary.backgroundSync
        menu.addItem(backgroundSync)
        menu.addItem(actionItem("Open Sync Log", #selector(openLog)))
    }

    // MARK: - Actions

    @objc private func switchAccount(_ sender: NSMenuItem) {
        guard let account = sender.representedObject as? AccountsSummary.Account, !account.active else { return }
        guard confirm(
            title: "Switch to “\(account.label)”?",
            message: "Claude will quit and reopen signed in to this account. A reply that is still running will stop; your chats stay available."
        ) else { return }
        runInBackground(["use", account.uuid], successMessage: nil)
    }

    @objc private func addAccount() {
        guard confirm(
            title: "Add another account?",
            message: "Claude will quit and reopen signed out. Your current login is saved first (not logged out), so you can switch back any time. Sign in with the other account, then pick it from this menu later."
        ) else { return }
        runInBackground(["add-account"], successMessage: nil)
    }

    @objc private func renameAccount(_ sender: NSMenuItem) {
        guard let account = sender.representedObject as? AccountsSummary.Account else { return }
        let alert = NSAlert()
        alert.messageText = "Rename account"
        alert.informativeText = account.uuid
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = account.label
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let newLabel = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard !newLabel.isEmpty else { return }
        runInBackground(["rename", account.uuid, newLabel], successMessage: nil)
    }

    @objc private func syncNow() {
        runInBackground(["sync"], successMessage: "Sessions synced. Restart Claude or switch accounts to see newly added chats.")
    }

    @objc private func toggleBackgroundSync(_ sender: NSMenuItem) {
        let isInstalled = sender.representedObject as? Bool ?? false
        runInBackground([isInstalled ? "uninstall" : "install"], successMessage: nil)
    }

    @objc private func openLog() {
        let logURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude-share/sync.log")
        if FileManager.default.fileExists(atPath: logURL.path) {
            NSWorkspace.shared.open(logURL)
        } else {
            showAlert(title: "No log yet", message: "Nothing has been synced yet.")
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    // MARK: - Helpers

    private func runInBackground(_ arguments: [String], successMessage: String?) {
        isBusy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = ClaudeShareScript.run(arguments)
            DispatchQueue.main.async {
                self.isBusy = false
                if !result.succeeded {
                    self.showAlert(title: "Claude Share failed", message: result.output)
                } else if let successMessage {
                    self.showAlert(title: "Done", message: successMessage)
                }
            }
        }
    }

    private func lastSyncText(_ timestamp: Double?) -> String {
        guard let timestamp else { return "never" }
        let formatter = RelativeDateTimeFormatter()
        return formatter.localizedString(for: Date(timeIntervalSince1970: timestamp), relativeTo: Date())
    }

    private func confirm(title: String, message: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func showAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    private func disabledItem(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func actionItem(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let controller = MenuController()
app.run()
