#!/bin/bash
# Remove Chrono's timer, command and bar widget. Your settings
# (~/.config/chrono) and the backups on your backup disk are left alone.
set -uo pipefail

units=${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user
chrono=$(dirname "${BASH_SOURCE[0]}")/bin/chrono
"$chrono" stop >/dev/null 2>&1
systemctl --user disable --now chrono.timer >/dev/null 2>&1
rm -f "$units/chrono.service" "$units/chrono.timer" "$units/chrono-backup.service"
systemctl --user daemon-reload
[[ -L $HOME/.local/bin/chrono ]] && rm -f "$HOME/.local/bin/chrono"
omarchy plugin disable chrono >/dev/null 2>&1 || true
"$chrono" --say cli.uninstalled
