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

/// Usage per desktop account, from `claude-share quotas --json`: readings recorded from
/// Claude Code's status line, plus claude-swap when it is installed.
struct QuotaSummary: Decodable {
    struct Window: Decodable {
        let leftPct: Double
        let resetsAt: Double?
        let hasReset: Bool
    }

    struct Entry: Decodable {
        let organizationUuid: String
        let organization: String?
        let plan: String?
        let source: String
        let readAt: Double?
        let fiveHour: Window?
        let sevenDay: Window?
    }

    let accounts: [String: [Entry]]
    let error: String?
    let trackingEnabled: Bool
    let swapInstalled: Bool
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

    /// Cached quotas; `refresh` fetches fresh numbers first (slow, network).
    static func loadQuotas(refresh: Bool) -> QuotaSummary? {
        let result = run(["quotas", "--json"] + (refresh ? ["--refresh"] : []))
        guard result.succeeded, let jsonLine = result.output.split(separator: "\n").last else { return nil }
        return try? JSONDecoder().decode(QuotaSummary.self, from: Data(jsonLine.utf8))
    }
}

final class MenuController: NSObject, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private var isBusy = false
    private var quotas: QuotaSummary?
    private var quotaTimer: Timer?
    private static let quotaRefreshSeconds: TimeInterval = 120
    private static let symbolName = "person.2.circle"
    private let loginItem = LoginItem(label: "com.claude-share.app")

    override init() {
        super.init()
        updateStatusGauge()
        menu.delegate = self
        statusItem.menu = menu
        quotas = ClaudeShareScript.loadQuotas(refresh: false)
        refreshQuotas()
        quotaTimer = Timer.scheduledTimer(withTimeInterval: Self.quotaRefreshSeconds, repeats: true) { [weak self] _ in
            self?.refreshQuotas()
        }
    }

    private func refreshQuotas() {
        DispatchQueue.global(qos: .utility).async {
            let fresh = ClaudeShareScript.loadQuotas(refresh: true)
            DispatchQueue.main.async {
                if let fresh { self.quotas = fresh }
                self.updateStatusGauge()
            }
        }
    }

    /// Menu bar icon plus two mini bars: the signed-in account's 5-hour (top) and weekly (bottom) quota left.
    private func updateStatusGauge() {
        var leftFractions: [Double] = []
        if case .success(let summary) = ClaudeShareScript.loadSummary(),
           let activeUuid = summary.activeUuid,
           let entry = quotas?.accounts[activeUuid]?.first(where: { $0.fiveHour != nil || $0.sevenDay != nil }) {
            leftFractions = [entry.fiveHour, entry.sevenDay].compactMap { $0.map { $0.leftPct / 100 } }
        }
        statusItem.button?.image = StatusGauge.image(
            symbolName: Self.symbolName, accessibilityDescription: "Claude Share", leftFractions: leftFractions
        )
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
        menu.addItem(disabledItem("Claude accounts"))
        for account in summary.accounts {
            let entries = quotas?.accounts[account.uuid] ?? []
            let plan = entries.first?.plan.map { "  ·  \($0)" } ?? ""
            let item = actionItem(account.label + plan, #selector(switchAccount(_:)))
            item.state = account.active ? .on : .off
            item.representedObject = account
            item.toolTip = account.active ? "Signed in" : "Switch Claude to this account"
            menu.addItem(item)
            addQuotaRows(entries, isActive: account.active)
        }
        if summary.activeUuid == nil {
            menu.addItem(indentedItem("Signed out — sign in inside Claude"))
        }
        if let error = quotas?.error {
            menu.addItem(indentedItem("claude-swap: \(error.prefix(70))"))
        }

        menu.addItem(.separator())
        menu.addItem(actionItem("Add Another Account…", #selector(addAccount)))
        if let active = summary.accounts.first(where: { $0.active }) {
            let rename = actionItem("Rename “\(active.label)”…", #selector(renameAccount(_:)))
            rename.representedObject = active
            menu.addItem(rename)
        }

        menu.addItem(.separator())
        menu.addItem(disabledItem("\(summary.sharedSessions) Code sessions shared · synced \(lastSyncText(summary.lastSync))"))
        menu.addItem(actionItem("Sync Sessions Now", #selector(syncNow), key: "s"))
        let backgroundSync = actionItem("Sync Automatically", #selector(toggleBackgroundSync(_:)))
        backgroundSync.state = summary.backgroundSync ? .on : .off
        backgroundSync.representedObject = summary.backgroundSync
        menu.addItem(backgroundSync)

        menu.addItem(.separator())
        let tracking = actionItem("Track Usage from Claude Code", #selector(toggleUsageTracking(_:)))
        tracking.state = (quotas?.trackingEnabled ?? false) ? .on : .off
        tracking.toolTip = "Adds a Claude Code status line that records your 5-hour and weekly limits after each reply."
        menu.addItem(tracking)
        menu.addItem(actionItem("Refresh Quotas", #selector(refreshQuotasNow), key: "r"))
        let startAtLogin = actionItem("Start at Login", #selector(toggleStartAtLogin(_:)))
        startAtLogin.state = loginItem.isEnabled ? .on : .off
        menu.addItem(startAtLogin)
        menu.addItem(actionItem("Open Sync Log", #selector(openLog)))
    }

    private func addQuotaRows(_ entries: [QuotaSummary.Entry], isActive: Bool) {
        guard !entries.isEmpty else {
            let hint = (quotas?.trackingEnabled ?? false)
                ? "No usage yet — appears after a Claude Code reply"
                : "No usage yet — turn on Track Usage below"
            menu.addItem(indentedItem(hint))
            return
        }
        for entry in entries {
            if entries.count > 1 {
                menu.addItem(indentedItem(entry.organization ?? "Organization \(entry.organizationUuid.prefix(8))"))
            }
            menu.addItem(quotaBar(title: "5-hour", window: entry.fiveHour))
            menu.addItem(quotaBar(title: "Weekly", window: entry.sevenDay))
            if !isActive, let readAt = entry.readAt {
                menu.addItem(indentedItem("as of \(lastSyncText(readAt))"))
            }
        }
    }

    private func quotaBar(title: String, window: QuotaSummary.Window?) -> NSMenuItem {
        guard let window else {
            return QuotaBarView.menuItem(title: title, leftFraction: nil, detail: "no data")
        }
        let detail = QuotaText.detail(leftPct: window.leftPct, resetsAt: window.resetsAt, hasReset: window.hasReset)
        return QuotaBarView.menuItem(title: title, leftFraction: window.leftPct / 100, detail: detail)
    }

    // MARK: - Actions

    @objc private func refreshQuotasNow() {
        refreshQuotas()
    }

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

    @objc private func toggleUsageTracking(_ sender: NSMenuItem) {
        let turningOn = sender.state != .on
        if turningOn {
            guard confirm(
                title: "Track usage from Claude Code?",
                message: "Claude Share will add a status line to ~/.claude/settings.json. Claude Code runs it after each reply and passes your 5-hour and weekly limits, which Claude Share saves per account. If you already have a status line, it keeps showing exactly as before. Turn this off any time to restore your settings."
            ) else { return }
        }
        runInBackground(["track-usage"] + (turningOn ? [] : ["--off"]), successMessage: nil)
    }

    @objc private func toggleStartAtLogin(_ sender: NSMenuItem) {
        do {
            try loginItem.setEnabled(sender.state != .on)
        } catch {
            showAlert(title: "Could not change Start at Login", message: error.localizedDescription)
        }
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
                self.refreshQuotas()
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

    private func indentedItem(_ title: String, level: Int = 1) -> NSMenuItem {
        let item = disabledItem(title)
        item.indentationLevel = level
        return item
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
