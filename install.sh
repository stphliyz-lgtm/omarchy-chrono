#!/bin/bash
# Install Chrono: the command, the systemd timer that backs up every hour,
# and the bar widget. Run it again after moving the plugin folder.
set -euo pipefail

dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
units=${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user
chrono=$dir/bin/chrono

command -v rsync >/dev/null || { "$chrono" --say cli.needsRsync >&2; exit 1; }

mkdir -p "$units" "$HOME/.local/bin"
for unit in chrono.service chrono.timer chrono-backup.service; do
  sed "s|@CHRONO@|$chrono|g" "$dir/systemd/$unit" >"$units/$unit"
done
ln -sfn "$chrono" "$HOME/.local/bin/chrono"

systemctl --user daemon-reload
systemctl --user enable --now chrono.timer >/dev/null

if command -v omarchy-shell >/dev/null; then
  omarchy-shell -q shell rescanPlugins >/dev/null || true
  if [[ ${1:-} != --no-bar ]]; then
    omarchy plugin enable chrono --section right >/dev/null 2>&1 ||
      omarchy bar put chrono --section right >/dev/null 2>&1 || true
  fi
fi

"$chrono" refresh >/dev/null 2>&1 || true
"$chrono" --say cli.installed
"$chrono" status
