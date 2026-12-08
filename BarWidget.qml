import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// Chrono in the bar: an icon that turns while a backup runs, like Time
// Machine's in the menu bar, and a panel with the latest backup, the disk,
// Back Up Now and the way into the backup browser.
Panel {
  id: root
  moduleName: "chrono"
  ipcTarget: "chrono"
  manageIpc: false

  readonly property Item panelFlick: panel.loadedContent ? panel.loadedContent.panelFlick : null

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  readonly property var summary: chrono.summary
  readonly property bool attention: Model.isAttention(summary.kind)
  readonly property var formatLocale: Qt.locale(Commons.I18n.formatLocale)

  // Keyboard cursor over the panel's rows: the actions, then the disks when
  // the disk list is open.
  property bool cursorActive: false
  property int cursorIndex: 0
  property bool diskListOpen: false
  property string choosingDisk: ""
  readonly property var local: chrono.status.local || ({})
  // Offered when snapper and a btrfs home make local snapshots possible: to
  // turn them on, or off once they are on.
  readonly property bool localRow: root.local.available === true
  readonly property bool localOn: root.local.enabled === true
  readonly property int localCount: Number(root.local.count) || 0
  readonly property int diskRowBase: localRow ? 4 : 3
  readonly property var rows: {
    var out = [{ id: chrono.running ? "skip" : "backup" }, { id: "browse" }, { id: "disk" }]
    if (localRow) out.push({ id: localOn ? "local-off" : "local" })
    if (diskListOpen) {
      for (var i = 0; i < chrono.disks.length; i++) out.push({ id: "disk:" + i, disk: chrono.disks[i] })
    }
    return out
  }

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  ChronoState {
    id: chrono
    ticking: root.opened
  }

  // ---- words

  function when(sec) {
    if (!sec) return strings.t("info.none")
    var date = new Date(sec * 1000)
    var time = date.toLocaleTimeString(root.formatLocale, strings.t("format.time"))
    switch (Model.dayKind(sec, chrono.nowSec)) {
    case "today": return strings.t("when.today").arg(time)
    case "yesterday": return strings.t("when.yesterday").arg(time)
    case "week": return strings.t("when.week").arg(date.toLocaleDateString(root.formatLocale, "dddd")).arg(time)
    case "year": return strings.t("when.year").arg(date.toLocaleDateString(root.formatLocale, strings.t("format.monthDay"))).arg(time)
    default: return date.toLocaleDateString(root.formatLocale, strings.t("format.fullDate"))
    }
  }

  function bytesText(n) {
    var b = Model.bytes(n)
    return Commons.I18n.formatNumber(b.value, b.decimals) + " " + b.unit
  }

  readonly property string headline: {
    var s = summary
    switch (s.kind) {
    case "running":
      if (s.phase === "copying") return strings.t("running.copying").arg(Commons.I18n.formatNumber(Math.floor(s.fraction * 100)))
      return strings.t("running." + (s.phase === "thinning" || s.phase === "finishing" ? s.phase : "preparing"))
    case "notConfigured": return strings.t("status.notConfigured")
    case "never": return strings.t("status.never")
    case "off": return s.last ? strings.t("status.offSince").arg(when(s.last)) : strings.t("status.off")
    case "unavailable": return strings.t("status.unavailable").arg(chrono.destinationName)
    case "overdue": return strings.tn("status.overdue", s.days).arg(Commons.I18n.formatNumber(s.days))
    case "error": return strings.t("status.error")
    default: return strings.t("status.ok").arg(when(s.last))
    }
  }

  readonly property string runningDetail: {
    var s = summary
    if (s.kind !== "running") return ""
    var parts = []
    if (s.filesLeft >= 0 && s.phase === "copying") parts.push(strings.tn("running.filesLeft", s.filesLeft).arg(Commons.I18n.formatNumber(s.filesLeft)))
    if (s.rate && s.phase === "copying") parts.push(s.rate)
    return parts.join(" · ")
  }

  // ---- actions

  function activateRow(row) {
    if (!row) return
    if (row.id === "backup") chrono.backUpNow()
    else if (row.id === "skip") chrono.skipBackup()
    else if (row.id === "browse") { root.close(); chrono.openBrowser(chrono.home) }
    else if (row.id === "disk") toggleDiskList()
    else if (row.id === "local") { root.close(); chrono.enableLocalSnapshots() }
    // Asks in the terminal whether to delete the snapshots already taken.
    else if (row.id === "local-off") { root.close(); chrono.disableLocalSnapshots() }
    else if (row.disk) chooseDisk(row.disk)
  }

  function toggleDiskList() {
    diskListOpen = !diskListOpen
    if (diskListOpen) chrono.loadDisks()
  }

  function chooseDisk(disk) {
    if (!disk || !disk.supported || disk.selected || choosingDisk !== "") return
    choosingDisk = String(disk.uuid)
    chrono.chooseDisk(disk.uuid, function(result) {
      root.choosingDisk = ""
      if (result.ok) {
        root.diskListOpen = false
        root.cursorIndex = 0
      } else {
        chrono.loadDisks()
      }
    })
  }

  function moveCursor(dy) {
    if (!cursorActive) { cursorActive = true; return }
    cursorIndex = Math.max(0, Math.min(rows.length - 1, cursorIndex + dy))
  }

  onRowsChanged: if (cursorIndex >= rows.length) cursorIndex = Math.max(0, rows.length - 1)

  onOpenedChanged: if (opened) {
    cursorActive = false
    cursorIndex = 0
    diskListOpen = !chrono.configured
    chrono.refreshNow()
    chrono.refresh()
    if (diskListOpen) chrono.loadDisks()
    if (panelFlick) panelFlick.contentY = 0
    Qt.callLater(function() { if (panel.loadedContent) panel.loadedContent.forceActiveFocus() })
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  ShellIpc {
    target: root.ipcTarget
    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function backup(): string { chrono.backUpNow(); return "ok" }
    function skip(): string { chrono.skipBackup(); return "ok" }
    function browse(): string { chrono.openBrowser(chrono.home); return "ok" }
    function status(): string { return root.headline }
  }

  // ---- bar icon

  property real spin: 0

  NumberAnimation on spin {
    from: 0
    to: -360
    duration: 1800
    loops: Animation.Infinite
    // Turning backwards, the way Time Machine's arrow does while it works.
    running: chrono.running && Style.duration(1800) > 0
    onRunningChanged: if (!running) root.spin = 0
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.attention ? "\u{F110D}" : "\u{F006F}"
    textRotation: root.spin
    active: root.attention
    dimmed: !chrono.running && (root.summary.kind === "notConfigured" || root.summary.kind === "off" || root.summary.kind === "unavailable")
    tooltipText: root.opened ? "" : root.headline
    onPressed: function(buttonCode) {
      if (buttonCode === Qt.MiddleButton) chrono.openBrowser(chrono.home)
      else if (buttonCode === Qt.RightButton) { if (chrono.running) chrono.skipBackup(); else chrono.backUpNow() }
      else root.toggle()
    }
  }

  // ---- panel

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(360))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight, Style.space(620))

    content: PanelKeyCatcher {
      id: keyCatcher
      property alias panelFlick: panelFlick
      implicitHeight: column.implicitHeight
      anchors.fill: parent
      onMoveRequested: function(dx, dy) { if (dy !== 0) root.moveCursor(dy) }
      onActivateRequested: {
        if (!root.cursorActive) { root.cursorActive = true; return }
        root.activateRow(root.rows[root.cursorIndex])
      }
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) {
        if (t === "b" || t === "B") chrono.running ? chrono.skipBackup() : chrono.backUpNow()
        else if (t === "o" || t === "O" || t === " ") root.activateRow({ id: "browse" })
        else if (t === "d" || t === "D") root.toggleDiskList()
        else if (t === "a" || t === "A") chrono.setAutomatic(!chrono.automatic)
      }

      Flickable {
        id: panelFlick
        anchors.fill: parent
        contentWidth: width
        contentHeight: column.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        Column {
          id: column
          width: panelFlick.width
          spacing: Style.space(12)

          PanelHero {
            id: hero
            width: parent.width
            title: "Chrono"
            meta: root.headline
            foreground: root.foreground
            fontFamily: root.fontFamily
            iconComponent: Component {
              Text {
                textFormat: Text.PlainText
                text: root.attention ? "\u{F110D}" : "\u{F006F}"
                color: root.attention ? root.urgent : root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.display
                rotation: root.spin
              }
            }
            trailingControl: Component {
              ToggleSwitch {
                id: autoSwitch
                visible: chrono.configured
                checked: chrono.automatic
                foreground: root.foreground
                onToggled: chrono.setAutomatic(!chrono.automatic)

                PanelToolTip {
                  visible: autoSwitch.containsMouse
                  text: chrono.automatic ? strings.t("auto.on") : strings.t("auto.off")
                  fontFamily: root.fontFamily
                }
              }
            }
          }

          // Progress while a backup runs.
          Column {
            visible: root.summary.kind === "running"
            width: parent.width
            spacing: Style.space(6)

            Rectangle {
              width: parent.width
              height: Math.max(Style.space(4), Math.round(Style.spacing.controlHeight * 0.14))
              radius: height / 2
              color: Qt.alpha(root.foreground, 0.15)

              Rectangle {
                width: Math.max(parent.height, parent.width * (root.summary.fraction || 0))
                height: parent.height
                radius: height / 2
                color: root.foreground
                Behavior on width {
                  NumberAnimation { duration: Style.duration(160); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
                }
              }
            }

            PlainText {
              visible: text !== ""
              width: parent.width
              text: root.runningDetail
              color: root.dim
              font.pixelSize: Style.font.bodySmall
              elide: Text.ElideRight
            }
          }

          PlainText {
            visible: text !== ""
            width: parent.width
            text: root.summary.kind === "error" ? root.summary.error : chrono.lastActionError
            color: root.urgent
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.Wrap
            maximumLineCount: 4
            elide: Text.ElideRight
          }

          Column {
            visible: chrono.configured || root.localOn || root.localCount > 0
            width: parent.width
            spacing: Style.spacing.labelGap

            InfoPair {
              visible: chrono.configured
              label: strings.t("info.disk")
              value: {
                var d = chrono.destinationState
                var name = chrono.destinationName
                if (d.freeBytes !== undefined && d.freeBytes !== null)
                  return strings.t("info.diskFree").arg(name).arg(root.bytesText(d.freeBytes))
                if (d.status === "disk-missing" || d.status === "path-missing") return strings.t("info.diskAway").arg(name)
                return name
              }
            }
            InfoPair {
              visible: chrono.configured
              label: strings.t("info.latest")
              value: root.when((chrono.status.lastSuccessAt) || 0)
            }
            InfoPair {
              visible: !!(chrono.status.snapshots && chrono.status.snapshots.oldest)
              label: strings.t("info.oldest")
              value: chrono.status.snapshots && chrono.status.snapshots.oldest
                ? strings.tn("info.oldestCount", chrono.status.snapshots.count || 0)
                    .arg(root.when(chrono.status.snapshots.oldest))
                    .arg(Commons.I18n.formatNumber(chrono.status.snapshots.count || 0))
                : ""
            }
            InfoPair {
              visible: root.localOn || root.localCount > 0
              label: strings.t("info.local")
              value: strings.tn(root.localOn ? "info.localOn" : "info.localKept", root.localCount).arg(Commons.I18n.formatNumber(root.localCount))
            }
            InfoPair {
              visible: chrono.configured && chrono.automatic && !chrono.running
              label: strings.t("info.next")
              value: {
                var next = Model.nextBackupAt(chrono.status, chrono.config, chrono.nowSec)
                if (!next) return strings.t("info.none")
                if (next - chrono.nowSec < 90) return strings.t("info.soon")
                return root.when(next)
              }
            }
          }

          PlainText {
            visible: chrono.configured && chrono.destination.sameDisk === true
            width: parent.width
            text: strings.t("disk.sameDisk")
            color: root.dim
            font.pixelSize: Style.font.caption
            wrapMode: Text.Wrap
          }

          PanelSeparator { foreground: root.foreground }

          Column {
            id: actions
            width: parent.width
            spacing: Style.space(4)

            ActionRow {
              rowIndex: 0
              glyph: chrono.running ? "\u{F04AD}" : "\u{F006F}"
              title: chrono.running ? strings.t("action.skip") : strings.t("action.backUpNow")
              subtitle: chrono.running ? strings.t("action.skipHint") : ""
              enabled: chrono.configured
            }
            ActionRow {
              rowIndex: 1
              glyph: "\u{F02DA}"
              title: strings.t("action.browse")
              subtitle: strings.t("action.browseHint")
              enabled: chrono.configured || root.localCount > 0
            }
            ActionRow {
              rowIndex: 2
              glyph: "\u{F02CA}"
              title: chrono.configured ? strings.t("action.changeDisk") : strings.t("action.chooseDisk")
              trailing: root.diskListOpen ? "\u{F0143}" : "\u{F0140}"
            }
            ActionRow {
              visible: root.localRow
              rowIndex: 3
              glyph: "\u{F0150}"
              title: root.localOn ? strings.t("action.disableLocal") : strings.t("action.enableLocal")
              subtitle: root.localOn ? strings.t("action.disableLocalHint") : strings.t("action.enableLocalHint")
            }
          }

          // Disks to choose from.
          Column {
            visible: root.diskListOpen
            width: parent.width
            spacing: Style.space(4)

            PlainText {
              visible: chrono.disksLoading && chrono.disks.length === 0
              width: parent.width
              text: strings.t("disk.loading")
              color: root.dim
              font.pixelSize: Style.font.bodySmall
            }

            PlainText {
              visible: !chrono.disksLoading && chrono.disks.length === 0
              width: parent.width
              text: strings.t("disk.none")
              color: root.dim
              font.pixelSize: Style.font.bodySmall
              wrapMode: Text.Wrap
            }

            Repeater {
              model: chrono.disks
              DiskRow {
                required property var modelData
                required property int index
                width: parent.width
                disk: modelData
                rowIndex: root.diskRowBase + index
              }
            }

            PlainText {
              width: parent.width
              text: strings.t("disk.folderHint")
              color: root.dim
              font.pixelSize: Style.font.caption
              wrapMode: Text.Wrap
            }
          }
        }
      }
    }
  }

  // ---- pieces

  component PlainText: Text {
    textFormat: Text.PlainText
    color: root.foreground
    font.family: root.fontFamily
    font.pixelSize: Style.font.body
  }

  component InfoPair: Item {
    property string label: ""
    property string value: ""
    width: parent ? parent.width : 0
    implicitHeight: Math.max(labelText.implicitHeight, valueText.implicitHeight)

    Text {
      id: labelText
      textFormat: Text.PlainText
      anchors.left: parent.left
      text: parent.label
      color: root.foreground
      opacity: 0.6
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
    }
    Text {
      id: valueText
      textFormat: Text.PlainText
      anchors.right: parent.right
      anchors.left: labelText.right
      anchors.leftMargin: Style.space(12)
      horizontalAlignment: Text.AlignRight
      text: parent.value
      color: root.foreground
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
      elide: Text.ElideLeft
    }
  }

  component ActionRow: CursorSurface {
    id: action
    property int rowIndex: 0
    property string glyph: ""
    property string title: ""
    property string subtitle: ""
    property string trailing: ""

    width: parent ? parent.width : 0
    hasCursor: root.cursorActive && root.cursorIndex === rowIndex && enabled
    foreground: root.foreground
    opacity: enabled ? 1 : 0.45
    implicitHeight: actionRow.implicitHeight + Style.spacing.rowPaddingX

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      enabled: action.enabled
      cursorShape: Qt.PointingHandCursor
      onEntered: { root.cursorActive = true; root.cursorIndex = action.rowIndex }
      onClicked: root.activateRow(root.rows[action.rowIndex])
    }

    RowLayout {
      id: actionRow
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(10)
      spacing: Style.space(10)

      Text {
        textFormat: Text.PlainText
        text: action.glyph
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.icon
        Layout.alignment: Qt.AlignVCenter
      }

      ColumnLayout {
        Layout.fillWidth: true
        spacing: Style.space(1)

        Text {
          textFormat: Text.PlainText
          Layout.fillWidth: true
          text: action.title
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          elide: Text.ElideRight
        }
        Text {
          textFormat: Text.PlainText
          Layout.fillWidth: true
          visible: action.subtitle !== ""
          text: action.subtitle
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
        }
      }

      Text {
        textFormat: Text.PlainText
        visible: action.trailing !== ""
        text: action.trailing
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.icon
        Layout.alignment: Qt.AlignVCenter
      }
    }
  }

  component DiskRow: CursorSurface {
    id: diskRow
    property var disk: ({})
    property int rowIndex: 0
    readonly property bool usable: disk.supported === true && disk.readOnly !== true
    readonly property bool busy: root.choosingDisk !== "" && root.choosingDisk === String(disk.uuid)

    hasCursor: root.cursorActive && root.cursorIndex === rowIndex
    current: disk.selected === true
    foreground: root.foreground
    opacity: usable ? 1 : 0.5
    implicitHeight: diskContent.implicitHeight + Style.spacing.rowPaddingX

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: diskRow.usable ? Qt.PointingHandCursor : Qt.ArrowCursor
      onEntered: { root.cursorActive = true; root.cursorIndex = diskRow.rowIndex }
      onClicked: root.chooseDisk(diskRow.disk)
    }

    RowLayout {
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(10)
      spacing: Style.space(10)

      Text {
        textFormat: Text.PlainText
        text: diskRow.disk.locked ? "\u{F0341}" : (diskRow.disk.removable ? "\u{F129E}" : "\u{F02CA}")
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.icon
        Layout.alignment: Qt.AlignVCenter
      }

      ColumnLayout {
        id: diskContent
        Layout.fillWidth: true
        spacing: Style.space(1)

        Text {
          textFormat: Text.PlainText
          Layout.fillWidth: true
          text: String(diskRow.disk.name || diskRow.disk.device || "").slice(0, 80)
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          elide: Text.ElideRight
        }
        Text {
          textFormat: Text.PlainText
          Layout.fillWidth: true
          text: {
            var d = diskRow.disk
            if (diskRow.busy) return strings.t("disk.preparing")
            if (d.locked) return strings.t("disk.locked")
            if (!d.supported) return strings.t("disk.unsupported").arg(String(d.fstype || "?"))
            var size = root.bytesText(d.size)
            var detail = d.free !== null && d.free !== undefined
              ? strings.t("disk.detailFree").arg(String(d.fstype)).arg(size).arg(root.bytesText(d.free))
              : strings.t("disk.detail").arg(String(d.fstype)).arg(size)
            return d.selected ? strings.t("disk.inUse").arg(detail) : detail
          }
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
        }
      }

      Text {
        textFormat: Text.PlainText
        visible: diskRow.disk.selected === true
        text: "\u{F05E0}"
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.icon
        Layout.alignment: Qt.AlignVCenter
      }
    }
  }
}
