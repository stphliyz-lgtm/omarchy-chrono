"""install.sh and uninstall.sh against a throwaway home, with systemctl and
the omarchy commands replaced by stubs that only record how they were called.

    python3 -m unittest discover -s tests -v
"""

import os
import shutil
import stat
import subprocess
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
PLUGIN = os.path.dirname(HERE)
UNITS = ("chrono.service", "chrono.timer", "chrono-backup.service")
STUB = "#!/bin/sh\necho \"$(basename \"$0\") $*\" >> \"$STUB_LOG\"\n"


def read(path):
    with open(path) as f:
        return f.read()


class InstallTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="chrono-install-")
        self.home = os.path.join(self.tmp, "home")
        stubs = os.path.join(self.tmp, "stubs")
        os.makedirs(self.home)
        os.makedirs(stubs)
        for name in ("systemctl", "omarchy", "omarchy-shell"):
            path = os.path.join(stubs, name)
            with open(path, "w") as f:
                f.write(STUB)
            os.chmod(path, 0o755)
        self.log = os.path.join(self.tmp, "calls.log")
        self.env = dict(os.environ,
                        HOME=self.home,
                        PATH=stubs + os.pathsep + os.environ["PATH"],
                        STUB_LOG=self.log,
                        XDG_CONFIG_HOME=os.path.join(self.home, ".config"),
                        XDG_STATE_HOME=os.path.join(self.home, ".local/state"),
                        XDG_DATA_HOME=os.path.join(self.home, ".local/share"),
                        CHRONO_CONFIG_DIR=os.path.join(self.tmp, "config"),
                        CHRONO_STATE_DIR=os.path.join(self.tmp, "state"),
                        CHRONO_NO_NOTIFY="1",
                        CHRONO_NO_LOCAL="1",
                        OMARCHY_LANGUAGE_FILE=os.path.join(self.tmp, "no-language"))
        self.units = os.path.join(self.home, ".config/systemd/user")
        self.link = os.path.join(self.home, ".local/bin/chrono")

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def script(self, name, *args):
        return subprocess.run([os.path.join(PLUGIN, name)] + list(args), env=self.env, capture_output=True,
                              text=True, timeout=120)

    def calls(self):
        return read(self.log).splitlines() if os.path.exists(self.log) else []

    def put(self, path, text):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as f:
            f.write(text)

    def test_install_then_uninstall(self):
        res = self.script("install.sh", "--no-bar")
        self.assertEqual(res.returncode, 0, res.stderr)
        for unit in UNITS:
            text = read(os.path.join(self.units, unit))
            self.assertTrue(text.startswith("# Installed by Chrono (chrono-managed)"))
            self.assertNotIn("@CHRONO@", text)
        self.assertEqual(os.readlink(self.link), os.path.join(PLUGIN, "bin", "chrono"))
        self.assertIn("systemctl --user enable --now chrono.timer", self.calls())

        res = self.script("uninstall.sh")
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(os.listdir(self.units), [])
        self.assertFalse(os.path.lexists(self.link))
        self.assertIn("systemctl --user disable --now chrono.timer", self.calls())

    def test_install_changes_nothing_when_a_unit_is_not_chronos(self):
        theirs = os.path.join(self.units, "chrono.timer")
        self.put(theirs, "[Timer]\nOnCalendar=daily\n")
        res = self.script("install.sh", "--no-bar")
        self.assertEqual(res.returncode, 1)
        self.assertIn(theirs, res.stderr)
        self.assertEqual(read(theirs), "[Timer]\nOnCalendar=daily\n")
        self.assertEqual(os.listdir(self.units), ["chrono.timer"])
        self.assertFalse(os.path.lexists(self.link))
        self.assertEqual(self.calls(), [])

    def test_install_changes_nothing_when_the_command_is_not_chronos(self):
        self.put(self.link, "#!/bin/sh\necho another chrono\n")
        res = self.script("install.sh", "--no-bar")
        self.assertEqual(res.returncode, 1)
        self.assertIn(self.link, res.stderr)
        self.assertEqual(read(self.link), "#!/bin/sh\necho another chrono\n")
        self.assertFalse(os.path.exists(self.units))

    def test_a_link_to_another_program_is_not_chronos(self):
        other = os.path.join(self.tmp, "other-chrono")
        self.put(other, "#!/bin/sh\n")
        os.makedirs(os.path.dirname(self.link))
        os.symlink(other, self.link)
        self.assertEqual(self.script("install.sh", "--no-bar").returncode, 1)
        self.assertEqual(os.readlink(self.link), other)

    def test_uninstall_leaves_what_is_not_chronos(self):
        self.assertEqual(self.script("install.sh", "--no-bar").returncode, 0)
        theirs = os.path.join(self.units, "chrono.service")
        self.put(theirs, "[Service]\nExecStart=/usr/bin/true\n")
        os.unlink(self.link)
        self.put(self.link, "#!/bin/sh\n")
        open(self.log, "w").close()
        res = self.script("uninstall.sh")
        self.assertIn(theirs, res.stderr)
        self.assertIn(self.link, res.stderr)
        self.assertEqual(os.listdir(self.units), ["chrono.service"])
        self.assertEqual(read(self.link), "#!/bin/sh\n")

    def test_units_from_chrono_1_0_are_recognized(self):
        # Chrono 1.0.0 installed the same units without the mark, from another folder.
        old = "/home/you/.config/omarchy/plugins/old.chrono/bin/chrono"
        for unit in UNITS:
            template = read(os.path.join(PLUGIN, "systemd", unit)).split("\n", 1)[1]
            self.put(os.path.join(self.units, unit), template.replace("@CHRONO@", old))
        os.makedirs(os.path.dirname(self.link))
        os.symlink(old, self.link)  # its folder is gone
        res = self.script("install.sh", "--no-bar")
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertTrue(read(os.path.join(self.units, "chrono.timer")).startswith("# Installed by Chrono"))
        self.assertEqual(os.readlink(self.link), os.path.join(PLUGIN, "bin", "chrono"))

    def test_scripts_are_executable(self):
        for name in ("install.sh", "uninstall.sh"):
            self.assertTrue(os.stat(os.path.join(PLUGIN, name)).st_mode & stat.S_IXUSR)


if __name__ == "__main__":
    unittest.main()
