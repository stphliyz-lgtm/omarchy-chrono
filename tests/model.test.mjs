// node --test tests/model.test.mjs
import { test } from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import vm from "node:vm"

const source = readFileSync(fileURLToPath(new URL("../Model.js", import.meta.url)), "utf8").replace(/^\.pragma library\s*$/m, "")
const Model = {}
vm.runInNewContext(source + "\nObject.assign(exports, { parseJson, dayKind, bytes, summary, isAttention, nextBackupAt, fileGlyph, isImage, isText, joinPath, parentPath, baseName, crumbs, pathIn, moments, olderChange, newerChange, timeline })", { exports: Model })

// Arrays made inside the vm belong to its realm; compare them as plain data.
const plain = v => JSON.parse(JSON.stringify(v))

const noon = new Date(2026, 11, 8, 12, 0).getTime() / 1000

test("day kinds", () => {
  assert.equal(Model.dayKind(noon - 3600, noon), "today")
  assert.equal(Model.dayKind(noon - 86400, noon), "yesterday")
  assert.equal(Model.dayKind(noon - 3 * 86400, noon), "week")
  assert.equal(Model.dayKind(noon - 60 * 86400, noon), "year")
  assert.equal(Model.dayKind(noon - 400 * 86400, noon), "older")
})

test("bytes", () => {
  assert.deepEqual(plain(Model.bytes(999)), { value: 999, decimals: 0, unit: "B" })
  assert.equal(Model.bytes(1234567).unit, "MB")
  assert.equal(Model.bytes(9.3e9).decimals, 1)
})

test("summary", () => {
  const cfg = { destination: { label: "Backup" }, automatic: true, remindAfterDays: 10 }
  assert.equal(Model.summary({}, {}, noon, false).kind, "notConfigured")
  assert.equal(Model.summary({}, cfg, noon, false).kind, "never")
  assert.equal(Model.summary({ lastSuccessAt: noon - 600 }, cfg, noon, false).kind, "ok")
  assert.equal(Model.summary({ lastSuccessAt: noon - 600 }, { ...cfg, automatic: false }, noon, false).kind, "off")
  assert.equal(Model.summary({ lastSuccessAt: noon - 11 * 86400 }, cfg, noon, false).kind, "overdue")
  assert.equal(Model.summary({ lastSuccessAt: noon - 600, destination: { configured: true, available: false } }, cfg, noon, false).kind, "unavailable")
  const err = Model.summary({ lastSuccessAt: noon - 7200, lastAttemptResult: "error", lastErrorAt: noon - 60, lastError: "boom" }, cfg, noon, false)
  assert.equal(err.kind, "error")
  assert.equal(err.error, "boom")
  const run = Model.summary({ progress: { fraction: 0.5, filesLeft: 3, filesTotal: 10 } }, cfg, noon, true)
  assert.equal(run.kind, "running")
  assert.equal(run.fraction, 0.5)
  assert.ok(Model.isAttention("error") && !Model.isAttention("ok"))
})

test("paths", () => {
  assert.equal(Model.joinPath("/", "a"), "/a")
  assert.equal(Model.joinPath("/home/u/", "a"), "/home/u/a")
  assert.equal(Model.parentPath("/home/u/a"), "/home/u")
  assert.equal(Model.parentPath("/home"), "/")
  assert.equal(Model.baseName("/home/u/a.txt"), "a.txt")
  assert.deepEqual(plain(Model.crumbs("/home/u/Documents/x", "/home/u").map(c => c.name)), ["~", "Documents", "x"])
  assert.deepEqual(plain(Model.crumbs("/etc/x", "/home/u").map(c => c.path)), ["/", "/etc", "/etc/x"])
  assert.equal(Model.pathIn({ base: "/mnt/b/2026", strip: "" }, "/home/u/a"), "/mnt/b/2026/home/u/a")
  assert.equal(Model.pathIn({ base: "/home/.snapshots/3/snapshot", strip: "/home" }, "/home/u/a"), "/home/.snapshots/3/snapshot/u/a")
})

test("moments reject malformed entries", () => {
  const m = Model.moments([{ id: "a", base: "/x", time: 5 }, null, { id: 3 }, { id: "b", base: "/y" }])
  assert.deepEqual(plain(m.map(x => x.id)), ["now", "a", "b"])
})

test("version navigation", () => {
  // [now=v3, v2, v1, v1]: versions start at 0, 1 and 2.
  const changes = [1, 2]
  assert.equal(Model.olderChange(changes, 0), 1)
  assert.equal(Model.olderChange(changes, 1), 2)
  assert.equal(Model.olderChange(changes, 3), -1)
  assert.equal(Model.newerChange(changes, 3), 1)
  assert.equal(Model.newerChange(changes, 2), 1)
  assert.equal(Model.newerChange(changes, 1), 0)
  assert.equal(Model.newerChange(changes, 0), -1)
})

test("timeline labels a tick per day, then per month", () => {
  const snaps = []
  for (let h = 1; h <= 30; h++) snaps.push({ id: "h" + h, base: "/b", time: noon - h * 3600 })
  snaps.push({ id: "old1", base: "/b", time: noon - 40 * 86400 })
  snaps.push({ id: "old2", base: "/b", time: noon - 41 * 86400 })
  const marks = Model.timeline(Model.moments(snaps), noon)
  assert.equal(marks[0].kind, "now")
  const labelled = marks.filter(m => m.label && m.kind !== "now")
  assert.equal(labelled.length, 3) // today, yesterday, and the older month
})

test("file glyphs", () => {
  assert.equal(Model.fileGlyph("x", true), "\u{F024B}")
  assert.equal(Model.fileGlyph("a.PNG", false), "\u{F021F}")
  assert.ok(Model.isImage("a.jpg") && !Model.isImage("a.txt"))
  assert.ok(Model.isText("notes.md") && Model.isText("main.rs"))
})
