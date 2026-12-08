import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import "Model.js" as Model

// What Chrono is doing, read from the files bin/chrono writes, and the
// commands that change it. Nothing polls: the status file is watched, and
// the engine rewrites it once a second while a backup runs.
Item {
  id: root
  visible: false

  readonly property string home: Quickshell.env("HOME") || ""
  // The same places bin/chrono uses, overrides included.
  readonly property string stateDir: Quickshell.env("CHRONO_STATE_DIR") || ((Quickshell.env("XDG_STATE_HOME") || (home + "/.local/state")) + "/chrono")
  readonly property string configDir: Quickshell.env("CHRONO_CONFIG_DIR") || ((Quickshell.env("XDG_CONFIG_HOME") || (home + "/.config")) + "/chrono")
  readonly property string cli: decodeURIComponent(String(Qt.resolvedUrl("bin/chrono")).replace(/^file:\/\//, ""))

  readonly property var status: Model.parseJson(statusFile.text, ({}))
  readonly property var config: Model.parseJson(configFile.text, ({}))
  readonly property var destination: config.destination || null
  readonly property var destinationState: status.destination || ({})
  readonly property bool configured: destination !== null && typeof destination === "object"
  readonly property bool automatic: config.automatic !== false
  readonly property bool running: status.running === true
  readonly property string destinationName: configured ? String(destination.label || destination.path || "").slice(0, 120) : ""

  // Seconds since the epoch, moved on by the minute so relative times stay
  // right while something shows them.
  property real nowSec: Date.now() / 1000
  property bool ticking: false
  readonly property var summary: Model.summary(status, config, nowSec, running)

  property var disks: []
  property bool disksLoading: false
  property string lastActionError: ""

  function refreshNow() { nowSec = Date.now() / 1000 }

  WatchedFile { id: statusFile; path: root.stateDir + "/status.json" }
  WatchedFile { id: configFile; path: root.configDir + "/config.json" }

  Timer {
    interval: 30000
    repeat: true
    running: root.ticking
    triggeredOnStart: true
    onTriggered: root.refreshNow()
  }

  // ---- commands

  Component {
    id: commandComponent

    Process {
      id: proc
      property var callback: null
      stdout: StdioCollector { id: out; waitForEnd: true }
      stderr: StdioCollector { id: err; waitForEnd: true }
      onExited: function(exitCode) {
        var cb = proc.callback
        var stdoutText = String(out.text || "")
        var stderrText = String(err.text || "")
        proc.callback = null
        if (cb) cb(exitCode, stdoutText, stderrText)
        proc.destroy()
      }
    }
  }

  // Run bin/chrono with an argv list; never through a shell, so paths with
  // quotes or `$(...)` in them stay literal.
  function run(args, callback) {
    var proc = commandComponent.createObject(root, { command: [root.cli].concat(args), callback: callback || null })
    if (proc) proc.running = true
    return proc
  }

  function refresh() { run(["refresh"]) }

  function backUpNow() {
    lastActionError = ""
    run(["start"], function(code, out, err) {
      if (code !== 0) root.lastActionError = (err || out).trim().split("\n").pop().slice(0, 200)
    })
  }

  function skipBackup() { run(["stop"]) }

  function setAutomatic(on) { run(["auto", on ? "on" : "off"]) }

  function loadDisks() {
    disksLoading = true
    run(["disks", "--json"], function(code, out) {
      root.disksLoading = false
      var list = []
      try { list = JSON.parse(out) } catch (e) { list = [] }
      root.disks = Array.isArray(list) ? list.slice(0, 32) : []
    })
  }

  function chooseDisk(target, callback) {
    lastActionError = ""
    run(["setup", String(target), "--json"], function(code, out, err) {
      var result = { ok: false, error: "" }
      try { result = JSON.parse(out) } catch (e) { result = { ok: false, error: (err || out).trim() } }
      if (!result.ok) root.lastActionError = String(result.error || "").slice(0, 300)
      root.refresh()
      if (callback) callback(result)
    })
  }

  // Needs sudo, so it runs in a terminal where the password can be typed.
  function enableLocalSnapshots() {
    Quickshell.execDetached(["omarchy-launch-floating-terminal-with-presentation", Util.shellQuote(root.cli) + " local enable"])
  }

  function disableLocalSnapshots() {
    Quickshell.execDetached(["omarchy-launch-floating-terminal-with-presentation", Util.shellQuote(root.cli) + " local disable"])
  }

  function openBrowser(path) {
    Quickshell.execDetached(["omarchy-shell", "shell", "summon", "chrono", JSON.stringify({ path: path || root.home })])
  }
}
