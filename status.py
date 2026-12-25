#!/usr/bin/env python3
"""Lightweight status reader and stale lock cleaner for omarchy-drive-backup.

Reads only:
  - ~/.local/state/omarchy-drive-backup/lock (non-blocking flock probe)
  - ~/.local/state/omarchy-drive-backup/last-result
  - ~/.local/state/omarchy-drive-backup/logs/*.log (newest log only)
  - ~/.cache/rclone/bisync/*.lck (filenames only; never reads rclone.conf)
  - systemd user timer/service state for omarchy-drive-backup

Never reads or prints rclone.conf or OAuth tokens.
"""

import datetime
import fcntl
import json
import os
from pathlib import Path
import re
import subprocess
import sys

FOLDERS = [
    "Documents",
    "Pictures",
    "Music",
    "Videos",
    "Downloads",
    "Projects",
    "Work",
]

HOME = Path.home()
STATE_DIR = HOME / ".local" / "state" / "omarchy-drive-backup"
DATA_DIR = HOME / ".local" / "share" / "omarchy-drive-backup"
LOGS_DIR = STATE_DIR / "logs"
LOCK_FILE = STATE_DIR / "lock"
LAST_RESULT_FILE = STATE_DIR / "last-result"
FILTERS_FILE = DATA_DIR / "filters.txt"
BISYNC_CACHE_DIR = HOME / ".cache" / "rclone" / "bisync"

TIMER_UNIT = "omarchy-drive-backup.timer"
SERVICE_UNIT = "omarchy-drive-backup.service"

LOG_LINE_RE = re.compile(r"^(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}) (.*)$")
FOLDER_RESULT_RE = re.compile(r"^([A-Za-z0-9._-]+): (OK|FAILED|first sync / resync)\b")
SYNCHING_RE = re.compile(r'Synching Path1 "[^"]*/([^"/]+)/?"')
RESULT_STAMP_RE = re.compile(r"^(OK|FAILED)\s+(\d{4}-\d{2}-\d{2}_\d{4})(.*)$")


def is_flock_held() -> bool:
    """Return True if omarchy-drive-backup currently holds its flock."""
    if not LOCK_FILE.exists() or LOCK_FILE.is_symlink():
        return False
    try:
        with open(LOCK_FILE, "rb") as handle:
            try:
                fcntl.flock(handle.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                return True
            else:
                fcntl.flock(handle.fileno(), fcntl.LOCK_UN)
                return False
    except OSError:
        return False


def systemctl_show(unit: str, props: list[str]) -> dict[str, str]:
    """Query selected systemd user unit properties."""
    cmd = [
        "systemctl",
        "--user",
        "show",
        unit,
        "--no-pager",
        f"--property={','.join(props)}",
    ]
    try:
        proc = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            timeout=2.0,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return {}
    if proc.returncode != 0:
        return {}
    out: dict[str, str] = {}
    for line in proc.stdout.splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            out[k.strip()] = v.strip()
    return out


def is_rclone_pid_alive(pid: int) -> bool:
    """Return True if pid is alive and its cmdline belongs to rclone."""
    if pid <= 1:
        return False
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    except OSError:
        return False
    try:
        cmdline = Path(f"/proc/{pid}/cmdline").read_bytes()
        return b"rclone" in cmdline
    except OSError:
        return False


def find_running_bisync_folders() -> set[str]:
    """Detect any live manual or scripted `rclone bisync` targeting our folders."""
    active: set[str] = set()
    proc_root = Path("/proc")
    try:
        with os.scandir(proc_root) as entries:
            for entry in entries:
                if not entry.name.isdigit():
                    continue
                try:
                    raw = Path(entry.path, "cmdline").read_bytes()
                except OSError:
                    continue
                if b"rclone" not in raw or b"bisync" not in raw:
                    continue
                text = raw.decode("utf-8", errors="ignore").replace("\x00", " ")
                for folder in FOLDERS:
                    if f"Omarchy-Backup/{folder}" in text or f"/{folder}/" in text:
                        active.add(folder)
    except OSError:
        return set()
    return active


def is_backup_running() -> tuple[bool, set[str]]:
    active_bisync = find_running_bisync_folders()
    if active_bisync:
        return True, active_bisync
    if is_flock_held():
        return True, set()
    svc = systemctl_show(SERVICE_UNIT, ["ActiveState"])
    return svc.get("ActiveState") in ("activating", "active"), set()


def lock_file_is_live(path: Path) -> bool:
    """Return True if a bisync .lck file belongs to a still-running rclone PID."""
    try:
        data = json.loads(path.read_text(encoding="utf-8", errors="replace")[:4096])
        pid = int(str(data.get("PID", "")).strip())
        return is_rclone_pid_alive(pid)
    except (OSError, ValueError, TypeError, json.JSONDecodeError):
        return False


def scan_bisync_locks() -> tuple[list[str], set[str], int]:
    """Return (stale_lock_names, stale_locked_folders, total_lock_count)."""
    if not BISYNC_CACHE_DIR.is_dir():
        return [], set(), 0
    stale_names: list[str] = []
    stale_folders: set[str] = set()
    total_count = 0
    try:
        with os.scandir(BISYNC_CACHE_DIR) as entries:
            for entry in entries:
                if not entry.name.endswith(".lck"):
                    continue
                if entry.is_symlink() or not entry.is_file(follow_symlinks=False):
                    continue
                total_count += 1
                if lock_file_is_live(Path(entry.path)):
                    continue
                stale_names.append(entry.name)
                for folder in FOLDERS:
                    if (
                        entry.name.endswith(f"_{folder}.lck")
                        or f"_{folder}.." in entry.name
                    ):
                        stale_folders.add(folder)
    except OSError:
        return [], set(), 0
    stale_names.sort()
    return stale_names, stale_folders, total_count


def clean_locks() -> dict:
    """Safely remove only stale ~/.cache/rclone/bisync/*.lck files."""
    if is_flock_held():
        return {
            "ok": False,
            "removed": 0,
            "error": "Backup is currently running",
        }
    if not BISYNC_CACHE_DIR.is_dir():
        return {"ok": True, "removed": 0, "error": ""}

    removed = 0
    skipped_live = 0
    errors: list[str] = []
    try:
        with os.scandir(BISYNC_CACHE_DIR) as entries:
            for entry in entries:
                if not entry.name.endswith(".lck"):
                    continue
                if entry.is_symlink() or not entry.is_file(follow_symlinks=False):
                    continue
                if lock_file_is_live(Path(entry.path)):
                    skipped_live += 1
                    continue
                try:
                    os.unlink(entry.path)
                    removed += 1
                except OSError as exc:
                    errors.append(f"{entry.name}: {exc.strerror or exc}")
    except OSError as exc:
        return {
            "ok": False,
            "removed": removed,
            "error": exc.strerror or str(exc),
        }

    return {
        "ok": len(errors) == 0,
        "removed": removed,
        "skippedLive": skipped_live,
        "error": "; ".join(errors[:2]),
    }


def find_newest_log() -> tuple[Path | None, float | None]:
    """Return (path, mtime) of the newest .log file in LOGS_DIR."""
    if not LOGS_DIR.is_dir():
        return None, None
    best_path: Path | None = None
    best_key: tuple[float, str] | None = None
    try:
        with os.scandir(LOGS_DIR) as entries:
            for entry in entries:
                if not entry.name.endswith(".log"):
                    continue
                if entry.is_symlink() or not entry.is_file(follow_symlinks=False):
                    continue
                try:
                    mtime = entry.stat(follow_symlinks=False).st_mtime
                except OSError:
                    continue
                key = (mtime, entry.name)
                if best_key is None or key > best_key:
                    best_key = key
                    best_path = Path(entry.path)
    except OSError:
        return None, None
    return best_path, (best_key[0] if best_key else None)


def classify_error_hint(lines: list[str]) -> str:
    """Map recent rclone error lines to a safe, concise plain-text hint."""
    blob = "\n".join(lines).lower()
    if "prior lock file found" in blob:
        return "Stale lock file"
    if "cannot find prior path1 or path2 listings" in blob:
        return "Missing prior listings"
    if "empty prior path1 listing" in blob or "empty prior path2 listing" in blob:
        return "Empty prior listing"
    if "too many deletes" in blob or "max-delete" in blob:
        return "Too many deletes (use Force)"
    if "quota" in blob or "rate limit" in blob or "429" in blob:
        return "Drive rate limit"
    if "unreachable" in blob or "no such host" in blob or "connection" in blob:
        return "Network unreachable"
    if "bisync aborted" in blob or "failed to bisync" in blob:
        return "Bisync aborted"
    return "See log for details"


def parse_latest_log(
    log_path: Path | None,
    running: bool,
    locked_folders: set[str],
) -> tuple[list[dict], str | None, str]:
    """Parse per-folder status from the latest log.

    Returns (folder_items, log_finish_or_start_ts, active_folder_name).
    """
    statuses: dict[str, str] = {f: "unknown" for f in FOLDERS}
    reasons: dict[str, str] = {f: "" for f in FOLDERS}
    current_folder = ""
    recent_err_lines: list[str] = []
    last_ts: str | None = None
    run_started = False

    if log_path and log_path.is_file():
        try:
            with open(log_path, "r", encoding="utf-8", errors="replace") as handle:
                for raw_line in handle:
                    line = raw_line.rstrip("\r\n")
                    if not line:
                        continue
                    m = LOG_LINE_RE.match(line)
                    if m:
                        ts, msg = m.group(1), m.group(2)
                        last_ts = ts
                        if msg.startswith("Backup started"):
                            run_started = True
                            recent_err_lines.clear()
                            continue
                        fm = FOLDER_RESULT_RE.match(msg)
                        if fm:
                            fname, state_word = fm.group(1), fm.group(2)
                            if fname in statuses:
                                if state_word == "OK":
                                    statuses[fname] = "ok"
                                    reasons[fname] = ""
                                    current_folder = ""
                                    recent_err_lines.clear()
                                elif state_word == "FAILED":
                                    statuses[fname] = "failed"
                                    reasons[fname] = classify_error_hint(recent_err_lines)
                                    current_folder = ""
                                    recent_err_lines.clear()
                                else:
                                    current_folder = fname
                                    recent_err_lines.clear()
                        continue

                    if "Synching Path1 " in line:
                        sm = SYNCHING_RE.search(line)
                        if sm and sm.group(1) in statuses:
                            current_folder = sm.group(1)
                            recent_err_lines.clear()
                    elif (
                        "ERROR :" in line
                        or "NOTICE: Failed to bisync:" in line
                        or "prior lock file found" in line
                    ):
                        recent_err_lines.append(line[:240])
                        if len(recent_err_lines) > 12:
                            recent_err_lines.pop(0)
        except OSError:
            pass

    active_folder = ""
    if running:
        if current_folder and statuses.get(current_folder) not in ("ok", "failed"):
            statuses[current_folder] = "syncing"
            active_folder = current_folder
        else:
            # First folder not yet completed is the one starting/syncing
            for f in FOLDERS:
                if statuses[f] == "unknown":
                    if run_started and not active_folder:
                        statuses[f] = "syncing"
                        active_folder = f
                    else:
                        statuses[f] = "pending"
        for f in FOLDERS:
            if statuses[f] == "unknown":
                statuses[f] = "pending"

    items: list[dict] = []
    for f in FOLDERS:
        has_stale_lock = (not running) and (f in locked_folders)
        state = statuses[f]
        reason = reasons[f]
        if has_stale_lock and not reason:
            reason = "Stale lock file"
        items.append(
            {
                "name": f,
                "status": state,
                "hasLock": has_stale_lock,
                "reason": reason,
            }
        )
    return items, last_ts, active_folder


def parse_last_result() -> tuple[str, str, str]:
    """Return (state: ok|failed|unknown, stamp_str, detail)."""
    if not LAST_RESULT_FILE.is_file() or LAST_RESULT_FILE.is_symlink():
        return "unknown", "", ""
    try:
        raw = LAST_RESULT_FILE.read_text(encoding="utf-8", errors="replace")[:512].strip()
    except OSError:
        return "unknown", "", ""
    if not raw:
        return "unknown", "", ""
    m = RESULT_STAMP_RE.match(raw)
    if not m:
        low = raw.lower()
        if low.startswith("ok"):
            return "ok", "", ""
        if low.startswith("failed"):
            return "failed", "", raw[:120]
        return "unknown", "", ""
    kind = "ok" if m.group(1) == "OK" else "failed"
    stamp = m.group(2)
    detail = m.group(3).lstrip(": ").strip()[:120]
    return kind, stamp, detail


def format_relative_dt(dt: datetime.datetime, now: datetime.datetime) -> str:
    """Format a local datetime concisely (Today/Yesterday/Tomorrow/Mon DD HH:MM)."""
    today = now.date()
    d = dt.date()
    hhmm = dt.strftime("%H:%M")
    if d == today:
        return f"Today {hhmm}"
    if d == today - datetime.timedelta(days=1):
        return f"Yesterday {hhmm}"
    if d == today + datetime.timedelta(days=1):
        return f"Tomorrow {hhmm}"
    return dt.strftime("%b %d %H:%M")


def format_delta_short(seconds: float) -> str:
    total = int(max(0, round(seconds)))
    if total < 60:
        return "<1m"
    mins = total // 60
    hours, rem_mins = divmod(mins, 60)
    days, rem_hours = divmod(hours, 24)
    if days > 0:
        return f"{days}d {rem_hours}h" if rem_hours else f"{days}d"
    if hours > 0:
        return f"{hours}h {rem_mins}m" if rem_mins else f"{hours}h"
    return f"{rem_mins}m"


def parse_systemd_timestamp(value: str) -> datetime.datetime | None:
    """Parse systemd timestamp like 'Sat 2026-12-26 09:00:00 EET'."""
    if not value or value in ("n/a", "-", "0"):
        return None
    parts = value.split()
    # Expected: [DayOfWeek, YYYY-MM-DD, HH:MM:SS, TZ]
    if len(parts) >= 3:
        try:
            return datetime.datetime.strptime(
                f"{parts[1]} {parts[2]}", "%Y-%m-%d %H:%M:%S"
            )
        except ValueError:
            return None
    return None


def compute_last_run(
    log_ts: str | None,
    log_mtime: float | None,
    result_stamp: str,
    now: datetime.datetime,
) -> tuple[str, str]:
    """Return (display_str, short_time_str)."""
    dt: datetime.datetime | None = None
    if log_ts:
        try:
            dt = datetime.datetime.strptime(log_ts, "%Y-%m-%d %H:%M:%S")
        except ValueError:
            dt = None
    if dt is None and log_mtime is not None:
        dt = datetime.datetime.fromtimestamp(log_mtime)
    if dt is None and result_stamp:
        try:
            dt = datetime.datetime.strptime(result_stamp, "%Y-%m-%d_%H%M")
        except ValueError:
            dt = None
    if dt is None:
        return "Never", ""
    return format_relative_dt(dt, now), dt.strftime("%H:%M")


def compute_next_run(now: datetime.datetime) -> tuple[str, bool]:
    """Return (display_str, timer_active)."""
    info = systemctl_show(TIMER_UNIT, ["NextElapseUSecRealtime", "ActiveState"])
    active = info.get("ActiveState") in ("active", "waiting", "running")
    raw_next = info.get("NextElapseUSecRealtime", "")
    dt = parse_systemd_timestamp(raw_next)
    if dt is None:
        return ("Inactive" if not active else "Not scheduled"), active
    base = format_relative_dt(dt, now)
    delta = (dt - now).total_seconds()
    if delta > 0:
        return f"{base} (in {format_delta_short(delta)})", active
    return base, active


def build_status() -> dict:
    now = datetime.datetime.now()
    running, live_bisync_folders = is_backup_running()
    stale_lock_files, stale_locked_folders, _total_locks = scan_bisync_locks()
    stale_lock_count = len(stale_lock_files)

    newest_log, log_mtime = find_newest_log()
    folders, log_ts, active_folder = parse_latest_log(
        newest_log, running and not live_bisync_folders, stale_locked_folders
    )
    if live_bisync_folders:
        for item in folders:
            if item["name"] in live_bisync_folders:
                item["status"] = "syncing"
                item["hasLock"] = False
                item["reason"] = ""
        if not active_folder:
            for f in FOLDERS:
                if f in live_bisync_folders:
                    active_folder = f
                    break
    result_state, result_stamp, result_detail = parse_last_result()
    last_run_display, last_run_short = compute_last_run(
        log_ts, log_mtime, result_stamp, now
    )
    next_run_display, timer_active = compute_next_run(now)

    failed_count = sum(1 for item in folders if item["status"] == "failed")
    ok_count = sum(1 for item in folders if item["status"] == "ok")

    if running:
        overall = "running"
    elif result_state == "failed" or failed_count > 0 or stale_lock_count > 0:
        overall = "error"
    elif result_state == "ok" or (ok_count == len(FOLDERS) and failed_count == 0):
        overall = "ok"
    else:
        overall = "unknown"

    return {
        "ok": True,
        "status": overall,
        "running": running,
        "activeFolder": active_folder,
        "resultState": result_state,
        "resultDetail": result_detail,
        "lastRun": last_run_display,
        "lastRunShort": last_run_short,
        "nextRun": next_run_display,
        "timerActive": timer_active,
        "lockCount": stale_lock_count,
        "staleLockCount": stale_lock_count,
        "failedCount": failed_count,
        "okCount": ok_count,
        "totalFolders": len(FOLDERS),
        "latestLog": str(newest_log) if newest_log else "",
        "latestLogName": newest_log.name if newest_log else "",
        "filtersPath": str(FILTERS_FILE),
        "filtersExists": FILTERS_FILE.is_file(),
        "folders": folders,
    }


def main() -> int:
    if len(sys.argv) > 1 and sys.argv[1] == "--clean-locks":
        print(json.dumps(clean_locks()))
        return 0
    print(json.dumps(build_status()))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
