.pragma library

// Pure helpers shared by the bar widget and the backup browser. Nothing here
// touches QML objects, so tests/model.test.mjs runs it under node.

var DAY = 86400

function parseJson(text, fallback) {
  if (!text) return fallback
  try {
    var value = JSON.parse(text)
    return value && typeof value === "object" ? value : fallback
  } catch (e) {
    return fallback
  }
}

function startOfDay(sec) {
  var d = new Date(sec * 1000)
  d.setHours(0, 0, 0, 0)
  return d.getTime() / 1000
}

// "today", "yesterday", "week" (within the last 6 days), "year" or "older".
function dayKind(sec, nowSec) {
  var today = startOfDay(nowSec)
  if (sec >= today) return "today"
  if (sec >= today - DAY) return "yesterday"
  if (sec >= today - 6 * DAY) return "week"
  if (new Date(sec * 1000).getFullYear() === new Date(nowSec * 1000).getFullYear()) return "year"
  return "older"
}

// Decimal units, the way file managers count disk space.
function bytes(n) {
  n = Math.max(0, Number(n) || 0)
  var units = ["B", "KB", "MB", "GB", "TB"]
  var i = 0
  while (n >= 1000 && i < units.length - 1) {
    n /= 1000
    i++
  }
  return { value: n, decimals: i === 0 || n >= 100 ? 0 : 1, unit: units[i] }
}

// What the bar icon and the panel headline say, from the status file and
// the config. Returns { kind, ... } where kind is one of:
//   notConfigured, running, error, unavailable, never, off, ok, overdue
function summary(state, config, nowSec, running) {
  state = state || {}
  config = config || {}
  var dest = config.destination
  var last = Number(state.lastSuccessAt) || 0
  var remindDays = Number(config.remindAfterDays) || 10
  var progress = state.progress || {}
  if (running) {
    return {
      kind: "running",
      phase: String(state.phase || "preparing"),
      fraction: Math.max(0, Math.min(1, Number(progress.fraction) || 0)),
      filesLeft: progress.filesLeft === undefined || progress.filesLeft === null ? -1 : Number(progress.filesLeft),
      filesTotal: progress.filesTotal === undefined || progress.filesTotal === null ? -1 : Number(progress.filesTotal),
      rate: typeof progress.rate === "string" ? progress.rate.slice(0, 16) : "",
      last: last
    }
  }
  if (!dest) return { kind: "notConfigured", last: last }
  if (state.lastAttemptResult === "error" && Number(state.lastErrorAt || 0) >= last)
    return { kind: "error", error: String(state.lastError || "").slice(0, 300), last: last }
  var destination = state.destination || {}
  var unavailable = destination.configured && destination.available === false
  if (last && nowSec - last > remindDays * DAY) return { kind: "overdue", days: Math.floor((nowSec - last) / DAY), last: last, unavailable: unavailable }
  if (unavailable) return { kind: "unavailable", last: last }
  if (!last) return { kind: config.automatic === false ? "off" : "never", last: 0 }
  if (config.automatic === false) return { kind: "off", last: last }
  return { kind: "ok", last: last }
}

function isAttention(kind) {
  return kind === "error" || kind === "overdue"
}

function nextBackupAt(state, config, nowSec) {
  if (!config || !config.destination || config.automatic === false) return 0
  var last = Number((state || {}).lastSuccessAt) || 0
  var interval = Math.max(5, Number(config.intervalMinutes) || 60) * 60
  return Math.max(nowSec, last + interval)
}

// ---------------------------------------------------------------- files

var IMAGE = /\.(png|jpe?g|gif|webp|bmp|svg|avif|heic|tiff?)$/i
var VIDEO = /\.(mp4|m4v|mov|webm|mkv|avi)$/i
var AUDIO = /\.(mp3|flac|ogg|opus|wav|m4a|aac)$/i
var ARCHIVE = /\.(zip|tar|gz|tgz|xz|zst|bz2|7z|rar)$/i
var CODE = /\.(js|mjs|ts|tsx|jsx|py|rb|go|rs|c|h|cc|cpp|hpp|java|kt|swift|sh|bash|zsh|lua|qml|json|toml|ya?ml|css|scss|html?|sql)$/i
var TEXT = /\.(txt|md|markdown|rst|log|conf|cfg|ini|csv|tsv|org|tex)$/i
var DOC = /\.(pdf|docx?|odt|xlsx?|ods|pptx?|odp|rtf|epub)$/i

function fileGlyph(name, isDir) {
  if (isDir) return "\u{F024B}"
  var n = String(name || "")
  if (IMAGE.test(n)) return "\u{F021F}"
  if (VIDEO.test(n)) return "\u{F022B}"
  if (AUDIO.test(n)) return "\u{F0223}"
  if (ARCHIVE.test(n)) return "\u{F06EB}"
  if (CODE.test(n)) return "\u{F022E}"
  if (/\.pdf$/i.test(n)) return "\u{F0226}"
  if (DOC.test(n) || TEXT.test(n)) return "\u{F0219}"
  return "\u{F0214}"
}

function isImage(name) {
  return IMAGE.test(String(name || ""))
}

function isText(name) {
  var n = String(name || "")
  return TEXT.test(n) || CODE.test(n) || /(^|\/)(\.[a-z]+rc|Makefile|Dockerfile|README|LICENSE)$/i.test(n)
}

function joinPath(dir, name) {
  dir = String(dir || "/")
  return dir === "/" ? "/" + name : dir.replace(/\/+$/, "") + "/" + name
}

function parentPath(path) {
  path = String(path || "/").replace(/\/+$/, "")
  var i = path.lastIndexOf("/")
  return i <= 0 ? "/" : path.slice(0, i)
}

function baseName(path) {
  path = String(path || "").replace(/\/+$/, "")
  var i = path.lastIndexOf("/")
  return i < 0 ? path : path.slice(i + 1)
}

// Breadcrumbs for a live path, starting at the home folder when it is in it.
function crumbs(path, home) {
  path = String(path || "/").replace(/\/+$/, "") || "/"
  home = String(home || "").replace(/\/+$/, "")
  var out = []
  var rest = path
  var prefix = ""
  if (home && (path === home || path.indexOf(home + "/") === 0)) {
    out.push({ name: "~", path: home, home: true })
    rest = path.slice(home.length)
    prefix = home
  } else {
    out.push({ name: "/", path: "/", home: false })
  }
  var parts = rest.split("/").filter(function(p) { return p !== "" })
  for (var i = 0; i < parts.length; i++) {
    prefix = prefix + "/" + parts[i]
    out.push({ name: parts[i], path: prefix, home: false })
  }
  return out
}

// Where a live path is inside a backup: the backup's folder followed by the
// path, less a prefix the backup leaves out (snapper backups of /home).
function pathIn(entry, livePath) {
  if (!entry || !entry.base) return livePath
  var strip = entry.strip || ""
  var rel = strip && livePath.indexOf(strip) === 0 ? livePath.slice(strip.length) : livePath
  return String(entry.base).replace(/\/+$/, "") + "/" + rel.replace(/^\/+/, "")
}

// ---------------------------------------------------------------- time travel

// Moments are [now] followed by the backups, newest first, so index 0 is the
// live disk and a bigger index is further back in time.
function moments(snapshots) {
  var out = [{ id: "now", time: 0, kind: "now", base: "", strip: "" }]
  var list = Array.isArray(snapshots) ? snapshots : []
  for (var i = 0; i < list.length && i < 5000; i++) {
    var s = list[i]
    if (!s || typeof s.id !== "string" || typeof s.base !== "string") continue
    out.push({ id: s.id.slice(0, 64), time: Number(s.time) || 0, kind: String(s.kind || "disk"), base: s.base, strip: String(s.strip || "") })
  }
  return out
}

// `changes` holds the newest moment of each version of an item (from
// `chrono versions`). The next older version starts at the first change
// past the current moment.
function olderChange(changes, current) {
  for (var i = 0; i < changes.length; i++) if (changes[i] > current) return changes[i]
  return -1
}

// The next newer version starts at the change before the one the current
// moment belongs to; the newest version starts at 0 (now).
function newerChange(changes, current) {
  var starts = [0].concat(changes.filter(function(c) { return c > 0 }))
  var own = 0
  for (var i = 0; i < starts.length; i++) if (starts[i] <= current) own = starts[i]
  var newer = -1
  for (var j = 0; j < starts.length; j++) if (starts[j] < own) newer = starts[j]
  return newer
}

// Ticks for the timeline down the right edge: one per moment, with a label
// on the first moment of each day (or month, for older ones). Returns
// { index, kind, labelDay, labelMonth } and leaves the words to QML.
function timeline(list, nowSec) {
  var out = []
  var lastDay = ""
  var lastMonth = ""
  for (var i = 0; i < list.length; i++) {
    var m = list[i]
    if (m.kind === "now") {
      out.push({ index: i, kind: "now", label: true })
      continue
    }
    var d = new Date(m.time * 1000)
    var dayKey = d.getFullYear() + "-" + d.getMonth() + "-" + d.getDate()
    var monthKey = d.getFullYear() + "-" + d.getMonth()
    var age = nowSec - m.time
    var label = false
    if (age < 30 * DAY) {
      label = dayKey !== lastDay
    } else {
      label = monthKey !== lastMonth
    }
    lastDay = dayKey
    lastMonth = monthKey
    out.push({ index: i, kind: dayKind(m.time, nowSec), label: label, monthly: age >= 30 * DAY })
  }
  return out
}
