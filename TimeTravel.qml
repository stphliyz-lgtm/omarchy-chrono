import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Qt.labs.folderlistmodel
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// The backup browser: the folder you are in as it was at each backup, as a
// stack of windows going back in time, with the timeline down the right
// edge. Move through time with Page Up/Down, the arrows (which jump to the
// backup where the folder or selected item last changed), the timeline or
// the mouse wheel, and restore what you find.
//
// It is the overlay's content, kept apart from the layer-shell window so it
// can be drawn offscreen by tools/look-browser.
Item {
  id: root

  property bool active: false
  signal dismissRequested()

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  ChronoState {
    id: chrono
    ticking: root.active
  }

  // ---- state

  // [now] followed by the backups, newest first.
  property var moments: Model.moments([])
  property string listStatus: "idle"
  property int currentIndex: 0
  property real animatedIndex: currentIndex
  Behavior on animatedIndex {
    enabled: Style.duration(280) > 0
    NumberAnimation { duration: Style.duration(280); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
  }

  property string livePath: chrono.home
  property string selectedName: ""
  property int selectedIndex: -1
  property bool showHidden: false
  property bool previewOpen: false
  property var conflict: null
  property bool restoring: false
  property string flash: ""
  property int hoveredTick: -1
  // Per path: the backups it is in and where it changed (`chrono versions`).
  property var versionCache: ({})

  readonly property var currentMoment: moments[Math.max(0, Math.min(currentIndex, moments.length - 1))]
  readonly property bool atNow: currentIndex === 0
  readonly property string folderInMoment: Model.pathIn(currentMoment, livePath)
  readonly property var folderVersions: versionCache[livePath] || null
  readonly property bool folderExists: !folderVersions || folderVersions.present.indexOf(currentIndex) >= 0
  readonly property string restorePath: selectedName !== "" ? Model.joinPath(livePath, selectedName) : livePath
  readonly property var formatLocale: Qt.locale(Commons.I18n.formatLocale)

  // ---- look

  readonly property color fg: Commons.Color.foreground
  readonly property color accent: Commons.Color.accent
  readonly property color dim: Util.alpha(fg, 0.55)
  // Time travel happens in deep space whatever the theme: a dark theme's own
  // background, or a light theme's ink. Stars and labels on it take the
  // opposite end of the palette, and the windows keep the theme's surfaces.
  readonly property bool darkTheme: Util.luminance(Commons.Color.background) < 0.4
  // Util.mix needs colors on both sides (a "#rrggbb" string mixes to NaN),
  // and the space is always opaque.
  readonly property color space: Util.alpha(darkTheme ? Qt.darker(Commons.Color.background, 1.35) : Util.mix(Commons.Color.foreground, Qt.rgba(0, 0, 0, 1), 0.45), 1)
  readonly property color sky: darkTheme ? Commons.Color.foreground : Commons.Color.background
  readonly property color skyDim: Util.alpha(sky, 0.6)
  readonly property color cardColor: Util.alpha(Commons.Color.popups.background, 1)
  readonly property string fontFamily: Style.font.family
  readonly property real timelineWidth: Style.space(160)
  readonly property real stageWidth: width - timelineWidth
  readonly property real cardW: Math.round(Math.min(Style.space(940), stageWidth * 0.68))
  readonly property real cardH: Math.round(Math.min(Style.space(600), height * 0.6))
  readonly property real cardX: Math.round((stageWidth - cardW) / 2)
  readonly property real cardY: Math.round(height * 0.58 - cardH / 2)
  readonly property real titleH: Math.round(Style.space(34))
  // How far each older window sits above the one in front of it.
  readonly property real shrink: 0.055
  readonly property real reveal: Style.space(22)
  readonly property real step: cardH * shrink / 2 + reveal
  readonly property int maxDepth: Math.max(2, Math.min(9, Math.floor((cardY - Style.space(40)) / Math.max(1, step - cardH * shrink / 2))))

  // ---- words

  function momentTitle(m, long) {
    if (!m || m.kind === "now") return strings.t("browser.now")
    var date = new Date(m.time * 1000)
    var time = date.toLocaleTimeString(root.formatLocale, strings.t("format.time"))
    switch (Model.dayKind(m.time, chrono.nowSec)) {
    case "today": return strings.t("when.today").arg(time)
    case "yesterday": return strings.t("when.yesterday").arg(time)
    case "week":
      return strings.t("when.week").arg(date.toLocaleDateString(root.formatLocale, "dddd")).arg(time)
    default:
      return strings.t("when.dateTime").arg(date.toLocaleDateString(root.formatLocale, strings.t("format.fullDate"))).arg(time)
    }
  }

  function tickLabel(m, mark) {
    if (m.kind === "now") return strings.t("browser.now")
    var date = new Date(m.time * 1000)
    if (mark.monthly) return date.toLocaleDateString(root.formatLocale, strings.t("format.month"))
    switch (mark.kind) {
    case "today": return strings.t("when.todayShort")
    case "yesterday": return strings.t("when.yesterdayShort")
    case "week": return date.toLocaleDateString(root.formatLocale, "dddd")
    default: return date.toLocaleDateString(root.formatLocale, strings.t("format.monthDay"))
    }
  }

  // The tick being looked at says its time when the day is already labelled.
  function currentTickLabel(m, mark) {
    if (m.kind === "now" || mark.monthly) return tickLabel(m, mark)
    var kind = Model.dayKind(m.time, chrono.nowSec)
    if (kind === "today" || kind === "yesterday" || kind === "week")
      return new Date(m.time * 1000).toLocaleTimeString(root.formatLocale, strings.t("format.time"))
    return tickLabel(m, mark)
  }

  function modifiedText(date) {
    if (!date || isNaN(date.getTime())) return ""
    var sec = date.getTime() / 1000
    var time = date.toLocaleTimeString(root.formatLocale, strings.t("format.time"))
    var kind = Model.dayKind(sec, chrono.nowSec)
    if (kind === "today") return strings.t("when.today").arg(time)
    if (kind === "yesterday") return strings.t("when.yesterday").arg(time)
    return date.toLocaleDateString(root.formatLocale, strings.t("format.shortDate"))
  }

  function sizeText(n) {
    var b = Model.bytes(n)
    return Commons.I18n.formatNumber(b.value, b.decimals) + " " + b.unit
  }

  readonly property string statusText: {
    switch (listStatus) {
    case "loading": return strings.t("browser.loading")
    case "not-configured": return strings.t("browser.notConfigured")
    case "disk-missing": return strings.t("browser.diskMissing").arg(chrono.destinationName)
    case "path-missing": return strings.t("browser.pathMissing").arg(chrono.destinationName)
    case "mount-failed":
    case "unmounted":
    case "not-writable":
    case "read-only": return strings.t("browser.mountFailed").arg(chrono.destinationName)
    case "empty": return strings.t("browser.empty")
    default: return ""
    }
  }

  // ---- lifecycle

  function start(path) {
    livePath = path && path.charAt(0) === "/" ? path.replace(/\/+$/, "") || "/" : chrono.home
    selectedName = ""
    selectedIndex = -1
    previewOpen = false
    conflict = null
    restoring = false
    flash = ""
    versionCache = ({})
    moments = Model.moments([])
    currentIndex = 0
    listStatus = "loading"
    chrono.refreshNow()
    chrono.run(["list", "--json"], function(code, out) {
      var data = Model.parseJson(out, ({}))
      var list = Array.isArray(data.snapshots) ? data.snapshots : []
      root.moments = Model.moments(list)
      // Local snapshots can be browsed while the backup disk is away; the
      // disk's state is still said, above the stack.
      var disk = String(data.status || "ok")
      root.listStatus = list.length === 0 ? (disk === "ok" ? "empty" : disk) : (disk === "ok" || disk === "not-configured" ? "ok" : disk)
      root.loadVersions(root.livePath)
    })
    Qt.callLater(function() { keys.forceActiveFocus() })
  }

  function stop() {
    previewOpen = false
    conflict = null
  }

  // ---- time

  function goTo(index) {
    var next = Math.max(0, Math.min(moments.length - 1, index))
    if (next === currentIndex) return
    currentIndex = next
    previewOpen = false
    flash = ""
  }

  function loadVersions(path, callback) {
    if (versionCache[path]) {
      if (callback) callback(versionCache[path])
      return
    }
    if (moments.length <= 1) return
    chrono.run(["versions", path], function(code, out) {
      var v = Model.parseJson(out, null)
      if (!v || !Array.isArray(v.changes) || !Array.isArray(v.present)) return
      var copy = Object.assign({}, root.versionCache)
      copy[path] = { changes: v.changes.slice(0, 5000), present: v.present.slice(0, 5000) }
      root.versionCache = copy
      if (callback) callback(copy[path])
    })
  }

  // The arrows: the backup where the selected item (or the folder) changed.
  function jump(older) {
    var path = restorePath
    loadVersions(path, function(v) {
      var target = older ? Model.olderChange(v.changes, root.currentIndex) : Model.newerChange(v.changes, root.currentIndex)
      if (target >= 0) root.goTo(target)
      else root.flash = strings.t(older ? "browser.noOlder" : "browser.noNewer")
    })
  }

  // ---- folders

  function openFolder(path, selectAfter) {
    livePath = path
    selectedName = selectAfter || ""
    selectedIndex = -1
    previewOpen = false
    flash = ""
    loadVersions(path)
  }

  function goUp() {
    if (livePath === "/") return
    openFolder(Model.parentPath(livePath), Model.baseName(livePath))
  }

  function select(index) {
    if (folderModel.count === 0) { selectedIndex = -1; selectedName = ""; return }
    selectedIndex = Math.max(0, Math.min(folderModel.count - 1, index))
    selectedName = String(folderModel.get(selectedIndex, "fileName"))
    list.positionViewAtIndex(selectedIndex, ListView.Contain)
  }

  function activate(index) {
    if (index < 0 || index >= folderModel.count) return
    select(index)
    if (folderModel.get(index, "fileIsDir")) openFolder(Model.joinPath(livePath, selectedName))
    else previewOpen = !previewOpen
  }

  // After the folder or the moment changes, find the selected name again.
  function syncSelection() {
    if (folderModel.status !== FolderListModel.Ready) return
    var found = -1
    if (selectedName !== "") {
      for (var i = 0; i < folderModel.count; i++) {
        if (folderModel.get(i, "fileName") === selectedName) { found = i; break }
      }
    }
    selectedIndex = found
    if (found >= 0) list.positionViewAtIndex(found, ListView.Contain)
  }

  // ---- restore

  function restore(mode) {
    if (atNow || restoring || moments.length <= 1) return
    var path = restorePath
    var id = currentMoment.id
    var args = ["restore", id, path, "--mode", mode || "ask"]
    // Replace only the item the conflict showed: if it has changed since, the
    // engine reports the conflict again instead of replacing it.
    if (mode === "replace" && conflict && conflict.fingerprint) args.push("--expect", conflict.fingerprint)
    conflict = null
    restoring = true
    chrono.run(args, function(code, out, err) {
      root.restoring = false
      var res = Model.parseJson(out, ({}))
      if (res.conflict) {
        root.conflict = { path: path, name: Model.baseName(path), isDir: res.isDir === true,
                          fingerprint: String(res.fingerprint || "") }
      } else if (res.ok) {
        root.dismissRequested()
      } else {
        root.flash = String(res.error || err || strings.t("browser.restoreFailed")).trim().split("\n").pop().slice(0, 200)
      }
    })
  }

  // ---- input

  Item {
    id: keys
    anchors.fill: parent
    focus: true

    Keys.onPressed: function(event) {
      var key = event.key
      var ctrl = event.modifiers & Qt.ControlModifier
      if (key === Qt.Key_Escape) {
        if (root.conflict) root.conflict = null
        else if (root.previewOpen) root.previewOpen = false
        else root.dismissRequested()
      } else if (root.conflict) {
        if (key === Qt.Key_Return || key === Qt.Key_Enter) root.restore("keep-both")
      } else if (key === Qt.Key_PageUp || (ctrl && key === Qt.Key_Up && (event.modifiers & Qt.ShiftModifier))) {
        root.goTo(root.currentIndex + 1)
      } else if (key === Qt.Key_PageDown || (ctrl && key === Qt.Key_Down && (event.modifiers & Qt.ShiftModifier))) {
        root.goTo(root.currentIndex - 1)
      } else if (ctrl && key === Qt.Key_Up) {
        root.jump(true)
      } else if (ctrl && key === Qt.Key_Down) {
        root.jump(false)
      } else if (ctrl && key === Qt.Key_H) {
        root.showHidden = !root.showHidden
      } else if (key === Qt.Key_Up) {
        root.select(root.selectedIndex < 0 ? folderModel.count - 1 : root.selectedIndex - 1)
      } else if (key === Qt.Key_Down) {
        root.select(root.selectedIndex < 0 ? 0 : root.selectedIndex + 1)
      } else if (key === Qt.Key_Home) {
        root.select(0)
      } else if (key === Qt.Key_End) {
        root.select(folderModel.count - 1)
      } else if (key === Qt.Key_Return || key === Qt.Key_Enter) {
        if (ctrl) root.restore("ask")
        else root.activate(root.selectedIndex)
      } else if (Util.readingKey(event) === Qt.Key_Right) {
        if (root.selectedIndex >= 0 && folderModel.get(root.selectedIndex, "fileIsDir")) root.activate(root.selectedIndex)
      } else if (key === Qt.Key_Backspace || Util.readingKey(event) === Qt.Key_Left) {
        root.goUp()
      } else if (key === Qt.Key_Space) {
        if (root.selectedIndex >= 0 && !folderModel.get(root.selectedIndex, "fileIsDir")) root.previewOpen = !root.previewOpen
      } else if (event.text === "r" || event.text === "R") {
        root.restore("ask")
      } else if (event.text === "~") {
        root.openFolder(chrono.home)
      } else {
        return
      }
      event.accepted = true
    }
  }

  // ---- space

  Rectangle {
    anchors.fill: parent
    color: root.space
  }

  Canvas {
    id: stars
    anchors.fill: parent
    opacity: 0.9
    onWidthChanged: requestPaint()
    onHeightChanged: requestPaint()
    onPaint: {
      var ctx = getContext("2d")
      ctx.reset()
      // A soft glow behind the stack, where time recedes to.
      var cx = root.stageWidth / 2
      var cy = root.cardY
      var glow = ctx.createRadialGradient(cx, cy, 0, cx, cy, Math.max(width, height) * 0.55)
      glow.addColorStop(0, Util.alpha(root.accent, 0.16))
      glow.addColorStop(0.45, Util.alpha(root.accent, 0.05))
      glow.addColorStop(1, Util.alpha(root.accent, 0))
      ctx.fillStyle = glow
      ctx.fillRect(0, 0, width, height)
      // The same stars every time: a small deterministic generator.
      var seed = 7
      function rand() { seed = (seed * 16807) % 2147483647; return (seed - 1) / 2147483646 }
      var count = Math.round(width * height / 5200)
      for (var i = 0; i < count; i++) {
        var x = rand() * width
        var y = rand() * height
        var r = rand() < 0.92 ? 0.6 + rand() * 0.6 : 1.2 + rand() * 0.9
        ctx.fillStyle = Util.alpha(root.sky, 0.08 + rand() * 0.42)
        ctx.beginPath()
        ctx.arc(x, y, r, 0, Math.PI * 2)
        ctx.fill()
      }
    }
  }

  MouseArea {
    // Clicks on empty space do nothing; the wheel travels in time.
    anchors.fill: parent
    acceptedButtons: Qt.LeftButton
    onClicked: keys.forceActiveFocus()
    onWheel: function(wheel) {
      var steps = wheel.angleDelta.y / 120
      if (Math.abs(steps) >= 0.5) root.goTo(root.currentIndex + (steps > 0 ? 1 : -1))
    }
  }

  // ---- the stack of windows

  Item {
    id: stage
    x: 0
    y: 0
    width: root.stageWidth
    height: root.height

    Repeater {
      model: root.moments.length

      Item {
        id: ghost
        required property int index
        readonly property real depth: index - root.animatedIndex
        readonly property var moment: root.moments[index]
        // Behind the front window: smaller, higher and fainter. In front of
        // it (newer than the moment shown): growing and fading away.
        readonly property real s: depth >= 0 ? 1 - depth * root.shrink : 1 + (-depth) * 0.12
        // The window at depth 0 is the front one, drawn below.
        visible: depth > -1 && depth < root.maxDepth + 1 && Math.abs(depth) > 0.02
        width: root.cardW
        height: root.cardH
        x: root.cardX
        y: root.cardY + (depth >= 0 ? -depth * root.step : (-depth) * root.cardH * 0.35)
        z: -index
        scale: s
        opacity: depth >= 0 ? Math.max(0, Math.min(1, 1 - depth * 0.1, (root.maxDepth + 1 - depth))) : Math.max(0, 1 + depth)

        BorderSurface {
          anchors.fill: parent
          radius: Style.cornerRadius
          color: Util.mix(root.cardColor, root.space, Math.min(0.6, Math.max(0, ghost.depth) * 0.07))
          borderSpec: Border.surfaceSpec("popups", "border", Util.alpha(root.fg, 0.25), Math.max(1, Style.space(1)))

          Text {
            textFormat: Text.PlainText
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.leftMargin: Style.space(16)
            anchors.rightMargin: Style.space(16)
            height: root.titleH
            verticalAlignment: Text.AlignVCenter
            horizontalAlignment: Text.AlignHCenter
            text: Model.baseName(root.livePath) || "/"
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
            elide: Text.ElideMiddle
          }
        }
      }
    }

    // The front window: the folder at the moment shown.
    BorderSurface {
      id: front
      x: root.cardX
      y: root.cardY
      width: root.cardW
      height: root.cardH
      z: 10
      radius: Style.cornerRadius
      color: root.cardColor
      borderSpec: Border.surfaceSpec("popups", "border", Commons.Color.popups.border, Math.max(1, Style.space(2)))
      opacity: 1 - Math.min(0.35, Math.abs(root.animatedIndex - root.currentIndex) * 0.8)

      Item {
        id: frontContent
        anchors.fill: parent
        anchors.topMargin: front.contentTopInset
        anchors.rightMargin: front.contentRightInset
        anchors.bottomMargin: front.contentBottomInset
        anchors.leftMargin: front.contentLeftInset

        // Title bar: back, path, and when.
        Item {
          id: titleBar
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.top: parent.top
          height: root.titleH + Style.space(8)

          PanelActionButton {
            id: upButton
            anchors.left: parent.left
            anchors.leftMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            iconText: Commons.I18n.rightToLeft ? "\u{F0142}" : "\u{F0141}"
            foreground: root.fg
            fontFamily: root.fontFamily
            enabled: root.livePath !== "/"
            tooltipText: strings.t("browser.up")
            onClicked: root.goUp()
          }

          Row {
            id: crumbRow
            anchors.left: upButton.right
            anchors.leftMargin: Style.space(6)
            anchors.right: parent.right
            anchors.rightMargin: Style.space(12)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)
            clip: true

            Repeater {
              model: {
                // Long paths keep their start and their last folders.
                var c = Model.crumbs(root.livePath, chrono.home)
                return c.length > 6 ? [c[0], { name: "…", path: c[c.length - 5].path, home: false }].concat(c.slice(-4)) : c
              }
              Row {
                required property var modelData
                required property int index
                spacing: Style.space(2)

                Text {
                  textFormat: Text.PlainText
                  visible: index > 0
                  text: "›"
                  color: root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                  anchors.verticalCenter: parent.verticalCenter
                }
                Text {
                  id: crumbText
                  textFormat: Text.PlainText
                  text: modelData.home ? "\u{F10B5} " + strings.t("browser.home") : modelData.name
                  color: crumbMouse.containsMouse ? root.accent : root.fg
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                  font.bold: modelData.path === root.livePath
                  anchors.verticalCenter: parent.verticalCenter

                  MouseArea {
                    id: crumbMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: if (modelData.path !== root.livePath) root.openFolder(modelData.path)
                  }
                }
              }
            }
          }

        }

        PanelSeparator {
          id: titleRule
          anchors.top: titleBar.bottom
          anchors.left: parent.left
          anchors.right: parent.right
          foreground: root.fg
        }

        // Column heads.
        Item {
          id: heads
          anchors.top: titleRule.bottom
          anchors.left: parent.left
          anchors.right: parent.right
          height: Style.space(26)
          visible: root.folderExists && folderModel.count > 0

          Text {
            textFormat: Text.PlainText
            x: Style.space(44)
            anchors.verticalCenter: parent.verticalCenter
            text: strings.t("col.name")
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }
          Text {
            textFormat: Text.PlainText
            x: parent.width - Style.space(330)
            anchors.verticalCenter: parent.verticalCenter
            text: strings.t("col.modified")
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }
          Text {
            textFormat: Text.PlainText
            anchors.right: parent.right
            anchors.rightMargin: Style.space(20)
            anchors.verticalCenter: parent.verticalCenter
            text: strings.t("col.size")
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }
        }

        ListView {
          id: list
          anchors.top: heads.bottom
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.bottom: parent.bottom
          anchors.margins: Style.space(4)
          clip: true
          visible: root.folderExists
          boundsBehavior: Flickable.StopAtBounds
          model: folderModel
          currentIndex: root.selectedIndex
          ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

          delegate: Item {
            id: rowItem
            required property int index
            required property string fileName
            required property bool fileIsDir
            required property var fileModified
            required property var fileSize
            readonly property bool chosen: index === root.selectedIndex

            width: ListView.view.width
            height: Math.round(Style.space(30))

            Rectangle {
              anchors.fill: parent
              radius: Style.cornerRadius
              color: rowItem.chosen ? Util.alpha(root.accent, 0.22) : (rowMouse.containsMouse ? Util.alpha(root.fg, 0.05) : "transparent")
            }

            Text {
              id: glyph
              textFormat: Text.PlainText
              x: Style.space(12)
              width: Style.space(24)
              anchors.verticalCenter: parent.verticalCenter
              text: Model.fileGlyph(rowItem.fileName, rowItem.fileIsDir)
              color: rowItem.fileIsDir ? root.accent : root.fg
              font.family: root.fontFamily
              font.pixelSize: Style.font.icon
            }
            Text {
              textFormat: Text.PlainText
              x: Style.space(40)
              width: parent.width - Style.space(40) - Style.space(340)
              anchors.verticalCenter: parent.verticalCenter
              text: rowItem.fileName
              color: root.fg
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              elide: Text.ElideMiddle
            }
            Text {
              textFormat: Text.PlainText
              x: parent.width - Style.space(326)
              width: Style.space(200)
              anchors.verticalCenter: parent.verticalCenter
              text: root.modifiedText(rowItem.fileModified)
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
              elide: Text.ElideRight
            }
            Text {
              textFormat: Text.PlainText
              anchors.right: parent.right
              anchors.rightMargin: Style.space(16)
              anchors.verticalCenter: parent.verticalCenter
              text: rowItem.fileIsDir ? "—" : root.sizeText(Number(rowItem.fileSize))
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
            }

            MouseArea {
              id: rowMouse
              anchors.fill: parent
              hoverEnabled: true
              onClicked: { root.select(rowItem.index); keys.forceActiveFocus() }
              onDoubleClicked: root.activate(rowItem.index)
            }
          }
        }

        // An empty folder, or one this backup doesn't have.
        Column {
          anchors.centerIn: list
          width: list.width - Style.space(60)
          spacing: Style.space(8)
          visible: root.listStatus !== "loading" && (!root.folderExists || (folderModel.status === FolderListModel.Ready && folderModel.count === 0))

          Text {
            textFormat: Text.PlainText
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: root.folderExists ? "\u{F0256}" : "\u{F02DA}"
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.displayLarge
          }
          Text {
            textFormat: Text.PlainText
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: root.folderExists ? strings.t("browser.emptyFolder") : strings.t("browser.missing")
            color: root.fg
            font.family: root.fontFamily
            font.pixelSize: Style.font.title
            wrapMode: Text.Wrap
          }
          Text {
            textFormat: Text.PlainText
            width: parent.width
            visible: !root.folderExists
            horizontalAlignment: Text.AlignHCenter
            text: strings.t("browser.missingHint")
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.Wrap
          }
        }

        Preview {
          id: preview
          anchors.top: titleRule.bottom
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.bottom: parent.bottom
          visible: root.previewOpen && root.selectedIndex >= 0
        }
      }
    }

    // The arrows beside the stack.
    Column {
      z: 20
      x: root.cardX + root.cardW + Style.space(28)
      y: root.cardY + Style.space(20)
      spacing: Style.space(12)
      visible: root.moments.length > 1

      ArrowButton {
        glyph: "\u{F0143}"
        tip: strings.t("browser.older")
        onClicked: root.jump(true)
      }
      ArrowButton {
        glyph: "\u{F0140}"
        tip: strings.t("browser.newer")
        onClicked: root.jump(false)
      }
    }

    // What's wrong, when the backups can't be shown.
    BorderSurface {
      z: 30
      visible: root.statusText !== ""
      anchors.horizontalCenter: parent.horizontalCenter
      y: Style.space(48)
      width: Math.min(root.cardW, statusLabel.implicitWidth + Style.space(36))
      height: statusLabel.implicitHeight + Style.space(18)
      radius: Style.cornerRadius
      color: root.cardColor
      borderSpec: Border.surfaceSpec("popups", "border", Commons.Color.popups.border, Math.max(1, Style.space(1)))

      Text {
        id: statusLabel
        textFormat: Text.PlainText
        anchors.centerIn: parent
        width: Math.min(implicitWidth, root.cardW - Style.space(36))
        text: root.statusText
        color: root.fg
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
        wrapMode: Text.Wrap
        horizontalAlignment: Text.AlignHCenter
      }
    }

    // Cancel, the moment, Restore.
    Item {
      id: bottomBar
      z: 20
      x: root.cardX
      width: root.cardW
      y: root.cardY + root.cardH + Style.space(22)
      height: Style.space(40)

      HeroishButton {
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        label: strings.t("browser.cancel")
        onClicked: root.dismissRequested()
      }

      Text {
        textFormat: Text.PlainText
        anchors.centerIn: parent
        text: root.flash !== "" ? root.flash
          : root.atNow ? strings.t("browser.nowHint")
          : root.currentMoment.kind === "local" ? strings.t("browser.local").arg(root.momentTitle(root.currentMoment))
          : root.momentTitle(root.currentMoment)
        color: root.flash !== "" ? Commons.Color.urgent : root.sky
        font.family: root.fontFamily
        font.pixelSize: Style.font.heading
        font.bold: root.flash === ""
      }

      HeroishButton {
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        primary: true
        enabled: !root.atNow && !root.restoring && root.folderExists
        label: root.restoring ? strings.t("browser.restoring") : strings.t("browser.restore")
        tip: root.selectedName !== "" ? strings.t("browser.restoreItem").arg(root.selectedName) : strings.t("browser.restoreItem").arg(Model.baseName(root.livePath) || "/")
        onClicked: root.restore("ask")
      }
    }

    Text {
      z: 20
      textFormat: Text.PlainText
      anchors.horizontalCenter: parent.horizontalCenter
      y: root.height - Style.space(34)
      text: strings.t("browser.keys")
      color: root.skyDim
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
    }
  }

  // ---- the timeline

  Item {
    id: timeline
    x: root.stageWidth
    width: root.timelineWidth
    height: root.height
    readonly property real topY: Style.space(70)
    readonly property real bottomY: root.height - Style.space(70)
    readonly property real spacing: root.moments.length > 1 ? Math.min(Style.space(26), (bottomY - topY) / (root.moments.length - 1)) : 0
    readonly property var marks: Model.timeline(root.moments, chrono.nowSec)
    readonly property real labelGap: Style.font.bodySmall + Style.space(6)
    // Labels that would overlap the one below them are left out.
    readonly property var shownLabels: {
      var shown = {}
      var lastY = 1e9
      for (var i = 0; i < marks.length; i++) {
        if (!marks[i].label) continue
        var y = tickY(i)
        if (lastY - y >= labelGap) { shown[i] = true; lastY = y }
      }
      return shown
    }

    function tickY(i) { return bottomY - i * spacing }
    function indexAt(y) {
      if (root.moments.length <= 1 || spacing <= 0) return 0
      return Math.max(0, Math.min(root.moments.length - 1, Math.round((bottomY - y) / spacing)))
    }

    Rectangle {
      x: parent.width - Style.space(28)
      y: timeline.tickY(root.moments.length - 1) - Style.space(4)
      width: 1
      height: Math.max(0, timeline.bottomY - y + Style.space(8))
      color: Util.alpha(root.sky, 0.12)
    }

    Repeater {
      model: timeline.marks

      Item {
        id: tick
        required property var modelData
        required property int index
        readonly property bool current: index === root.currentIndex
        readonly property bool near: root.hoveredTick >= 0 && Math.abs(index - root.hoveredTick) <= 2
        readonly property bool missing: root.folderVersions !== null && root.folderVersions.present.indexOf(index) < 0
        // Local snapshots are drawn fainter than the backup disk's backups.
        readonly property bool local: root.moments[index] !== undefined && root.moments[index].kind === "local"
        x: 0
        y: timeline.tickY(index)
        width: timeline.width
        height: 1

        Rectangle {
          anchors.verticalCenter: parent.verticalCenter
          anchors.right: parent.right
          anchors.rightMargin: Style.space(18)
          width: tick.current ? Style.space(26) : (tick.index === root.hoveredTick ? Style.space(24) : (tick.near ? Style.space(18) : (tick.modelData.label ? Style.space(14) : Style.space(8))))
          height: tick.current ? Style.space(3) : Math.max(1, Style.space(2))
          radius: height / 2
          color: tick.current ? root.accent : Util.alpha(root.sky, tick.missing ? 0.18 : (tick.local ? 0.25 : (tick.modelData.label ? 0.75 : 0.45)))
          Behavior on width { NumberAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic } }
        }

        Text {
          textFormat: Text.PlainText
          visible: timeline.shownLabels[tick.index] === true || tick.current
          anchors.verticalCenter: parent.verticalCenter
          anchors.right: parent.right
          anchors.rightMargin: Style.space(52)
          text: tick.current ? root.currentTickLabel(root.moments[tick.index], tick.modelData) : root.tickLabel(root.moments[tick.index], tick.modelData)
          color: tick.current ? root.accent : Util.alpha(root.sky, tick.missing ? 0.35 : 0.75)
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          font.bold: tick.current
        }
      }
    }

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onPositionChanged: function(mouse) { root.hoveredTick = timeline.indexAt(mouse.y) }
      onExited: root.hoveredTick = -1
      onClicked: function(mouse) { root.goTo(timeline.indexAt(mouse.y)); keys.forceActiveFocus() }
      onWheel: function(wheel) {
        var steps = wheel.angleDelta.y / 120
        if (Math.abs(steps) >= 0.5) root.goTo(root.currentIndex + (steps > 0 ? 1 : -1))
      }
    }

    // The full date of the tick under the pointer.
    BorderSurface {
      visible: root.hoveredTick > 0 && root.hoveredTick < root.moments.length
      anchors.right: parent.right
      anchors.rightMargin: Style.space(52)
      y: timeline.tickY(Math.max(0, root.hoveredTick)) - height / 2
      width: hoverLabel.implicitWidth + Style.space(16)
      height: hoverLabel.implicitHeight + Style.space(8)
      radius: Style.cornerRadius
      color: Commons.Color.tooltip.background
      borderSpec: Border.surfaceSpec("tooltip", "border", Commons.Color.tooltip.border, 1)

      Text {
        id: hoverLabel
        textFormat: Text.PlainText
        anchors.centerIn: parent
        text: {
          if (root.hoveredTick <= 0 || root.hoveredTick >= root.moments.length) return ""
          var m = root.moments[root.hoveredTick]
          return m.kind === "local" ? strings.t("browser.local").arg(root.momentTitle(m)) : root.momentTitle(m)
        }
        color: Commons.Color.tooltip.text
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
      }
    }
  }

  // ---- restoring over an existing item

  Rectangle {
    anchors.fill: parent
    visible: root.conflict !== null
    color: Util.alpha(root.space, 0.7)
    z: 50

    MouseArea { anchors.fill: parent; onClicked: root.conflict = null }

    BorderSurface {
      anchors.centerIn: parent
      width: Math.min(Style.space(460), root.width - Style.space(40))
      height: conflictColumn.implicitHeight + Style.space(40)
      radius: Style.cornerRadius
      color: root.cardColor
      borderSpec: Border.surfaceSpec("popups", "border", Commons.Color.popups.border, Math.max(1, Style.space(2)))

      MouseArea { anchors.fill: parent }

      Column {
        id: conflictColumn
        anchors.centerIn: parent
        width: parent.width - Style.space(40)
        spacing: Style.space(12)

        Text {
          textFormat: Text.PlainText
          width: parent.width
          text: root.conflict ? strings.t("conflict.title").arg(root.conflict.name) : ""
          color: root.fg
          font.family: root.fontFamily
          font.pixelSize: Style.font.title
          font.bold: true
          wrapMode: Text.Wrap
        }
        Text {
          textFormat: Text.PlainText
          width: parent.width
          text: strings.t("conflict.body")
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          wrapMode: Text.Wrap
        }
        Row {
          anchors.right: parent.right
          spacing: Style.space(8)

          HeroishButton { label: strings.t("conflict.cancel"); onClicked: root.conflict = null }
          HeroishButton { label: strings.t("conflict.replace"); onClicked: root.restore("replace") }
          HeroishButton { label: strings.t("conflict.keepBoth"); primary: true; onClicked: root.restore("keep-both") }
        }
      }
    }
  }

  // ---- model

  FolderListModel {
    id: folderModel
    folder: Util.fileUrl(root.folderInMoment)
    showDirsFirst: true
    showDotAndDotDot: false
    showHidden: root.showHidden
    sortCaseSensitive: false
    caseSensitive: false
    onStatusChanged: root.syncSelection()
    onCountChanged: root.syncSelection()
  }

  // ---- pieces

  component ArrowButton: BorderSurface {
    id: arrow
    property string glyph: ""
    property string tip: ""
    signal clicked()
    width: Style.space(44)
    height: Style.space(44)
    radius: Style.cornerRadius > 0 ? width / 2 : 0
    color: arrowMouse.pressed ? Util.mix(root.cardColor, root.fg, 0.18) : (arrowMouse.containsMouse ? Util.mix(root.cardColor, root.fg, 0.08) : root.cardColor)
    borderSpec: Border.flat(Util.alpha(root.fg, 0.3), 1)

    Text {
      textFormat: Text.PlainText
      anchors.centerIn: parent
      text: arrow.glyph
      color: root.fg
      font.family: root.fontFamily
      font.pixelSize: Style.font.heading
    }
    MouseArea {
      id: arrowMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: { arrow.clicked(); keys.forceActiveFocus() }
    }
    PanelToolTip {
      visible: arrowMouse.containsMouse
      text: arrow.tip
      fontFamily: root.fontFamily
    }
  }

  component HeroishButton: BorderSurface {
    id: hb
    property string label: ""
    property string tip: ""
    property bool primary: false
    signal clicked()
    implicitWidth: Math.max(Style.space(96), hbText.implicitWidth + Style.space(32))
    implicitHeight: Style.space(36)
    width: implicitWidth
    height: implicitHeight
    radius: Style.cornerRadius
    opacity: enabled ? 1 : 0.4
    color: primary
      ? (hbMouse.pressed ? Qt.darker(root.accent, 1.2) : (hbMouse.containsMouse ? Qt.lighter(root.accent, 1.1) : root.accent))
      : (hbMouse.pressed ? Util.mix(root.cardColor, root.fg, 0.18) : (hbMouse.containsMouse ? Util.mix(root.cardColor, root.fg, 0.08) : root.cardColor))
    borderSpec: Border.flat(primary ? root.accent : Util.alpha(root.fg, 0.35), 1)

    Text {
      id: hbText
      textFormat: Text.PlainText
      anchors.centerIn: parent
      text: hb.label
      color: hb.primary ? Commons.Color.background : root.fg
      font.family: root.fontFamily
      font.pixelSize: Style.font.body
      font.bold: hb.primary
    }
    MouseArea {
      id: hbMouse
      anchors.fill: parent
      hoverEnabled: true
      enabled: hb.enabled
      cursorShape: Qt.PointingHandCursor
      onClicked: { hb.clicked(); keys.forceActiveFocus() }
    }
    PanelToolTip {
      visible: hbMouse.containsMouse && hb.tip !== ""
      text: hb.tip
      fontFamily: root.fontFamily
    }
  }

  // Space on a file: a look inside, as it was in that backup.
  component Preview: Rectangle {
    id: pv
    readonly property string name: root.selectedIndex >= 0 && root.selectedIndex < folderModel.count ? String(folderModel.get(root.selectedIndex, "fileName")) : ""
    readonly property string path: name !== "" ? Model.joinPath(root.folderInMoment, name) : ""
    readonly property real size: root.selectedIndex >= 0 && root.selectedIndex < folderModel.count ? Number(folderModel.get(root.selectedIndex, "fileSize")) : 0
    readonly property bool image: Model.isImage(name)
    readonly property bool textual: Model.isText(name) && size <= 256 * 1024
    color: root.cardColor
    radius: Style.cornerRadius

    MouseArea { anchors.fill: parent; onClicked: root.previewOpen = false }

    Item {
      id: pvHead
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: parent.top
      height: Style.space(34)

      Text {
        id: pvGlyph
        textFormat: Text.PlainText
        x: Style.space(12)
        anchors.verticalCenter: parent.verticalCenter
        text: Model.fileGlyph(pv.name, false)
        color: root.fg
        font.family: root.fontFamily
        font.pixelSize: Style.font.icon
      }
      Text {
        textFormat: Text.PlainText
        anchors.left: pvGlyph.right
        anchors.leftMargin: Style.space(10)
        anchors.right: pvHint.left
        anchors.rightMargin: Style.space(12)
        anchors.verticalCenter: parent.verticalCenter
        text: pv.name + "  ·  " + root.sizeText(pv.size)
        color: root.fg
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
        font.bold: true
        elide: Text.ElideMiddle
      }
      Text {
        id: pvHint
        textFormat: Text.PlainText
        anchors.right: parent.right
        anchors.rightMargin: Style.space(14)
        anchors.verticalCenter: parent.verticalCenter
        text: strings.t("preview.close")
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
      }
    }

    PanelSeparator {
      id: pvRule
      anchors.top: pvHead.bottom
      anchors.left: parent.left
      anchors.right: parent.right
      foreground: root.fg
    }

    Image {
      anchors.fill: parent
      anchors.topMargin: pvHead.height + Style.space(12)
      anchors.margins: Style.space(16)
      visible: pv.visible && pv.image
      source: visible ? Util.fileUrl(pv.path) : ""
      asynchronous: true
      fillMode: Image.PreserveAspectFit
      sourceSize.width: Math.round(width * 2)
      sourceSize.height: Math.round(height * 2)
    }

    FileView {
      id: textFile
      path: pv.visible && pv.textual ? pv.path : ""
      printErrors: false
      blockLoading: true
    }

    Flickable {
      anchors.fill: parent
      anchors.topMargin: pvHead.height + Style.space(12)
      anchors.margins: Style.space(16)
      visible: pv.visible && pv.textual
      clip: true
      contentHeight: textPreview.implicitHeight
      boundsBehavior: Flickable.StopAtBounds
      ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

      Text {
        id: textPreview
        width: parent.width
        textFormat: Text.PlainText
        text: pv.visible && pv.textual ? String(textFile.text()).slice(0, 60000) : ""
        color: root.fg
        font.family: Style.font.family
        font.pixelSize: Style.font.bodySmall
        wrapMode: Text.WrapAnywhere
      }
    }

    Column {
      anchors.centerIn: parent
      width: parent.width - Style.space(40)
      spacing: Style.space(8)
      visible: !pv.image && !pv.textual

      Text {
        textFormat: Text.PlainText
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
        text: Model.fileGlyph(pv.name, false)
        color: root.fg
        font.family: root.fontFamily
        font.pixelSize: Style.font.displayLarge * 2
      }
      Text {
        textFormat: Text.PlainText
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
        text: pv.name
        color: root.fg
        font.family: root.fontFamily
        font.pixelSize: Style.font.title
        elide: Text.ElideMiddle
      }
      Text {
        textFormat: Text.PlainText
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
        text: root.sizeText(pv.size)
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
      }
    }
  }
}
