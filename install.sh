#!/bin/bash
# Install Chrono: the command, the systemd timer that backs up every hour,
# and the bar widget. Run it again after moving the plugin folder. It only
# replaces files it put there itself: if something else is already at one of
# its paths, it changes nothing and says what is in the way.
set -euo pipefail

dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
units=${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user
chrono=$dir/bin/chrono
link=$HOME/.local/bin/chrono
unit_names=(chrono.service chrono.timer chrono-backup.service)
source "$dir/systemd/owned.sh"

command -v rsync >/dev/null || { "$chrono" --say cli.needsRsync >&2; exit 1; }

in_the_way=()
for unit in "${unit_names[@]}"; do
  if [[ -e $units/$unit || -L $units/$unit ]] && ! chrono_owns_unit "$units/$unit" "$dir/systemd/$unit"; then
    in_the_way+=("$units/$unit")
  fi
done
if [[ -e $link || -L $link ]] && ! chrono_owns_link "$link"; then
  in_the_way+=("$link")
fi
if (( ${#in_the_way[@]} )); then
  for path in "${in_the_way[@]}"; do
    "$chrono" --say cli.install.notOurs "$path" >&2
  done
  exit 1
fi

mkdir -p "$units" "$HOME/.local/bin"
for unit in "${unit_names[@]}"; do
  sed "s|@CHRONO@|$chrono|g" "$dir/systemd/$unit" >"$units/$unit"
done
ln -sfn "$chrono" "$link"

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
