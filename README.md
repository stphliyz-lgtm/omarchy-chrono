# Chrono — hourly backups for Omarchy

English · [简体中文](README.zh-CN.md)

A backup plugin modeled on macOS Time Machine: every hour it backs up your home folder to an external
disk, and you can step back in time to browse your files as they were at any moment and restore them.

> Chrono is an independent open-source project. It is not affiliated with, endorsed by or authorized
> by Apple Inc. See the [trademark notice](#trademark-notice) at the end.

## Features

| Time Machine | Chrono |
|---|---|
| Backs up every hour | A systemd user timer checks every 10 minutes and backs up once an hour has passed since the last successful backup |
| Keeps hourly backups for 24 hours, daily backups for a month, weekly backups before that | Same rules (preview them with `chrono thin --dry-run`) |
| Deletes the oldest backups when the disk is full | Same, and sends a notification when it does |
| Every backup is a complete copy but only takes the space of what changed | rsync `--link-dest` hard-link snapshots that open in any file manager |
| Menu bar icon that turns while backing up | Bar icon that turns backwards while backing up, and takes the warning color on errors or when backups are overdue |
| Back Up Now / Skip This Backup | In the panel, or right-click the icon; a skipped backup picks up where it left off next time |
| Starts when the backup disk is plugged in | Mounts the backup disk through udisks when it isn't mounted |
| Enter Time Machine: stacked windows and a timeline on the right | Fullscreen browser: starfield, stacked windows, timeline, and up/down arrows that jump to the versions that changed |
| Keep Both / Replace when restoring | Same; Replace moves the current item to the trash first |
| Quick Look (Space) | Space previews text and images |
| Local snapshots | `chrono local enable`: hourly btrfs + snapper snapshots of /home (needs sudo) |
| Reminds you when backups stop | Notifies you after 10 days without a backup |

## Requirements

- Omarchy 4.5 or newer
- `rsync`, `python` (3.9+, standard library only) and `udisks2`, all of which Omarchy ships
- An external disk formatted as ext4 or btrfs
- Optional, for local snapshots only: `btrfs-progs`, `snapper` and `sudo`, with `/home` on btrfs

## Installing

```bash
omarchy plugin add https://github.com/stphliyz-lgtm/omarchy-chrono
~/.config/omarchy/plugins/chrono/install.sh
```

The first command downloads the plugin. The second installs the `chrono` command (linked into
`~/.local/bin`) and the systemd user timer, and puts the icon at the right of the bar (pass `--no-bar` to
leave the bar alone). Then click the icon and choose a backup disk. It must be formatted as ext4 or btrfs;
as with Time Machine, exFAT and NTFS won't do.

`install.sh` only replaces files it put there itself. If another tool or you already have a `chrono` command
in `~/.local/bin` or a `chrono.service`, `chrono.timer` or `chrono-backup.service` user unit, it changes
nothing and tells you which path is in the way.

## Uninstalling

```bash
~/.config/omarchy/plugins/chrono/uninstall.sh
omarchy plugin remove chrono
```

The first command removes the timer, the `chrono` command and the bar icon; the second deletes the plugin
folder. The backups on the backup disk and your settings in `~/.config/chrono` are kept, and so is anything
at those paths that Chrono did not put there. If you turned on local snapshots, run `chrono local disable`
first.

## Using it

- **Left-click** the bar icon: the status panel (keyboard: ↑↓ to move, Enter to choose, `b` Back Up Now,
  `o` browse backups, `d` choose a disk, `a` turn automatic backups on or off)
- **Right-click**: Back Up Now (or skip the backup that is running)
- **Middle-click**: open the browser
- In the browser: `PgUp/PgDn` travel through time, `Ctrl+↑/↓` jump to the versions that changed, `↑↓` select,
  `Enter` open, `Backspace` go up a folder, Space preview, `R` restore, `Ctrl+H` show hidden files, `Esc` leave.
  You can also click the timeline on the right, or scroll the mouse wheel over an empty area.

For a keyboard shortcut, bind `chrono browse` in `~/.config/hypr/bindings.lua`.

## Language

The panel, the browser, notifications and the `chrono` command all follow the language picked under
Omarchy's Setup > Region > Language (`~/.config/omarchy/language`). The bar and the browser switch at
once, with no restart. Chrono speaks English and Simplified Chinese; other languages show English.

To add a language, copy `i18n/en.json` to `i18n/<code>.json` (the codes are in
`$OMARCHY_PATH/default/i18n/locales.json`) and translate the strings, keeping the `%1`, `%2` holes.
The interface's keys and the command's `cli.*` keys share the one file. `python3 -m unittest discover -s tests`
checks that a catalog has every key with the right holes.

## Command line

```bash
chrono status              # what Chrono is doing
chrono disks               # disks that could hold backups
chrono setup <UUID|/dev/sdX1|folder>   # choose where to back up (a NAS mount works too)
chrono start / stop        # back up now in the background / skip this backup
chrono backup              # back up in the foreground (with the log)
chrono list                # list every backup
chrono restore <backup> <path> [--to folder] [--mode keep-both|replace]
chrono exclude add ~/Videos   # leave a folder out; exclude list / remove / reset
chrono auto on|off         # turn automatic backups on or off
chrono local enable        # local snapshots (btrfs + snapper, needs sudo)
chrono local disable       # turn local snapshots off, asking whether to delete the ones taken (kept by default)
                           # --delete deletes them (and snapper's home config), --keep keeps them
                           # Chrono creates its own "home" config and never takes over or deletes one it
                           # didn't create; turning it off puts snapper's timers back as it found them
chrono browse [folder]     # open the browser
```

By default Chrono leaves out what can be downloaded or rebuilt again: `~/.cache`, the trash, container
images, npm and cargo download caches, and the like.

Folder restores require atomic no-replace rename support. Replace sends the confirmed item to
the home trash when it can do so atomically, or to the destination volume's freedesktop trash
(`.Trash/<uid>` or `.Trash-<uid>`). On shared volumes Chrono rejects symlinked trash directories
and uses the same open directories for writing metadata, moving the item, and rolling back.
If no safe trash is available, use Keep Both or restore to another location.

If an upgrade reports an old local snapshot record without a subvolume ID, run
`chrono local adopt-legacy` **only if you know Chrono created the current Snapper config**.
It records the ID without changing the config, snapshots, or timers. Then run
`chrono local disable --keep` to stop creating snapshots and restore the prior timer state
without deleting the snapshots.

## On the disk

```
<backup disk>/ChronoBackups/<hostname>/
    2026-12-08-150000/home/<you>/…   every backup is a complete folder tree
    2026-12-08-160000.inprogress     a backup being made (resumed if cut off)
    .meta/2026-12-08-150000.json     what that backup copied
```

Backups are plain folders: you can copy files back without Chrono. But files that didn't change are hard
links shared between backups, so **don't edit files on the backup disk in place** (it would change them in
every backup); copy them out first.

## Files

- `bin/chrono` — the backup engine (Python standard library + rsync)
- `BarWidget.qml` — the bar icon and panel; `Browser.qml` + `TimeTravel.qml` — the fullscreen browser
- `ChronoState.qml` — watches `~/.local/state/chrono/status.json` (the engine writes it, the interface reads it, nothing polls)
- `Model.js` — pure functions; `i18n/` — the words of the interface and the command (English, Simplified Chinese)
- `systemd/` — the timer and services, and `owned.sh`, which `install.sh` and `uninstall.sh` use to touch only what Chrono put there
- `tests/` — `python3 -m unittest discover -s tests`, `node --test tests/model.test.mjs`
- `tools/look-browser` — renders the browser offscreen, for development

While developing: the shell's plugin hot reload sometimes leaves an old instance answering IPC. If the panel
doesn't change after you edit the QML, run `omarchy restart shell`.

## License

[MIT](LICENSE) © 2026 Chrono contributors

## Trademark notice

Apple, macOS and Time Machine are trademarks of Apple Inc., registered in the U.S. and other countries
and regions. They are mentioned here only to describe the features Chrono is modeled on. Chrono is an
independent open-source project and is not affiliated with, endorsed by, sponsored by or authorized by Apple Inc.
