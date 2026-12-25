import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import qs.Commons
import qs.Commons as Commons
import qs.Ui

Panel {
  id: root
  moduleName: "tulgara.drive-backup"
  ipcTarget: "tulgara.drive-backup"
  manageIpc: false

  // Optional override for `omarchy agent look plugin --set previewState=ok|running|error`
  property string previewState: ""
  property bool forceArmed: false

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color accent: Commons.Color.accent
  readonly property color dim: Qt.darker(foreground, 1.5)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property bool vertical: bar ? bar.vertical : false
  readonly property int barSize: bar ? bar.barSize : (vertical ? Style.bar.sizeVertical : Style.bar.sizeHorizontal)

  readonly property string effectiveStatus: previewState !== "" ? previewState : service.backupStatus
  readonly property bool isRunning: effectiveStatus === "running"
  readonly property bool isError: effectiveStatus === "error"
  readonly property bool isOk: effectiveStatus === "ok"

  readonly property string barGlyph: isRunning ? "󰘿"
    : isError ? "󰧠"
    : isOk ? "󰅠"
    : "󰅣"

  readonly property color barIconColor: isError ? urgent
    : isRunning ? accent
    : isOk ? barForeground
    : Qt.darker(barForeground, 1.45)

  readonly property color heroIconColor: isError ? urgent
    : isRunning ? accent
    : isOk ? foreground
    : dim

  readonly property string errorSummary: {
    var parts = []
    if (service.failedCount > 0) {
      parts.push(strings.tn("status.failed", service.failedCount).arg(Commons.I18n.formatNumber(service.failedCount)))
    }
    if (service.staleLockCount > 0) {
      parts.push(strings.tn("status.staleLocks", service.staleLockCount).arg(Commons.I18n.formatNumber(service.staleLockCount)))
    }
    if (parts.length === 2) return strings.t("status.failedAndLocks").arg(parts[0]).arg(parts[1])
    if (parts.length === 1) return parts[0]
    if (service.resultDetail !== "") return service.resultDetail
    return strings.tn("status.failed", 1).arg(Commons.I18n.formatNumber(1))
  }

  readonly property string statusSummary: {
    if (isRunning) {
      return service.activeFolder !== ""
        ? strings.t("status.runningFolder").arg(service.activeFolder)
        : strings.t("status.running")
    }
    if (isError) return errorSummary
    if (isOk) return strings.t("status.ok").arg(Commons.I18n.formatNumber(service.totalFolders))
    return strings.t("status.unknown")
  }

  function safeTooltip(value) {
    return String(value || "")
      .replace(/[\r\n\t]+/g, " ")
      .replace(/</g, "‹")
      .replace(/>/g, "›")
      .trim()
      .slice(0, 140)
  }

  readonly property string barTooltip: {
    if (isRunning) {
      return safeTooltip(service.activeFolder !== ""
        ? strings.t("tooltip.runningFolder").arg(service.activeFolder)
        : strings.t("tooltip.running"))
    }
    if (isError) return safeTooltip(strings.t("tooltip.error").arg(errorSummary))
    if (isOk) {
      return safeTooltip(service.lastRunShort !== ""
        ? strings.t("tooltip.ok").arg(service.lastRunShort)
        : strings.t("tooltip.okNoTime"))
    }
    return safeTooltip(strings.t("tooltip.unknown"))
  }

  function folderGlyph(folder) {
    if (!folder) return "󰍴"
    if (folder.status === "ok" && !folder.hasLock) return "󰄬"
    if (folder.status === "syncing") return "󰘿"
    if (folder.hasLock) return "󰣮"
    if (folder.status === "failed") return "󰗖"
    if (folder.status === "pending") return "󰅐"
    return "󰍴"
  }

  function folderLabel(folder) {
    if (!folder) return strings.t("folder.unknown")
    if (folder.status === "syncing") return strings.t("folder.syncing")
    if (folder.hasLock) return strings.t("folder.locked")
    if (folder.status === "failed") return strings.t("folder.failed")
    if (folder.status === "ok") return strings.t("folder.ok")
    if (folder.status === "pending") return strings.t("folder.pending")
    return strings.t("folder.unknown")
  }

  function folderColor(folder) {
    if (!folder) return dim
    if (folder.status === "syncing") return accent
    if (folder.hasLock || folder.status === "failed") return urgent
    if (folder.status === "ok") return foreground
    return dim
  }

  function triggerForceBackup() {
    if (service.running) return
    if (!forceArmed) {
      forceArmed = true
      forceArmTimer.restart()
      return
    }
    forceArmed = false
    forceArmTimer.stop()
    service.runBackup(true)
  }

  implicitWidth: root.vertical ? root.barSize : button.implicitWidth
  implicitHeight: root.vertical ? button.implicitHeight : root.barSize

  onOpenedChanged: {
    forceArmed = false
    forceArmTimer.stop()
    if (opened) {
      service.refresh()
      Qt.callLater(function() { if (panel.loadedContent) panel.loadedContent.forceActiveFocus() })
    }
  }

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  Service {
    id: service
    panelOpen: root.opened
    settings: root.settings
  }

  Timer {
    id: forceArmTimer
    interval: 5000
    repeat: false
    onTriggered: root.forceArmed = false
  }

  ShellIpc {
    target: root.ipcTarget
    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function refresh(): string { service.refresh(); return "ok" }
    function status(): string { return root.effectiveStatus }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.barGlyph
    foreground: root.barIconColor
    activeColor: root.urgent
    active: false
    tooltipText: root.barTooltip

    // Gentle pulse while backup is actively running; obeys Style.duration()
    property real pulseOpacity: 1.0
    opacity: root.isRunning ? pulseOpacity : 1.0

    SequentialAnimation on pulseOpacity {
      running: root.isRunning && Style.duration(850) > 0
      loops: Animation.Infinite
      alwaysRunToEnd: false
      NumberAnimation {
        from: 1.0
        to: 0.4
        duration: Style.duration(850)
        easing.type: Easing.OutCubic
      }
      NumberAnimation {
        from: 0.4
        to: 1.0
        duration: Style.duration(850)
        easing.type: Easing.OutCubic
      }
    }

    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) service.refresh()
      else root.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(340))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight, Style.space(520))

    content: PanelKeyCatcher {
      id: keyCatcher
      implicitHeight: column.implicitHeight
      anchors.fill: parent
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) {
        if (t === "r" || t === "R") service.refresh()
        else if (t === "b" || t === "B") service.runBackup(false)
        else if (t === "l" || t === "L") { service.openLog(); root.close() }
        else if (t === "e" || t === "E") { service.editFilters(); root.close() }
      }

      Column {
        id: column
        width: parent.width
        spacing: Style.space(10)

        PanelHero {
          id: hero
          width: parent.width
          title: strings.t("title")
          meta: root.statusSummary
          foreground: root.foreground
          fontFamily: root.fontFamily
          iconComponent: Component {
            Text {
              textFormat: Text.PlainText
              text: "󰊶"
              color: root.heroIconColor
              font.family: root.fontFamily
              font.pixelSize: Style.font.display
            }
          }
          trailingControl: Component {
            PanelActionButton {
              iconText: "󰑐"
              tooltipText: strings.t("refresh")
              foreground: root.foreground
              fontFamily: root.fontFamily
              enabled: !service.refreshing
              onClicked: service.refresh()
            }
          }
        }

        Text {
          textFormat: Text.PlainText
          visible: service.actionMessage !== "" || service.lastError !== ""
          width: parent.width
          text: service.actionMessage !== "" ? service.actionMessage : service.lastError
          color: service.lastError !== "" && service.actionMessage === "" ? root.urgent : root.accent
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          wrapMode: Text.WordWrap
        }

        Column {
          width: parent.width
          spacing: Style.spacing.labelGap

          InfoPair {
            label: strings.t("info.lastRun")
            value: service.lastRun
          }

          InfoPair {
            label: strings.t("info.nextRun")
            value: service.nextRun
          }
        }

        PanelSeparator {
          foreground: root.foreground
        }

        Column {
          width: parent.width
          spacing: Style.space(6)

          PanelSectionHeader {
            text: strings.t("section.folders")
            foreground: root.foreground
            fontFamily: root.fontFamily
          }

          Column {
            width: parent.width
            spacing: Style.space(2)

            Repeater {
              model: service.folders
              FolderRow {
                required property var modelData
                width: parent.width
                folder: modelData
              }
            }
          }
        }

        PanelSeparator {
          foreground: root.foreground
        }

        Column {
          width: parent.width
          spacing: Style.space(6)

          RowLayout {
            width: parent.width
            spacing: Style.space(6)

            Button {
              Layout.fillWidth: true
              Layout.preferredWidth: 1
              bordered: true
              iconText: service.running ? "󰘿" : "󰐊"
              text: service.running ? strings.t("action.running") : strings.t("action.backupNow")
              foreground: root.foreground
              accent: root.accent
              fontFamily: root.fontFamily
              fontSize: Style.font.bodySmall
              iconSize: Style.font.body
              enabled: !service.running
              opacity: enabled ? 1.0 : 0.5
              onClicked: service.runBackup(false)
            }

            Button {
              Layout.fillWidth: true
              Layout.preferredWidth: 1
              bordered: true
              selected: root.forceArmed
              iconText: "󱐋"
              text: root.forceArmed ? strings.t("action.confirmForce") : strings.t("action.forceBackup")
              foreground: root.forceArmed ? root.urgent : root.foreground
              accent: root.forceArmed ? root.urgent : root.accent
              fontFamily: root.fontFamily
              fontSize: Style.font.bodySmall
              iconSize: Style.font.body
              enabled: !service.running
              opacity: enabled ? 1.0 : 0.5
              onClicked: root.triggerForceBackup()
            }
          }

          Button {
            readonly property bool locksAvailable: service.lockCount > 0 && !service.running
            width: parent.width
            bordered: true
            selected: locksAvailable
            iconText: "󰍀"
            text: service.lockCount > 0
              ? strings.t("action.cleanLocksCount").arg(Commons.I18n.formatNumber(service.lockCount))
              : strings.t("action.cleanLocks")
            foreground: locksAvailable ? root.urgent : root.foreground
            accent: locksAvailable ? root.urgent : root.accent
            fontFamily: root.fontFamily
            fontSize: Style.font.bodySmall
            iconSize: Style.font.body
            enabled: locksAvailable && !service.cleaningLocks
            opacity: enabled ? 1.0 : 0.42
            onClicked: service.cleanLocks()
          }

          RowLayout {
            width: parent.width
            spacing: Style.space(6)

            Button {
              Layout.fillWidth: true
              Layout.preferredWidth: 1
              bordered: true
              iconText: "󰆍"
              text: strings.t("action.openLog")
              foreground: root.foreground
              accent: root.accent
              fontFamily: root.fontFamily
              fontSize: Style.font.bodySmall
              iconSize: Style.font.body
              enabled: service.latestLog !== ""
              opacity: enabled ? 1.0 : 0.45
              onClicked: {
                service.openLog()
                root.close()
              }
            }

            Button {
              Layout.fillWidth: true
              Layout.preferredWidth: 1
              bordered: true
              iconText: "󰈳"
              text: strings.t("action.editFilters")
              foreground: root.foreground
              accent: root.accent
              fontFamily: root.fontFamily
              fontSize: Style.font.bodySmall
              iconSize: Style.font.body
              onClicked: {
                service.editFilters()
                root.close()
              }
            }
          }
        }
      }
    }
  }

  component FolderRow: Item {
    id: rowItem
    property var folder: null

    readonly property bool hasReason: folder && folder.reason && folder.reason !== ""
    readonly property color statusColor: root.folderColor(folder)

    implicitHeight: Math.max(Style.space(24), rowLayout.implicitHeight + Style.space(4))

    RowLayout {
      id: rowLayout
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(8)

      Text {
        textFormat: Text.PlainText
        text: "󰉖"
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
        Layout.alignment: Qt.AlignVCenter
      }

      Text {
        textFormat: Text.PlainText
        Layout.fillWidth: true
        text: rowItem.folder ? rowItem.folder.name : ""
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
        elide: Text.ElideRight
        Layout.alignment: Qt.AlignVCenter
      }

      Text {
        textFormat: Text.PlainText
        visible: rowItem.hasReason
        text: rowItem.folder ? rowItem.folder.reason : ""
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        elide: Text.ElideRight
        Layout.maximumWidth: Style.space(130)
        Layout.alignment: Qt.AlignVCenter
      }

      Row {
        spacing: Style.space(4)
        Layout.alignment: Qt.AlignVCenter

        Text {
          textFormat: Text.PlainText
          text: root.folderGlyph(rowItem.folder)
          color: rowItem.statusColor
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          anchors.verticalCenter: parent.verticalCenter
        }

        Text {
          textFormat: Text.PlainText
          text: root.folderLabel(rowItem.folder)
          color: rowItem.statusColor
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          font.bold: rowItem.folder && (rowItem.folder.status === "failed" || rowItem.folder.hasLock || rowItem.folder.status === "syncing")
          anchors.verticalCenter: parent.verticalCenter
        }
      }
    }
  }

  component InfoPair: RowLayout {
    property string label: ""
    property string value: ""

    width: parent.width
    spacing: Style.space(8)

    Text {
      textFormat: Text.PlainText
      text: label
      color: root.foreground
      opacity: 0.62
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
    }

    Item { Layout.fillWidth: true }

    Text {
      textFormat: Text.PlainText
      text: value
      color: root.foreground
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
      elide: Text.ElideRight
      Layout.maximumWidth: Style.space(220)
    }
  }
}
