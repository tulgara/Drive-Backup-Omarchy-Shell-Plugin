import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons as Commons

Item {
  id: root

  property var settings: ({})
  property bool panelOpen: false

  // Status properties populated by status.py
  property string backupStatus: "unknown" // "ok" | "running" | "error" | "unknown"
  property bool running: false
  property string activeFolder: ""
  property string resultState: "unknown"
  property string resultDetail: ""
  property string lastRun: "Never"
  property string lastRunShort: ""
  property string nextRun: "—"
  property bool timerActive: false
  property int lockCount: 0
  property int staleLockCount: 0
  property int failedCount: 0
  property int okCount: 0
  property int totalFolders: 7
  property string latestLog: ""
  property string latestLogName: ""
  property string filtersPath: Quickshell.env("HOME") + "/.local/share/omarchy-drive-backup/filters.txt"
  property bool filtersExists: true
  property var folders: [
    { name: "Documents", status: "unknown", hasLock: false, reason: "" },
    { name: "Pictures", status: "unknown", hasLock: false, reason: "" },
    { name: "Music", status: "unknown", hasLock: false, reason: "" },
    { name: "Videos", status: "unknown", hasLock: false, reason: "" },
    { name: "Downloads", status: "unknown", hasLock: false, reason: "" },
    { name: "Projects", status: "unknown", hasLock: false, reason: "" },
    { name: "Work", status: "unknown", hasLock: false, reason: "" }
  ]

  property bool refreshing: false
  property bool cleaningLocks: false
  property bool fastPollBoost: false
  property string actionMessage: ""
  property string lastError: ""

  readonly property int idleIntervalSec: intSetting("idleIntervalSec", 30, 5, 600)
  readonly property int activeIntervalSec: intSetting("activeIntervalSec", 3, 1, 30)
  readonly property bool fastPolling: running || fastPollBoost
  readonly property string helperPath: decodeURIComponent(Qt.resolvedUrl("status.py").toString().replace(/^file:\/\//, ""))

  property string _statusOut: ""
  property string _statusErr: ""
  property string _cleanOut: ""
  property string _cleanErr: ""
  property bool _refreshQueued: false

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  function setting(name, fallback) {
    var value = settings ? settings[name] : undefined
    return value === undefined || value === null ? fallback : value
  }

  function intSetting(name, fallback, min, max) {
    var n = parseInt(String(setting(name, fallback)), 10)
    if (!isFinite(n)) n = fallback
    if (n < min) n = min
    if (n > max) n = max
    return n
  }

  function cleanText(value, maxLen) {
    return String(value || "").replace(/[\r\n\t]+/g, " ").trim().slice(0, maxLen || 160)
  }

  function showMessage(msg) {
    actionMessage = cleanText(msg, 120)
    messageTimer.restart()
  }

  function refresh() {
    if (statusProcess.running) {
      _refreshQueued = true
      return
    }
    _refreshQueued = false
    _statusOut = ""
    _statusErr = ""
    refreshing = true
    statusProcess.command = ["python3", helperPath]
    statusProcess.running = true
  }

  function applyStatus(raw) {
    if (typeof raw !== "string" || raw.length === 0 || raw.length > 65536) {
      lastError = strings.t("feedback.statusFailed")
      return
    }
    try {
      var data = JSON.parse(raw)
      if (!data || data.ok !== true) {
        lastError = strings.t("feedback.statusFailed")
        return
      }
      backupStatus = String(data.status || "unknown")
      running = data.running === true
      activeFolder = cleanText(data.activeFolder || "", 40)
      resultState = String(data.resultState || "unknown")
      resultDetail = cleanText(data.resultDetail || "", 120)
      lastRun = cleanText(data.lastRun || "Never", 60)
      lastRunShort = cleanText(data.lastRunShort || "", 16)
      nextRun = cleanText(data.nextRun || "—", 60)
      timerActive = data.timerActive === true
      lockCount = Math.max(0, Number(data.lockCount || 0))
      staleLockCount = Math.max(0, Number(data.staleLockCount || 0))
      failedCount = Math.max(0, Number(data.failedCount || 0))
      okCount = Math.max(0, Number(data.okCount || 0))
      totalFolders = Math.max(1, Number(data.totalFolders || 7))
      latestLog = String(data.latestLog || "")
      latestLogName = cleanText(data.latestLogName || "", 64)
      if (data.filtersPath) filtersPath = String(data.filtersPath)
      filtersExists = data.filtersExists !== false

      if (Array.isArray(data.folders) && data.folders.length > 0) {
        var nextFolders = []
        for (var i = 0; i < data.folders.length && i < 20; i++) {
          var item = data.folders[i]
          if (!item) continue
          nextFolders.push({
            name: cleanText(item.name || "", 40),
            status: cleanText(item.status || "unknown", 16),
            hasLock: item.hasLock === true,
            reason: cleanText(item.reason || "", 80)
          })
        }
        folders = nextFolders
      }
      lastError = ""
    } catch (err) {
      lastError = strings.t("feedback.statusFailed")
    }
  }

  function runBackup(force) {
    if (running) return
    var args = force ? ["omarchy-drive-backup", "--force"] : ["omarchy-drive-backup"]
    Quickshell.execDetached(args)
    fastPollBoost = true
    boostTimer.restart()
    showMessage(force ? strings.t("feedback.forceStarted") : strings.t("feedback.backupStarted"))
    quickRefreshTimer.restart()
  }

  function cleanLocks() {
    if (running || cleaningLocks || lockCount <= 0) return
    _cleanOut = ""
    _cleanErr = ""
    cleaningLocks = true
    cleanProcess.command = ["python3", helperPath, "--clean-locks"]
    cleanProcess.running = true
  }

  function openLog() {
    if (!latestLog) {
      showMessage(strings.t("feedback.noLog"))
      return
    }
    if (running) {
      Quickshell.execDetached([
        "uwsm-app", "--", "ghostty",
        "--title=Drive Backup Log",
        "-e", "tail", "-n", "200", "-f", latestLog
      ])
    } else {
      Quickshell.execDetached([
        "uwsm-app", "--", "ghostty",
        "--title=Drive Backup Log",
        "-e", "less", "+G", latestLog
      ])
    }
  }

  function editFilters() {
    Quickshell.execDetached(["omarchy-launch-editor", filtersPath])
  }

  Timer {
    id: pollTimer
    interval: (root.fastPolling ? root.activeIntervalSec : root.idleIntervalSec) * 1000
    repeat: true
    running: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  Timer {
    id: quickRefreshTimer
    interval: 900
    repeat: false
    onTriggered: root.refresh()
  }

  Timer {
    id: boostTimer
    interval: 15000
    repeat: false
    onTriggered: root.fastPollBoost = false
  }

  Timer {
    id: messageTimer
    interval: 3200
    repeat: false
    onTriggered: root.actionMessage = ""
  }

  Process {
    id: statusProcess
    running: false
    command: []
    stdout: StdioCollector { id: statusStdout; waitForEnd: true; onStreamFinished: root._statusOut = text }
    stderr: StdioCollector { id: statusStderr; waitForEnd: true; onStreamFinished: root._statusErr = text }
    onExited: function(exitCode) {
      root.refreshing = false
      var out = String(statusStdout.text || root._statusOut || "")
      if (exitCode === 0) root.applyStatus(out)
      else root.lastError = strings.t("feedback.statusFailed")
      if (root._refreshQueued) root.refresh()
    }
  }

  Process {
    id: cleanProcess
    running: false
    command: []
    stdout: StdioCollector { id: cleanStdout; waitForEnd: true; onStreamFinished: root._cleanOut = text }
    stderr: StdioCollector { id: cleanStderr; waitForEnd: true; onStreamFinished: root._cleanErr = text }
    onExited: function(exitCode) {
      root.cleaningLocks = false
      var out = String(cleanStdout.text || root._cleanOut || "")
      try {
        var res = JSON.parse(out || "{}")
        if (exitCode === 0 && res.ok === true) {
          var removed = Math.max(0, Number(res.removed || 0))
          root.lastError = ""
          if (removed > 0) {
            root.showMessage(strings.tn("feedback.locksCleaned", removed).arg(Commons.I18n.formatNumber(removed)))
          } else {
            root.showMessage(strings.t("feedback.noLocks"))
          }
        } else {
          root.lastError = root.cleanText(res.error || "Failed to clean locks", 120)
        }
      } catch (err) {
        root.lastError = "Failed to clean locks"
      }
      root.refresh()
    }
  }
}
