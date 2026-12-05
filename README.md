# Claude Share

A small macOS menu bar app (plus a CLI) for people who use the **Claude desktop app's Code tab** with more than one account:

- **Switch accounts in one click.** No logging out and back in, and the login you leave stays valid.
- **See how much quota each account has left.** The menu shows the 5-hour and weekly quota for every account, with reset times, and the menu bar shows the signed-in account's.
- **See every Code session from every account.** Start a chat on one account and continue it on another, for example when one hits its usage limit.

> Unofficial community tool, not affiliated with or supported by Anthropic. It relies on how the desktop app stores data on disk today, which is undocumented and may change with any app update.

## Install

Requires macOS 13+ and the Xcode Command Line Tools (`xcode-select --install`), which provide `python3`.

### Download the app

1. Download `Claude-Share-<version>.zip` from the [latest release](https://github.com/alisabry22/claude-share/releases/latest), unzip it, and move **Claude Share.app** to `/Applications`.
2. The app isn't notarized by Apple. The first time you open it, macOS will block it: go to **System Settings → Privacy & Security** and click **Open Anyway**. Or run:
   ```bash
   xattr -dr com.apple.quarantine "/Applications/Claude Share.app"
   ```
3. Look for the two-people icon in the menu bar. Turn on **Start at Login** and **Sync Automatically** from its menu.

### Build from source

```bash
git clone https://github.com/alisabry22/claude-share && cd claude-share
./install.sh
```

This builds a universal app into `~/Applications`, starts it at login and links the CLI to `~/.local/bin`, and turns on background session sync. `./build-app.sh` only builds `build/Claude Share.app` and a release zip.

## Using it

**Menu bar:**

| Item | What it does |
|---|---|
| Menu bar gauge | The icon has two mini bars showing the signed-in account's quota left (top: 5-hour, bottom: weekly). They're green when plenty is left, orange when it's getting low and red when it's nearly out. |
| Account list | Click an account to switch. Claude quits and reopens signed in to it. |
| Add Another Account… | Saves the current login, then reopens Claude signed out so you can sign in with another account. The old login is saved locally, not logged out. |
| Rename… | Give the signed-in account a friendly name. |
| Quota lines | 5-hour and weekly quota left per account and organization, refreshed every 2 minutes. |
| Sync Sessions Now / Sync Automatically | Share Code sessions across all accounts. |

**CLI:**

```bash
claude-share accounts            # saved accounts (* = signed in)
claude-share use <name|uuid>     # switch (restarts Claude)
claude-share add-account         # sign out locally to add another account
claude-share rename <acct> <name>
claude-share forget <acct>       # delete a saved login
claude-share status              # session counts per account/org
claude-share sync [--dry-run]    # share sessions now
claude-share install|uninstall   # background sync on/off
claude-share quotas [--refresh]  # 5-hour / weekly quota left per account
```

## How it works

**Sessions.** Transcripts live in `~/.claude/projects/` and are already shared by every account. The desktop app only *lists* sessions from
`~/Library/Application Support/Claude/claude-code-sessions/<account>/<org>/local_*.json`, so each account sees only its own list. `claude-share sync` copies each session record into every account/org folder:
- If the same session changed in two places, the newest copy wins.
- Deleting a session in one account deletes it everywhere.
- A newly added account never deletes anything.

**Accounts.** The desktop login is the app's `Cookies` database plus three keys in its `config.json` (`oauth:tokenCache`, `oauth:tokenCacheV2`, `lastKnownAccountUuid`). Switching quits Claude, saves the current login into `~/.claude-share/profiles/<account>/`, restores the target's, syncs sessions and reopens Claude. All other app settings are left as they are.

**Quotas.** Usage comes from [`claude-swap`](https://pypi.org/project/claude-swap/) (`claude-swap list --json`), which keeps a terminal login per account and fetches usage itself. Claude Share matches those accounts to desktop accounts by organization. Any account you haven't added to `claude-swap` (`cswap add`) shows "quota unknown". Claude Share never reads the desktop app's encrypted tokens.

**Terminal CLI.** `claude --resume` already sees every session. To switch the terminal's login as well, use a CLI switcher such as `claude-swap`. If you used an older `claude-swap` that saved desktop logins in `~/.claude-swap-backup/desktop/`, those logins are imported automatically.

## Safety

- The first sync backs up all session records to `~/.claude-share/backups/` (the last 10 are kept). The log is at `~/.claude-share/sync.log`.
- Saved logins stay on your Mac in `~/.claude-share/profiles/` (folder mode `0700`). The tokens stay encrypted with the desktop app's own Keychain key, and nothing is sent anywhere.
- If Claude doesn't quit within 30s (for example, a dialog is open), the switch is cancelled and nothing changes.
- A saved login can expire if you don't use it for a long time. Claude will then ask you to sign in, and the new login is saved the next time you switch.
- When you continue a session on another account, that account's connectors (MCP servers) apply.

## Uninstall

```bash
claude-share uninstall
launchctl bootout gui/$(id -u) ~/Library/LaunchAgents/com.claude-share.app.plist
rm ~/Library/LaunchAgents/com.claude-share.app.plist ~/.local/bin/claude-share
rm -rf ~/Applications/"Claude Share.app" ~/.claude-share   # also deletes saved logins and backups
```

## License

MIT

## Development

```bash
/usr/bin/python3 -m unittest discover tests   # unit tests (the app runs the system Python)
./build-app.sh                                  # universal app + release zip in build/
```
