"""End-to-end tests for bin/chrono, run against throwaway folders.

    python3 -m unittest discover -s tests -v

Each test gets its own config, state, home and backup folder through the
CHRONO_* environment variables, so nothing touches the real setup.
"""

import atexit
import contextlib
import datetime as dt
import io
import importlib.machinery
import importlib.util
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
CHRONO = os.path.join(os.path.dirname(HERE), "bin", "chrono")


def load_module():
    loader = importlib.machinery.SourceFileLoader("chrono_engine", CHRONO)
    spec = importlib.util.spec_from_loader("chrono_engine", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


sys.dont_write_bytecode = True

# The tests read English whatever language this machine is set to; the
# language tests switch it themselves. Set before loading the engine, which
# reads the variable once, and inherited by every chrono the tests run.
_lang_dir = tempfile.mkdtemp(prefix="chrono-test-lang-")
with open(os.path.join(_lang_dir, "language"), "w") as _f:
    _f.write("en\n")
os.environ["OMARCHY_LANGUAGE_FILE"] = os.path.join(_lang_dir, "language")
atexit.register(shutil.rmtree, _lang_dir, True)

engine = load_module()
OWNS_LOCAL_CONFIG = engine.owns_local_config
I18N =os.path.join(os.path.dirname(HERE), "i18n")


def read(path):
    with open(path) as f:
        return f.read()


def stamp(ts):
    return dt.datetime.fromtimestamp(ts).strftime(engine.SNAP_FMT)


class RetentionTests(unittest.TestCase):
    def test_keeps_everything_from_the_last_day(self):
        now = time.time()
        names = [stamp(now - h * 3600) for h in range(0, 23)]
        self.assertEqual(engine.plan_thinning(names, now), [])

    def test_one_a_day_for_a_month_then_one_a_week(self):
        now = dt.datetime(2026, 12, 8, 12, 0).timestamp()
        names = []
        # Hourly backups for 90 days.
        for h in range(0, 90 * 24):
            names.append(stamp(now - h * 3600))
        doomed = set(engine.plan_thinning(names, now))
        kept = sorted(set(names) - doomed)
        recent = [n for n in kept if now - engine.snap_time(n) < engine.DAY]
        self.assertEqual(len(recent), 24)
        month = [n for n in kept if engine.DAY <= now - engine.snap_time(n) < 30 * engine.DAY]
        days = {n[:10] for n in month}
        self.assertEqual(len(month), len(days), "one backup per day in the last month")
        old = [n for n in kept if now - engine.snap_time(n) >= 30 * engine.DAY]
        weeks = {dt.datetime.fromtimestamp(engine.snap_time(n)).isocalendar()[:2] for n in old}
        self.assertEqual(len(old), len(weeks), "one backup per week before that")
        # Thinning twice changes nothing more.
        self.assertEqual(engine.plan_thinning(kept, now), [])

    def test_latest_is_always_kept(self):
        now = time.time()
        names = [stamp(now - 400 * engine.DAY), stamp(now - 399 * engine.DAY)]
        self.assertEqual(engine.plan_thinning(names, now), [names[0]])

    def test_progress_line(self):
        p = engine.parse_progress("    123,456,789  45%   12.34MB/s    0:01:23 (xfr#12, to-chk=456/7890)")
        self.assertEqual(p["bytes"], 123456789)
        self.assertEqual(p["percent"], 45)
        self.assertEqual(p["filesLeft"], 456)
        self.assertEqual(p["filesTotal"], 7890)
        self.assertIsNone(engine.parse_progress("sending incremental file list"))


class EngineTestCase(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="chrono-test-")
        self.home = os.path.join(self.tmp, "home")
        self.dest = os.path.join(self.tmp, "disk")
        os.makedirs(self.home)
        os.makedirs(self.dest)
        self.env = dict(os.environ,
                        HOME=self.home,
                        XDG_DATA_HOME=os.path.join(self.home, ".local", "share"),
                        CHRONO_CONFIG_DIR=os.path.join(self.tmp, "config"),
                        CHRONO_STATE_DIR=os.path.join(self.tmp, "state"),
                        CHRONO_HOSTNAME="testbox",
                        CHRONO_NO_NOTIFY="1",
                        CHRONO_RESERVE_BYTES="0",
                        CHRONO_NO_LOCAL="1")
        self.write("Documents/report.txt", "first draft")
        self.write("Documents/notes.md", "notes")
        self.write("Pictures/cat.jpg", "meow" * 1000)
        self.write(".cache/big.bin", "x" * 10000)
        self.write(".config/app/settings.json", "{}")
        out = self.chrono("setup", self.dest, "--json")
        self.assertTrue(json.loads(out.stdout)["ok"], out.stdout + out.stderr)
        cfg = self.config()
        cfg["sources"] = [self.home]
        self.save_config(cfg)

    def tearDown(self):
        engine.make_dirs_writable(self.tmp)
        shutil.rmtree(self.tmp, ignore_errors=True)

    # helpers

    def write(self, rel, text):
        path = os.path.join(self.home, rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as f:
            f.write(text)
        return path

    def chrono(self, *args, check=True):
        res = subprocess.run([sys.executable, CHRONO] + list(args), env=self.env, capture_output=True, text=True,
                             timeout=120)
        if check and res.returncode not in (0,):
            self.fail("chrono %s exited %d\n%s\n%s" % (" ".join(args), res.returncode, res.stdout, res.stderr))
        return res

    def config(self):
        with open(os.path.join(self.env["CHRONO_CONFIG_DIR"], "config.json")) as f:
            return json.load(f)

    def save_config(self, cfg):
        with open(os.path.join(self.env["CHRONO_CONFIG_DIR"], "config.json"), "w") as f:
            json.dump(cfg, f)

    def state(self):
        with open(os.path.join(self.env["CHRONO_STATE_DIR"], "status.json")) as f:
            return json.load(f)

    @property
    def root(self):
        return os.path.join(self.dest, "ChronoBackups", "testbox")

    def snapshots(self):
        return engine.list_snapshots(self.root)

    def in_snap(self, name, rel):
        return os.path.join(self.root, name, self.home.lstrip("/"), rel)

    def backup(self):
        # Backups are named to the second.
        snaps = self.snapshots()
        if snaps and snaps[-1] >= time.strftime(engine.SNAP_FMT):
            time.sleep(1.1)
        self.chrono("backup")
        return self.snapshots()[-1]


class BackupTests(EngineTestCase):
    def test_first_backup_copies_everything_but_caches(self):
        name = self.backup()
        self.assertTrue(os.path.isfile(self.in_snap(name, "Documents/report.txt")))
        self.assertTrue(os.path.isfile(self.in_snap(name, ".config/app/settings.json")))
        self.assertFalse(os.path.exists(self.in_snap(name, ".cache")))
        state = self.state()
        self.assertEqual(state["lastAttemptResult"], "ok")
        self.assertEqual(state["lastSnapshot"], name)
        self.assertFalse(state["running"])
        self.assertEqual(state["snapshots"]["count"], 1)
        meta = json.loads(read(os.path.join(self.root, ".meta", name + ".json")))
        self.assertGreaterEqual(meta["files"], 4)

    def test_unchanged_files_are_hard_links(self):
        first = self.backup()
        self.write("Documents/report.txt", "second draft")
        os.unlink(os.path.join(self.home, "Documents/notes.md"))
        self.write("Documents/new.txt", "new")
        second = self.backup()
        a = os.stat(self.in_snap(first, "Pictures/cat.jpg"))
        b = os.stat(self.in_snap(second, "Pictures/cat.jpg"))
        self.assertEqual(a.st_ino, b.st_ino, "unchanged file shares its inode")
        self.assertNotEqual(os.stat(self.in_snap(first, "Documents/report.txt")).st_ino,
                            os.stat(self.in_snap(second, "Documents/report.txt")).st_ino)
        self.assertEqual(read(self.in_snap(first, "Documents/report.txt")), "first draft")
        self.assertEqual(read(self.in_snap(second, "Documents/report.txt")), "second draft")
        self.assertTrue(os.path.exists(self.in_snap(first, "Documents/notes.md")))
        self.assertFalse(os.path.exists(self.in_snap(second, "Documents/notes.md")))
        self.assertTrue(os.path.exists(self.in_snap(second, "Documents/new.txt")))

    def test_user_exclusions(self):
        self.chrono("exclude", "add", os.path.join(self.home, "Pictures"))
        name = self.backup()
        self.assertFalse(os.path.exists(self.in_snap(name, "Pictures")))
        self.assertIn("~/Pictures", self.config()["excludes"])

    def test_interrupted_backup_is_resumed(self):
        first = self.backup()
        partial = os.path.join(self.root, "2000-01-01-000000.inprogress")
        os.makedirs(os.path.join(partial, self.home.lstrip("/"), "Stale"))
        second = self.backup()
        self.assertFalse(any(n.endswith(".inprogress") for n in os.listdir(self.root)))
        self.assertEqual(self.snapshots(), [first, second])
        self.assertFalse(os.path.exists(self.in_snap(second, "Stale")), "files gone from the source are removed")

    def test_read_only_folders_can_be_deleted(self):
        ro = os.path.join(self.home, "go/pkg/mod/example@v1")
        os.makedirs(ro)
        with open(os.path.join(ro, "mod.go"), "w") as f:
            f.write("package x")
        os.chmod(ro, 0o555)
        os.chmod(os.path.dirname(ro), 0o555)
        first = self.backup()
        second = self.backup()
        self.chrono("delete", first)
        self.assertEqual(self.snapshots(), [second])
        # The shared file kept its permissions in the remaining backup.
        kept = self.in_snap(second, "go/pkg/mod/example@v1")
        self.assertEqual(os.stat(kept).st_mode & 0o777, 0o555)
        os.chmod(os.path.dirname(ro), 0o755)
        os.chmod(ro, 0o755)

    def test_full_disk_drops_oldest_but_keeps_latest(self):
        names = [self.backup() for _ in range(3)]
        self.env["CHRONO_RESERVE_BYTES"] = str(10 ** 18)
        newest = self.backup()
        self.assertEqual(self.snapshots(), [names[-1], newest])

    def test_not_configured_and_missing_destination(self):
        shutil.rmtree(self.dest)
        res = self.chrono("backup", check=False)
        self.assertEqual(res.returncode, engine.EXIT_UNAVAILABLE)
        self.assertEqual(self.state()["lastAttemptResult"], "path-missing")
        self.chrono("setup", "--none")
        res = self.chrono("backup", check=False)
        self.assertEqual(res.returncode, engine.EXIT_UNAVAILABLE)

    def test_tick_backs_up_only_when_due(self):
        self.chrono("tick")
        self.assertEqual(len(self.snapshots()), 1)
        self.chrono("tick")
        self.assertEqual(len(self.snapshots()), 1, "not due again within the hour")
        self.chrono("auto", "off")
        st = self.state()
        st["lastSuccessAt"] -= 7200
        with open(os.path.join(self.env["CHRONO_STATE_DIR"], "status.json"), "w") as f:
            json.dump(st, f)
        self.chrono("tick")
        self.assertEqual(len(self.snapshots()), 1, "automatic backups are off")

    def test_stop_leaves_a_resumable_backup(self):
        # Enough data that rsync is still copying when it is stopped.
        big = os.path.join(self.home, "Videos")
        os.makedirs(big)
        for i in range(40):
            with open(os.path.join(big, "clip%02d.bin" % i), "wb") as f:
                f.write(os.urandom(4 << 20))
        slow = dict(self.env, CHRONO_RSYNC_EXTRA="--bwlimit=4000")
        proc = subprocess.Popen([sys.executable, CHRONO, "backup"], env=slow,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        deadline = time.time() + 20
        while time.time() < deadline:
            if os.path.exists(self.root) and any(n.endswith(".inprogress") for n in os.listdir(self.root)):
                break
            time.sleep(0.05)
        time.sleep(0.3)
        proc.send_signal(signal.SIGTERM)
        proc.wait(timeout=30)
        state = self.state()
        if state["lastAttemptResult"] == "ok":
            self.skipTest("the backup finished before it could be stopped")
        self.assertEqual(state["lastAttemptResult"], "skipped")
        self.assertFalse(state["running"])
        self.assertTrue(any(n.endswith(".inprogress") for n in os.listdir(self.root)))
        self.assertEqual(self.snapshots(), [])
        name = self.backup()
        self.assertEqual(len(os.listdir(self.in_snap(name, "Videos"))), 40)


class RestoreTests(EngineTestCase):
    def test_restore_deleted_file(self):
        name = self.backup()
        path = os.path.join(self.home, "Documents/notes.md")
        os.unlink(path)
        out = json.loads(self.chrono("restore", name, path).stdout)
        self.assertTrue(out["ok"])
        self.assertEqual(read(path), "notes")
        # A restored file is a copy, never a link into the backup.
        self.assertNotEqual(os.stat(path).st_ino, os.stat(self.in_snap(name, "Documents/notes.md")).st_ino)

    def test_conflict_keep_both_and_replace(self):
        name = self.backup()
        path = self.write("Documents/report.txt", "rewritten")
        res = self.chrono("restore", name, path, check=False)
        self.assertEqual(res.returncode, engine.EXIT_CONFLICT)
        self.assertTrue(json.loads(res.stdout)["conflict"])
        out = json.loads(self.chrono("restore", name, path, "--mode", "keep-both").stdout)
        self.assertNotEqual(out["restored"], path)
        self.assertTrue(os.path.basename(out["restored"]).startswith("report ("))
        self.assertEqual(read(out["restored"]), "first draft")
        self.assertEqual(read(path), "rewritten")
        out = json.loads(self.chrono("restore", name, path, "--mode", "replace").stdout)
        self.assertEqual(out["restored"], path)
        self.assertEqual(read(path), "first draft")
        trashed = os.listdir(os.path.join(self.home, ".local/share/Trash/files"))
        self.assertIn("report.txt", trashed)

    def leftovers(self, folder):
        return [n for n in os.listdir(folder) if n.startswith(".chrono-restore-")]

    def test_partial_restore_changes_nothing(self):
        name = self.backup()
        unreadable = self.in_snap(name, "Documents/notes.md")
        os.chmod(unreadable, 0)
        self.write("Documents/report.txt", "rewritten")
        res = self.chrono("restore", name, os.path.join(self.home, "Documents"), "--mode", "replace", check=False)
        self.assertEqual(res.returncode, 1)
        out = json.loads(res.stdout)
        self.assertFalse(out["ok"])
        self.assertIn("nothing was changed", out["error"])
        # The current folder stays as it was, nothing went to the trash, and no half copy is left behind.
        self.assertEqual(read(os.path.join(self.home, "Documents/report.txt")), "rewritten")
        self.assertFalse(os.path.exists(os.path.join(self.home, ".local/share/Trash/files/Documents")))
        self.assertEqual(self.leftovers(self.home), [])

    def test_replace_folder_swaps_it_whole(self):
        name = self.backup()
        self.write("Documents/report.txt", "rewritten")
        self.write("Documents/new.txt", "new")
        out = json.loads(self.chrono("restore", name, os.path.join(self.home, "Documents"), "--mode", "replace").stdout)
        self.assertTrue(out["ok"])
        self.assertEqual(sorted(os.listdir(os.path.join(self.home, "Documents"))), ["notes.md", "report.txt"])
        self.assertEqual(read(os.path.join(self.home, "Documents/report.txt")), "first draft")
        trashed = os.path.join(self.home, ".local/share/Trash/files/Documents")
        self.assertEqual(read(os.path.join(trashed, "new.txt")), "new")
        self.assertEqual(self.leftovers(self.home), [])

    # Something changes at the destination while the copy is being made: the
    # engine runs in this process, and `arrive` runs as soon as rsync is done.

    def restore_racing(self, name, path, arrive, **kw):
        saved = {k: getattr(engine, k) for k in ("run", "notify", "HOSTNAME", "HOME")}
        real_run = engine.run

        def run(cmd, timeout=30, check=False):
            res = real_run(cmd, timeout=timeout, check=check)
            if cmd[0] == "rsync":
                arrive()
            return res

        engine.run, engine.notify, engine.HOSTNAME, engine.HOME = run, lambda *a, **k: None, "testbox", self.home
        try:
            with mock.patch.dict(os.environ, {k: self.env[k] for k in ("HOME", "XDG_DATA_HOME", "CHRONO_NO_LOCAL")}), \
                    contextlib.redirect_stderr(io.StringIO()):
                return engine.restore(self.config(), name, path, **kw)
        finally:
            for k, v in saved.items():
                setattr(engine, k, v)

    def trash_is_empty(self):
        files = os.path.join(self.home, ".local/share/Trash/files")
        return not os.path.isdir(files) or os.listdir(files) == []

    def test_ask_never_overwrites_what_arrives_during_the_restore(self):
        name = self.backup()
        path = os.path.join(self.home, "Documents/notes.md")
        os.unlink(path)
        out, code = self.restore_racing(name, path, lambda: self.write("Documents/notes.md", "written meanwhile"))
        self.assertEqual(code, engine.EXIT_CONFLICT)
        self.assertTrue(out["conflict"])
        self.assertEqual(out["fingerprint"], engine.fingerprint(path))
        self.assertEqual(read(path), "written meanwhile")
        self.assertEqual(self.leftovers(os.path.dirname(path)), [])

    def test_keep_both_takes_another_name_when_one_is_taken_meanwhile(self):
        name = self.backup()
        path = self.write("Documents/report.txt", "rewritten")
        label = dt.datetime.fromtimestamp(engine.snap_time(name)).strftime("%Y-%m-%d %H.%M")
        taken = engine.unique_name(path, label)
        out, code = self.restore_racing(name, path, lambda: self.write("Documents/" + os.path.basename(taken), "mine"),
                                        mode="keep-both")
        self.assertEqual(code, 0, out)
        self.assertNotIn(out["restored"], (path, taken))
        self.assertEqual(read(out["restored"]), "first draft")
        self.assertEqual(read(taken), "mine")
        self.assertEqual(read(path), "rewritten")

    def test_replace_leaves_an_item_that_changed_during_the_restore(self):
        name = self.backup()
        path = self.write("Documents/report.txt", "rewritten")
        out, code = self.restore_racing(name, path, lambda: self.write("Documents/report.txt", "edited meanwhile"),
                                        mode="replace")
        self.assertEqual(code, engine.EXIT_CONFLICT)
        self.assertEqual(read(path), "edited meanwhile")
        self.assertTrue(self.trash_is_empty())

    def test_replace_leaves_an_item_that_changed_since_it_was_confirmed(self):
        name = self.backup()
        path = self.write("Documents/report.txt", "rewritten")
        seen = json.loads(self.chrono("restore", name, path, check=False).stdout)["fingerprint"]
        self.write("Documents/report.txt", "edited after the question")
        res = self.chrono("restore", name, path, "--mode", "replace", "--expect", seen, check=False)
        self.assertEqual(res.returncode, engine.EXIT_CONFLICT)
        self.assertEqual(read(path), "edited after the question")
        self.assertTrue(self.trash_is_empty())
        # Confirming what is there now replaces it.
        now = json.loads(res.stdout)["fingerprint"]
        out = json.loads(self.chrono("restore", name, path, "--mode", "replace", "--expect", now).stdout)
        self.assertTrue(out["ok"])
        self.assertEqual(read(path), "first draft")

    def replace_during_capture(self, blocked=False):
        name = self.backup()
        path = self.write("Documents/report.txt", "confirmed")
        original = path + ".original"
        rename = engine.rename_no_replace

        def race(src, dst, **fds):
            if src == os.path.basename(path) and dst == "previous":
                os.rename(path, original)
                self.write("Documents/report.txt", "unconfirmed")
                rename(src, dst, **fds)
                if blocked:
                    self.write("Documents/report.txt", "arrived after capture")
            else:
                rename(src, dst, **fds)

        engine.rename_no_replace = race
        try:
            out, code = self.restore_racing(name, path, lambda: None, mode="replace")
        finally:
            engine.rename_no_replace = rename
        self.assertTrue(self.trash_is_empty())
        self.assertEqual(read(original), "confirmed")
        return path, out, code

    def test_replace_checks_the_item_actually_moved(self):
        path, out, code = self.replace_during_capture()
        self.assertEqual(code, engine.EXIT_CONFLICT)
        self.assertEqual(out["fingerprint"], engine.fingerprint(path))
        self.assertEqual(read(path), "unconfirmed")
        self.assertEqual(self.leftovers(os.path.dirname(path)), [])

    def test_replace_keeps_unconfirmed_item_when_rollback_is_blocked(self):
        path, out, code = self.replace_during_capture(blocked=True)
        self.assertEqual(code, 1)
        self.assertEqual(read(path), "arrived after capture")
        parent = os.path.dirname(path)
        stage, = self.leftovers(parent)
        held = os.path.join(parent, stage, "previous")
        self.assertIn(held, out["error"])
        self.assertEqual(read(held), "unconfirmed")

    def test_replace_puts_back_confirmed_item_if_trash_cannot_be_reached_atomically(self):
        name = self.backup()
        path = self.write("Documents/report.txt", "confirmed")
        rename = engine.rename_no_replace

        def cross_device(src, dst, **fds):
            target = os.readlink("/proc/self/fd/%d" % fds["dst_dir_fd"])
            if target.endswith("/Trash/files"):
                raise OSError(engine.errno.EXDEV, os.strerror(engine.errno.EXDEV))
            rename(src, dst, **fds)

        engine.rename_no_replace = cross_device
        try:
            with mock.patch.object(engine, "volume_topdir", side_effect=OSError(engine.errno.EACCES, "no volume trash")):
                out, code = self.restore_racing(name, path, lambda: None, mode="replace")
        finally:
            engine.rename_no_replace = rename
        self.assertEqual(code, 1, out)
        self.assertEqual(read(path), "confirmed")
        self.assertTrue(self.trash_is_empty())
        self.assertEqual(self.leftovers(os.path.dirname(path)), [])

    def test_replace_sends_external_destination_to_volume_trash(self):
        name = self.backup()
        source = os.path.join(self.home, "Documents", "report.txt")
        volume = os.path.join(self.tmp, "volume")
        folder = os.path.join(volume, "Work files")
        destination = os.path.join(folder, "report.txt")
        os.makedirs(folder)
        with open(destination, "w") as f:
            f.write("external original")
        with mock.patch.object(engine, "existing_device", return_value=-1), \
                mock.patch.object(engine, "mount_info", return_value={"target": volume}):
            out, code = self.restore_racing(name, source, lambda: None, to_dir=folder, mode="replace",
                                            expect=engine.fingerprint(destination))
        self.assertEqual(code, 0, out)
        self.assertEqual(read(destination), "first draft")
        self.assertTrue(self.trash_is_empty())
        trash = os.path.join(volume, ".Trash-%d" % os.getuid())
        self.assertEqual(read(os.path.join(trash, "files", "report.txt")), "external original")
        self.assertIn("Path=Work%20files/report.txt\n", read(os.path.join(trash, "info", "report.txt.trashinfo")))

    def test_restore_folder_elsewhere(self):
        name = self.backup()
        target = os.path.join(self.tmp, "restored")
        os.makedirs(target)
        out = json.loads(self.chrono("restore", name, os.path.join(self.home, "Documents"), "--to", target).stdout)
        self.assertTrue(out["ok"])
        self.assertEqual(sorted(os.listdir(os.path.join(target, "Documents"))), ["notes.md", "report.txt"])

    def test_versions_finds_changes(self):
        path = os.path.join(self.home, "Documents/report.txt")
        self.backup()                    # v1 "first draft"
        self.backup()                    # still v1
        self.write("Documents/report.txt", "v2 longer text")
        self.backup()                    # v2
        self.write("Documents/report.txt", "v3 is the newest one")
        out = json.loads(self.chrono("versions", path).stdout)
        # [now=v3, v2, v1, v1]: v2 starts at 1 and v1 at 2.
        self.assertEqual(out["count"], 4)
        self.assertEqual(out["changes"], [1, 2])

    def test_list_json(self):
        a = self.backup()
        b = self.backup()
        out = json.loads(self.chrono("list", "--json").stdout)
        self.assertEqual([s["id"] for s in out["snapshots"]], [b, a])
        entry = out["snapshots"][0]
        self.assertEqual(engine.path_in(entry, os.path.join(self.home, "Documents")),
                         self.in_snap(b, "Documents"))


class TrashTests(unittest.TestCase):
    """The trash round trip a replacing restore relies on to undo itself."""

    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="chrono-trash-")
        env = mock.patch.dict(os.environ, HOME=self.tmp, XDG_DATA_HOME=os.path.join(self.tmp, ".local", "share"))
        env.start()
        self.addCleanup(env.stop)
        self.dirs = contextlib.ExitStack()
        self.addCleanup(self.dirs.close)

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def test_home_trash_reads_current_environment(self):
        with mock.patch.dict(os.environ, XDG_DATA_HOME=os.path.join(self.tmp, "data")):
            self.assertEqual(engine.home_trash(), os.path.join(self.tmp, "data", "Trash"))
        for data in ("", "relative/path"):
            with mock.patch.dict(os.environ, HOME=os.path.join(self.tmp, "other"), XDG_DATA_HOME=data):
                self.assertEqual(engine.home_trash(), os.path.join(self.tmp, "other", ".local", "share", "Trash"))

    def move(self, path):
        self.parent_fd = engine.open_directory(self.dirs, os.path.dirname(path))
        return engine.move_to_trash(self.dirs, os.path.basename(path), self.parent_fd, path)

    def put_back(self, path, trashed):
        return engine.put_back(os.path.basename(path), trashed, dir_fd=self.parent_fd)

    def trash_paths(self, trashed):
        return tuple(os.path.join(os.readlink("/proc/self/fd/%d" % fd), name) for name, fd in trashed)

    def test_put_back_undoes_move_to_trash(self):
        path = os.path.join(self.tmp, "Documents", "report.txt")
        os.makedirs(os.path.dirname(path))
        with open(path, "w") as f:
            f.write("draft")
        trashed = self.move(path)
        self.assertFalse(os.path.exists(path))
        self.assertIn("Path=" + path + "\n", read(self.trash_paths(trashed)[1]))
        self.assertTrue(self.put_back(path, trashed))
        self.assertEqual(read(path), "draft")
        self.assertEqual(os.listdir(os.path.join(self.tmp, ".local/share/Trash/info")), [])

    def test_put_back_never_overwrites(self):
        path = os.path.join(self.tmp, "a.txt")
        with open(path, "w") as f:
            f.write("old")
        trashed = self.move(path)
        with open(path, "w") as f:
            f.write("something new")
        self.assertFalse(self.put_back(path, trashed))
        self.assertEqual(read(path), "something new")
        self.assertFalse(self.put_back(path, None))

    def trash_on_volume(self, volume):
        path = os.path.join(volume, "original.txt")
        with open(path, "w") as f:
            f.write("original")
        with mock.patch.object(engine, "existing_device", return_value=-1), \
                mock.patch.object(engine, "mount_info", return_value={"target": volume}):
            trashed = self.move(path)
        return path, trashed

    def test_volume_trash_uses_sticky_shared_directory_and_can_put_back(self):
        volume = os.path.join(self.tmp, "volume")
        shared = os.path.join(volume, ".Trash")
        os.makedirs(shared)
        os.chmod(shared, 0o1777)
        path, trashed = self.trash_on_volume(volume)
        private = os.path.join(shared, str(os.getuid()))
        target, info = self.trash_paths(trashed)
        self.assertEqual(target, os.path.join(private, "files", "original.txt"))
        self.assertEqual(os.stat(private).st_mode & 0o777, 0o700)
        self.assertIn("Path=original.txt\n", read(info))
        self.assertTrue(self.put_back(path, trashed))
        self.assertEqual(read(path), "original")
        self.assertFalse(os.path.lexists(info))

    def test_volume_trash_falls_back_when_shared_trash_is_unsafe(self):
        for unsafe in ("symlink", "nonsticky", "public-user-dir", "symlink-files", "symlink-info"):
            with self.subTest(unsafe=unsafe):
                volume = os.path.join(self.tmp, unsafe)
                os.mkdir(volume)
                shared = os.path.join(volume, ".Trash")
                if unsafe == "symlink":
                    outside = os.path.join(self.tmp, "outside")
                    os.mkdir(outside)
                    os.chmod(outside, 0o1777)
                    os.symlink(outside, shared)
                else:
                    os.mkdir(shared)
                    if unsafe != "nonsticky":
                        os.chmod(shared, 0o1777)
                        user_dir = os.path.join(shared, str(os.getuid()))
                        os.mkdir(user_dir)
                        if unsafe == "public-user-dir":
                            os.chmod(user_dir, 0o755)
                        else:
                            outside = os.path.join(volume, "outside")
                            os.mkdir(outside, 0o700)
                            os.symlink(outside, os.path.join(user_dir, unsafe.removeprefix("symlink-")))
                _, trashed = self.trash_on_volume(volume)
                private = os.path.join(volume, ".Trash-%d" % os.getuid())
                self.assertEqual(self.trash_paths(trashed)[0], os.path.join(private, "files", "original.txt"))
                self.assertEqual(os.stat(private).st_mode & 0o777, 0o700)

    def test_volume_trash_and_rollback_use_fds_after_ancestor_swap(self):
        volume = os.path.join(self.tmp, "volume")
        shared = os.path.join(volume, ".Trash")
        moved = shared + "-moved"
        outside = os.path.join(self.tmp, "outside")
        uid = str(os.getuid())
        os.makedirs(shared)
        os.chmod(shared, 0o1777)
        for component in ("files", "info"):
            os.makedirs(os.path.join(outside, uid, component))
        real_open = os.open
        real_rename = engine.rename_no_replace
        opened = []
        renamed = []

        def swap(name, flags, *args, dir_fd=None):
            if isinstance(name, str) and name.endswith(".trashinfo"):
                self.assertIsNotNone(dir_fd)
                self.assertEqual(name, os.path.basename(name))
                self.assertTrue(flags & os.O_NOFOLLOW)
                self.assertTrue(flags & os.O_EXCL)
                os.rename(shared, moved)
                os.symlink(outside, shared)
            opened.append((name, flags, dir_fd))
            return real_open(name, flags, *args, dir_fd=dir_fd)

        def rename(src, dst, *, src_dir_fd, dst_dir_fd):
            self.assertEqual(src, os.path.basename(src))
            self.assertEqual(dst, os.path.basename(dst))
            renamed.append(tuple(os.readlink("/proc/self/fd/%d" % fd) for fd in (src_dir_fd, dst_dir_fd)))
            real_rename(src, dst, src_dir_fd=src_dir_fd, dst_dir_fd=dst_dir_fd)

        with mock.patch.object(engine.os, "open", side_effect=swap), \
                mock.patch.object(engine, "rename_no_replace", side_effect=rename):
            path, trashed = self.trash_on_volume(volume)
            target, info = self.trash_paths(trashed)
            self.assertEqual(read(target), "original")
            self.assertIn("Path=original.txt\n", read(info))
            self.assertTrue(self.put_back(path, trashed))
        for name in (".Trash", uid, "files", "info"):
            self.assertTrue(any(n == name and fd is not None and flags & os.O_NOFOLLOW and flags & os.O_DIRECTORY
                                for n, flags, fd in opened), name)
        files = os.path.join(moved, uid, "files")
        self.assertEqual(renamed, [(volume, files), (files, volume)])
        self.assertEqual(read(path), "original")
        self.assertFalse(os.path.lexists(info))
        for component in ("files", "info"):
            self.assertEqual(os.listdir(os.path.join(outside, uid, component)), [])

class PlaceTests(unittest.TestCase):
    """Putting a restored copy in place without ever replacing anything,
    with renameat2 and on filesystems without it."""

    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="chrono-place-")
        self.saved = engine._renameat2

    def tearDown(self):
        engine._renameat2 = self.saved
        shutil.rmtree(self.tmp, ignore_errors=True)

    def check(self):
        src = os.path.join(self.tmp, "src.txt")
        dst = os.path.join(self.tmp, "dst.txt")
        with open(src, "w") as f:
            f.write("restored")
        with open(dst, "w") as f:
            f.write("theirs")
        with self.assertRaises(FileExistsError):
            engine.place_no_replace(src, dst)
        self.assertEqual((read(src), read(dst)), ("restored", "theirs"))
        os.unlink(dst)
        engine.place_no_replace(src, dst)
        self.assertEqual(read(dst), "restored")
        self.assertFalse(os.path.exists(src))

    def test_with_renameat2(self):
        self.assertIsNotNone(engine._renameat2())
        self.check()
        folder = os.path.join(self.tmp, "folder")
        os.makedirs(os.path.join(folder, "inside"))
        taken = os.path.join(self.tmp, "taken")
        os.mkdir(taken)  # even an empty folder is never replaced
        with self.assertRaises(FileExistsError):
            engine.place_no_replace(folder, taken)
        engine.place_no_replace(folder, os.path.join(self.tmp, "free"))
        self.assertTrue(os.path.isdir(os.path.join(self.tmp, "free", "inside")))

    def test_without_renameat2(self):
        engine._renameat2 = lambda: None
        self.check()
        folder = os.path.join(self.tmp, "folder")
        os.makedirs(os.path.join(folder, "inside"))
        free = os.path.join(self.tmp, "free")
        taken = os.path.join(self.tmp, "taken")
        os.mkdir(taken)
        inode = os.stat(taken).st_ino
        for dst in (free, taken):
            with self.assertRaises(OSError) as raised:
                engine.place_no_replace(folder, dst)
            self.assertEqual(raised.exception.errno, engine.errno.EOPNOTSUPP)
        self.assertFalse(os.path.lexists(free))
        self.assertEqual(os.stat(taken).st_ino, inode)
        self.assertTrue(os.path.isdir(os.path.join(folder, "inside")))


class LocalSnapshotTests(unittest.TestCase):
    """snapper's JSON, as `snapper --jsonout -c home list` prints it."""

    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="chrono-local-")
        self.saved = (engine.snapper_json, engine.local_subvolume)
        for n in (3, 4):
            os.makedirs(os.path.join(self.tmp, ".snapshots", str(n), "snapshot", "you"))
        listing = {"home": [
            {"number": 0, "date": "", "description": "current"},
            {"number": 3, "date": "2026-12-08 13:00:01", "description": "timeline"},
            {"number": 4, "date": "2026-12-08 14:00:02", "description": "timeline"},
            {"number": 5, "date": "2026-12-08 15:00:00", "description": "unreadable"},
        ]}
        engine.snapper_json = lambda args, timeout=20: listing if args[0] == "list" else {"SUBVOLUME": self.tmp}
        engine.local_subvolume = lambda: self.tmp
        self.owned = True
        engine.owns_local_config = lambda: self.owned

    def tearDown(self):
        engine.snapper_json, engine.local_subvolume = self.saved
        engine.owns_local_config = OWNS_LOCAL_CONFIG
        shutil.rmtree(self.tmp, ignore_errors=True)

    def test_readable_snapshots_become_entries(self):
        entries = engine.local_entries()
        self.assertEqual([e["id"] for e in entries], ["local-3", "local-4"])
        e = entries[1]
        self.assertEqual(e["kind"], "local")
        self.assertEqual(engine.path_in(e, self.tmp + "/you/notes.txt"),
                         os.path.join(self.tmp, ".snapshots", "4", "snapshot", "you", "notes.txt"))
        self.assertEqual(dt.datetime.fromtimestamp(e["time"]).strftime("%H:%M"), "14:00")

    def test_a_config_chrono_did_not_make_is_not_shown(self):
        self.owned = False
        self.assertEqual(engine.local_entries(), [])


class LocalSnapperTests(unittest.TestCase):
    """Turning local snapshots on and off, with every command recorded instead
    of run. Omarchy's own "root" config is there from the start; snapper's
    timeline timer is off and its cleanup timer on, as Omarchy leaves them."""

    def setUp(self):
        self.calls = []
        self.saved = {k: getattr(engine, k) for k in ("run", "local_subvolume", "local_entries", "confirm_delete",
                                                       "local_status", "update_state", "mount_info", "CONFIG_DIR")}
        self.tmp = tempfile.mkdtemp(prefix="chrono-local-")
        engine.CONFIG_DIR = self.tmp
        self.configs = [("root", "/")]
        self.settings = {"root": {"TIMELINE_CREATE": "no", "NUMBER_CLEANUP": "yes"}}
        self.timers = {"snapper-timeline.timer": ("disabled", "inactive"),
                       "snapper-cleanup.timer": ("enabled", "active")}
        # The btrfs UUID of each .snapshots subvolume; create-config makes a new one.
        self.uuids = {}
        self.next_uuid = "uuid-1"
        self.failing = set()

        def fake_run(cmd, timeout=30, check=False):
            self.calls.append(cmd)
            line = " ".join(cmd[1:] if cmd[0] == "sudo" else cmd)
            if line in self.failing:
                if check:
                    raise RuntimeError(line + " failed")
                return subprocess.CompletedProcess(cmd, 1, "", "failed")
            out = ""
            if cmd[-1] == "list-configs":
                out = "config,subvolume\n" + "".join("%s,%s\n" % c for c in self.configs)
            elif cmd[-1] == "get-config":
                out = json.dumps(self.settings.get(cmd[cmd.index("-c") + 1], {}))
            elif cmd[:2] == ["systemctl", "is-enabled"]:
                out = self.timers[cmd[-1]][0] + "\n"
            elif cmd[:2] == ["systemctl", "is-active"]:
                out = self.timers[cmd[-1]][1] + "\n"
            elif cmd[-2] == "create-config" and self.next_uuid:
                self.uuids[os.path.join(cmd[-1], ".snapshots")] = self.next_uuid
            elif cmd[1:4] == ["btrfs", "subvolume", "show"]:
                if cmd[-1] not in self.uuids:
                    return subprocess.CompletedProcess(cmd, 1, "", "not a subvolume")
                out = "Name: \t.snapshots\nUUID: \t%s\nParent UUID: \t-\n" % self.uuids[cmd[-1]]
            return subprocess.CompletedProcess(cmd, 0, out, "")

        engine.run = fake_run
        engine.mount_info = lambda path: {"fstype": "btrfs", "target": "/home"}
        engine.local_subvolume = lambda: "/home"
        engine.local_entries = lambda: [{"id": "local-%d" % n} for n in range(3)]
        engine.local_status = lambda: {"available": True, "enabled": False}
        engine.update_state = lambda **kw: {}
        self.answer = None
        engine.confirm_delete = lambda count: self.answer

    def tearDown(self):
        for k, v in self.saved.items():
            setattr(engine, k, v)
        shutil.rmtree(self.tmp, ignore_errors=True)

    def commands(self):
        """The commands that change something, without sudo."""
        looks = (["systemctl", "is-enabled"], ["systemctl", "is-active"])
        return [" ".join(c[1:]) if c[0] == "sudo" else " ".join(c) for c in self.calls
                if c[-1] not in ("list-configs", "get-config") and c[:2] not in looks
                and c[1:4] != ["btrfs", "subvolume", "show"]]

    def set_up_by_chrono(self, timers=None, before=("root",)):
        """As `chrono local enable` leaves things: its own config, recorded."""
        if timers is None:
            timers = {"snapper-timeline.timer": {"enabled": False, "active": False}}
        engine.save_local_record({"config": "home", "subvolume": "/home", "snapshotsUuid": "uuid-1",
                                  "configsBefore": list(before), "timers": timers})
        self.configs.append(("home", "/home"))
        self.uuids["/home/.snapshots"] = "uuid-1"

    def set_up_legacy_record(self):
        self.set_up_by_chrono()
        record = engine.load_local_record()
        del record["snapshotsUuid"]
        engine.save_local_record(record)
        return record

    def test_legacy_recovery_preserves_timer_state_until_disable(self):
        legacy = self.set_up_legacy_record()
        with contextlib.redirect_stderr(io.StringIO()) as err:
            self.assertEqual(engine.main(["local", "disable", "--keep"]), 1)
        self.assertIn("chrono local adopt-legacy", err.getvalue())
        self.assertEqual(engine.load_local_record(), legacy)
        self.assertEqual(self.commands(), [])

        self.assertEqual(engine.main(["local", "adopt-legacy"]), 0)
        self.assertEqual(engine.load_local_record(), dict(legacy, snapshotsUuid="uuid-1"))
        self.assertEqual(self.commands(), [])
        self.assertEqual(engine.main(["local", "disable", "--keep"]), 0)
        self.assertEqual(self.commands(), ["snapper -c home set-config TIMELINE_CREATE=no",
                                           "systemctl disable --now snapper-timeline.timer"])
        self.assertEqual(engine.load_local_record()["timers"], {})

    def test_legacy_adoption_refuses_missing_uuid_or_wrong_subvolume(self):
        legacy = self.set_up_legacy_record()
        self.uuids.clear()
        self.assertEqual(engine.main(["local", "adopt-legacy"]), 1)
        self.configs[-1] = ("home", "/srv")
        self.uuids["/srv/.snapshots"] = "another-uuid"
        self.assertEqual(engine.main(["local", "adopt-legacy"]), 1)
        self.assertEqual(engine.load_local_record(), legacy)
        self.assertEqual(self.commands(), [])

    def test_legacy_adoption_cannot_override_a_recorded_uuid(self):
        self.set_up_by_chrono()
        self.uuids["/home/.snapshots"] = "another-uuid"
        record = engine.load_local_record()
        self.assertEqual(engine.main(["local", "adopt-legacy"]), 1)
        self.assertEqual(engine.load_local_record(), record)
        self.assertEqual(self.commands(), [])

    def test_legacy_record_with_unreadable_config_keeps_pending_timers(self):
        legacy = self.set_up_legacy_record()
        engine.local_subvolume = lambda: None
        self.assertEqual(engine.main(["local", "disable"]), 1)
        self.assertEqual(engine.load_local_record(), legacy)
        self.assertEqual(self.commands(), [])

    def test_refuses_a_config_made_again_under_the_same_name(self):
        self.set_up_by_chrono()
        self.uuids["/home/.snapshots"] = "uuid-2"  # deleted and created again by something else
        self.answer = True
        self.assertEqual(engine.main(["local", "disable", "--delete"]), 1)
        self.assertEqual(self.commands(), [])
        self.assertEqual(engine.main(["local", "enable"]), 1)
        self.assertEqual(self.commands(), [])

    def test_refuses_a_config_now_on_another_subvolume(self):
        self.set_up_by_chrono()
        self.configs[-1] = ("home", "/srv")
        self.assertEqual(engine.main(["local", "disable", "--delete"]), 1)
        self.assertEqual(self.commands(), [])

    def test_enable_takes_back_a_config_it_cannot_identify(self):
        self.next_uuid = None  # no .snapshots subvolume to read an ID from
        self.assertEqual(engine.main(["local", "enable"]), 1)
        self.assertEqual(self.commands(), ["snapper -c home create-config /home", "snapper -c home delete-config"])
        self.assertEqual(engine.load_local_record(), {})

    def test_a_timer_that_fails_stays_recorded_until_it_is_put_back(self):
        self.set_up_by_chrono()
        self.failing.add("systemctl disable --now snapper-timeline.timer")
        self.assertEqual(engine.main(["local", "disable", "--delete"]), 1)
        self.assertIn("snapper -c home delete-config", self.commands())
        record = engine.load_local_record()
        self.assertNotIn("config", record)
        self.assertEqual(record["timers"], {"snapper-timeline.timer": {"enabled": False, "active": False}})
        # The config is gone; turning local snapshots off again finishes the job.
        self.failing.clear()
        self.calls.clear()
        engine.local_subvolume = lambda: None
        self.assertEqual(engine.main(["local", "disable"]), 0)
        self.assertEqual(self.commands(), ["systemctl disable --now snapper-timeline.timer"])
        self.assertEqual(engine.load_local_record(), {})

    def test_enable_makes_its_own_config_and_turns_on_only_what_is_off(self):
        self.assertEqual(engine.main(["local", "enable"]), 0)
        cmds = self.commands()
        self.assertEqual(cmds[0], "snapper -c home create-config /home")
        self.assertTrue(cmds[1].startswith("snapper -c home set-config TIMELINE_CREATE=yes"))
        self.assertIn("systemctl enable --now snapper-timeline.timer", cmds)
        self.assertNotIn("systemctl enable --now snapper-cleanup.timer", cmds)
        record = engine.load_local_record()
        self.assertEqual(record["config"], "home")
        self.assertEqual(record["configsBefore"], ["root"])
        self.assertEqual(record["snapshotsUuid"], "uuid-1")
        self.assertEqual(record["timers"], {"snapper-timeline.timer": {"enabled": False, "active": False}})

    def test_enable_refuses_a_config_it_did_not_make(self):
        self.configs.append(("home", "/home"))
        self.assertEqual(engine.main(["local", "enable"]), 1)
        self.assertEqual(self.commands(), [])
        self.assertEqual(engine.load_local_record(), {})

    def test_enable_refuses_a_home_another_config_covers(self):
        self.configs.append(("mine", "/home"))
        self.assertEqual(engine.main(["local", "enable"]), 1)
        self.assertEqual(self.commands(), [])

    def test_enable_again_keeps_the_first_record_of_the_timers(self):
        self.set_up_by_chrono()
        self.timers["snapper-timeline.timer"] = ("enabled", "active")
        self.assertEqual(engine.main(["local", "enable"]), 0)
        self.assertNotIn("snapper -c home create-config /home", self.commands())
        self.assertEqual(engine.load_local_record()["timers"],
                         {"snapper-timeline.timer": {"enabled": False, "active": False}})

    def test_keep_stops_new_snapshots_and_puts_timers_back(self):
        self.set_up_by_chrono()
        self.answer = False
        self.assertEqual(engine.main(["local", "disable"]), 0)
        self.assertEqual(self.commands(), ["snapper -c home set-config TIMELINE_CREATE=no",
                                           "systemctl disable --now snapper-timeline.timer"])
        record = engine.load_local_record()
        self.assertEqual((record["config"], record["timers"]), ("home", {}))

    def test_delete_removes_config_and_puts_timers_back(self):
        self.set_up_by_chrono()
        self.answer = True
        self.assertEqual(engine.main(["local", "disable"]), 0)
        self.assertEqual(self.commands(), ["snapper -c home delete-config",
                                           "systemctl disable --now snapper-timeline.timer"])
        self.assertEqual(engine.load_local_record(), {})

    def test_timers_that_were_on_stay_on(self):
        self.set_up_by_chrono(timers={})
        engine.main(["local", "disable", "--delete"])
        self.assertEqual(self.commands(), ["snapper -c home delete-config"])

    def test_timer_stays_when_a_newer_config_uses_it(self):
        self.set_up_by_chrono()
        self.configs.append(("work", "/srv"))
        self.settings["work"] = {"TIMELINE_CREATE": "yes"}
        engine.main(["local", "disable", "--delete"])
        self.assertEqual(self.commands(), ["snapper -c home delete-config"])

    def test_refuses_to_turn_off_a_config_it_did_not_make(self):
        self.configs.append(("home", "/home"))
        self.answer = True
        self.assertEqual(engine.main(["local", "disable", "--delete"]), 1)
        self.assertEqual(self.commands(), [])

    def test_flags_skip_the_question(self):
        self.set_up_by_chrono()
        self.answer = True  # would delete if it were asked
        engine.main(["local", "disable", "--keep"])
        self.assertEqual(self.commands()[0], "snapper -c home set-config TIMELINE_CREATE=no")
        self.calls.clear()
        self.answer = False
        engine.main(["local", "disable", "--delete"])
        self.assertIn("snapper -c home delete-config", self.commands())

    def test_no_terminal_keeps_them(self):
        self.set_up_by_chrono()
        self.answer = None
        engine.main(["local", "disable"])
        self.assertEqual(self.commands()[0], "snapper -c home set-config TIMELINE_CREATE=no")
        self.assertNotIn("snapper -c home delete-config", self.commands())

    def test_not_set_up(self):
        engine.local_subvolume = lambda: None
        self.assertEqual(engine.main(["local", "disable"]), 0)
        self.assertEqual(self.calls, [])


class LanguageTests(unittest.TestCase):
    """The engine's words come from the plugin's i18n catalogs, in the
    language picked under Setup > Region > Language, as the bar's do."""

    def setUp(self):
        self.saved = engine.LANGUAGE_FILE
        self.tmp = tempfile.mkdtemp(prefix="chrono-lang-")
        engine.LANGUAGE_FILE = os.path.join(self.tmp, "language")

    def tearDown(self):
        engine.LANGUAGE_FILE = self.saved
        shutil.rmtree(self.tmp, ignore_errors=True)

    def use(self, code):
        with open(engine.LANGUAGE_FILE, "w") as f:
            f.write(code + "\n")

    def test_follows_the_omarchy_language(self):
        self.use("zh-CN")
        self.assertEqual(engine.msg("cli.auto.off"), "自动备份已关闭。")
        self.use("en")
        self.assertEqual(engine.msg("cli.auto.off"), "Automatic backups are off.")

    def test_untranslated_languages_fall_back_to_english(self):
        for code in ("da", "zh-TW", "", "not a code"):
            self.use(code)
            self.assertEqual(engine.msg("cli.auto.off"), "Automatic backups are off.", code)
        os.remove(engine.LANGUAGE_FILE)
        self.assertEqual(engine.language(), "en")

    def test_holes_and_plurals(self):
        self.use("en")
        self.assertEqual(engine.msg("cli.notify.overdue.title", 1, count=1), "No backup for 1 day")
        self.assertEqual(engine.msg("cli.notify.overdue.title", 12, count=12), "No backup for 12 days")
        self.assertEqual(engine.msg("cli.status.backingUp", 40), "backing up, 40%")
        self.assertEqual(engine.msg("no.such.key"), "no.such.key")
        self.use("zh-CN")
        self.assertEqual(engine.msg("cli.notify.pruned.body", 3, "Disk", count=3),
                         "为腾出空间，已删除 Disk 上最早的 3 个备份。")

    def test_plural_rules_match_the_shell(self):
        cases = {("en", 1): "one", ("en", 0): "other", ("zh-CN", 1): "other", ("fr", 0): "one",
                 ("ru", 21): "one", ("ru", 3): "few", ("ru", 11): "many", ("ar", 2): "two", ("pl", 5): "many"}
        for (code, n), form in cases.items():
            self.assertEqual(engine.plural_category(code, n), form, (code, n))

    def test_status_lines_up_in_chinese(self):
        self.use("zh-CN")
        env = dict(os.environ, OMARCHY_LANGUAGE_FILE=engine.LANGUAGE_FILE,
                   CHRONO_CONFIG_DIR=os.path.join(self.tmp, "config"), CHRONO_STATE_DIR=os.path.join(self.tmp, "state"),
                   CHRONO_NO_LOCAL="1", CHRONO_NO_NOTIFY="1")
        out = subprocess.run([sys.executable, CHRONO, "status"], env=env, capture_output=True, text=True,
                             timeout=60).stdout.splitlines()
        self.assertEqual(out[0], "备份磁盘：  未选择（运行：chrono setup <磁盘或文件夹>）")
        self.assertEqual(out[1], "自动备份：  已开启，每 60 分钟一次")


class CatalogTests(unittest.TestCase):
    """Every catalog says everything English says, with the same holes, so a
    language never shows a raw key or drops a number."""

    @staticmethod
    def load(name):
        with open(os.path.join(I18N, name), encoding="utf-8") as f:
            return json.load(f)

    @staticmethod
    def holes(entry):
        forms = entry.values() if isinstance(entry, dict) else [entry]
        return set().union(*(re.findall(r"%\d", form) for form in forms))

    def test_catalogs_match_english(self):
        en = self.load("en.json")
        others = sorted(n for n in os.listdir(I18N) if n.endswith(".json") and n != "en.json")
        self.assertIn("zh-CN.json", others)
        for name in others:
            with self.subTest(name):
                other = self.load(name)
                self.assertEqual(sorted(set(en) - set(other)), [], "missing")
                self.assertEqual(sorted(set(other) - set(en)), [], "not in en.json")
                for key, entry in other.items():
                    if isinstance(entry, dict):
                        self.assertIn("other", entry, key)
                    self.assertEqual(self.holes(entry), self.holes(en[key]), key)


if __name__ == "__main__":
    unittest.main()
