# Drive Backup — Omarchy Shell Plugin

A minimal, native Omarchy 4.6+ bar widget and popup panel for monitoring and controlling 


[`omarchy-drive-backup`](https://omarchy.org) (`rclone bisync` two-way Google Drive sync).
<img width="407" height="578" alt="Preview" src="https://github.com/user-attachments/assets/422929ea-8f9a-4e07-aa45-42672b068cfa" />


## Features

- **Status icon in the bar**:
  - **Normal** (`󰅠`): Last backup succeeded and no stale locks exist.
  - **Accent pulse** (`󰘿`): Backup is currently running.
  - **Urgent red** (`󰧠`): Last run failed or stale `.lck` files exist in `~/.cache/rclone/bisync/`.
- **Compact popup panel**:
  - Per-folder status parsed from the latest log in `~/.local/state/omarchy-drive-backup/logs/` (`Documents`, `Pictures`, `Music`, `Videos`, `Downloads`, `Projects`, `Work`) with short failure hints.
  - Last run timestamp and next scheduled `omarchy-drive-backup.timer` run.
  - Quick actions:
    - **Backup Now** (`omarchy-drive-backup`)
    - **Force Backup** (`omarchy-drive-backup --force`, with two-step click confirmation)
    - **Clean Locks** (enabled and highlighted only when stale `.lck` files exist; safely removes `~/.cache/rclone/bisync/*.lck` when idle)
    - **Open Log** (opens the newest log in Ghostty with `tail -f` while running or `less +G` when idle)
    - **Edit Filters** (opens `~/.local/share/omarchy-drive-backup/filters.txt` via `omarchy-launch-editor`)
- **Lightweight & safe**:
  - Polls every `30s` when idle and `3s` while running (configurable in bar widget settings).
  - Never reads or prints `rclone.conf` or OAuth credentials.
  - Pure `Text.PlainText` rendering and argv-only process execution.

## Requirements

- Omarchy 4.6+
- `omarchy-drive-backup` script and `omarchy-drive-backup.timer` systemd user unit
- Python 3 (stdlib only)
- Ghostty (for **Open Log**)

## Install

```bash
omarchy plugin add <your-repo-url> --enable
omarchy restart shell
```

Or install manually from this folder:

```bash
cp -r . ~/.config/omarchy/plugins/local.drive-backup
omarchy plugin validate ~/.config/omarchy/plugins/local.drive-backup
omarchy plugin enable local.drive-backup
omarchy restart shell
```

## Keyboard Shortcuts (when panel is open)

- `Esc` — Close panel
- `Tab` — Switch to adjacent bar panel
- `r` — Refresh status
- `b` — Start Backup Now
- `l` — Open latest log
- `e` — Edit filters

## Settings

Configured per widget in `~/.config/omarchy/shell.json` or via `omarchy bar set`:

- `idleIntervalSec` (default `30`, range `5–600`) — Refresh interval while idle.
- `activeIntervalSec` (default `3`, range `1–30`) — Refresh interval while a backup is running.

## Publishing Checklist

Before uploading to GitHub / the Omarchy Plugin Directory:

1. Update `"id"` (e.g., `"yourname.drive-backup"`), `"author"`, `"homepage"`, and `"repository"` in `manifest.json` (and update `moduleName` / `ipcTarget` in `Panel.qml` to match `"id"`).
2. Add a `preview.png` screenshot of the open panel.
3. Run `omarchy plugin validate .` to confirm schema compliance.
