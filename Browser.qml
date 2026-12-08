import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.Commons
import qs.Ui

// The overlay entry point: a fullscreen layer holding the backup browser.
// Summon it with `chrono browse [folder]`, a middle click on the bar icon, or
//   omarchy-shell shell summon chrono '{"path": "/home/you/Documents"}'
Item {
  id: root

  property var shell: null
  property var manifest: null
  property string omarchyPath: Quickshell.env("OMARCHY_PATH")
  property bool opened: false

  function open(payloadJson) {
    var payload = {}
    try { payload = JSON.parse(payloadJson || "{}") || {} } catch (e) { payload = {} }
    var path = typeof payload.path === "string" ? payload.path.slice(0, 4096) : ""
    view.start(path)
    root.opened = true
  }

  function close() {
    root.opened = false
    view.stop()
  }

  function dismiss() {
    root.close()
    if (root.shell && typeof root.shell.hide === "function")
      root.shell.hide((root.manifest && root.manifest.id) || "chrono")
  }

  OverlayWindow {
    id: window
    shown: root.opened
    WlrLayershell.namespace: "chrono-browser"

    TimeTravel {
      id: view
      anchors.fill: parent
      active: root.opened
      opacity: root.opened ? 1 : 0
      scale: root.opened ? 1 : 0.97
      Behavior on opacity { NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic } }
      Behavior on scale { NumberAnimation { duration: Style.duration(180); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut } }
      onDismissRequested: root.dismiss()
    }
  }
}
