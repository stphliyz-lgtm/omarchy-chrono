#!/bin/bash
# Remove Chrono's timer, command and bar widget. Your settings
# (~/.config/chrono) and the backups on your backup disk are left alone, and
# so is anything at those paths that Chrono did not put there.
set -uo pipefail

dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
units=${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user
chrono=$dir/bin/chrono
link=$HOME/.local/bin/chrono
source "$dir/systemd/owned.sh"

"$chrono" stop >/dev/null 2>&1
if chrono_owns_unit "$units/chrono.timer" "$dir/systemd/chrono.timer"; then
  systemctl --user disable --now chrono.timer >/dev/null 2>&1
fi
for unit in chrono.service chrono.timer chrono-backup.service; do
  if chrono_owns_unit "$units/$unit" "$dir/systemd/$unit"; then
    rm -f -- "$units/$unit"
  elif [[ -e $units/$unit || -L $units/$unit ]]; then
    "$chrono" --say cli.uninstall.notOurs "$units/$unit" >&2
  fi
done
systemctl --user daemon-reload
if chrono_owns_link "$link"; then
  rm -f -- "$link"
elif [[ -e $link || -L $link ]]; then
  "$chrono" --say cli.uninstall.notOurs "$link" >&2
fi
omarchy plugin disable chrono >/dev/null 2>&1 || true
"$chrono" --say cli.uninstalled
