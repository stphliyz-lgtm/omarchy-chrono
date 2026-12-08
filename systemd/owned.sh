# Sourced by install.sh and uninstall.sh. Tells whether a unit file or the
# command link is one Chrono put there, so that neither script ever replaces
# or deletes something another tool or the user put at the same path.

# The first line of every unit file Chrono installs.
CHRONO_UNIT_MARK='# Installed by Chrono (chrono-managed): install.sh replaces this file and uninstall.sh removes it.'

# chrono_owns_unit FILE TEMPLATE: FILE is a unit Chrono installed from TEMPLATE.
chrono_owns_unit() {
  [[ -f $1 && ! -L $1 ]] || return 1
  [[ $(head -n 1 -- "$1") == "$CHRONO_UNIT_MARK" ]] && return 0
  # Chrono 1.0.0 put no mark in its units: recognize those by their content,
  # which is the template without the mark and with this command's path.
  cmp -s <(sed -E 's|^ExecStart="[^"]*/bin/chrono" |ExecStart="@CHRONO@" |' -- "$1") <(tail -n +2 -- "$2")
}

# chrono_owns_link LINK: LINK is a symlink Chrono made to its command.
chrono_owns_link() {
  [[ -L $1 ]] || return 1
  if [[ -e $1 ]]; then
    grep -qx '# chrono-engine' -- "$(readlink -f -- "$1")"
  else
    # It points into a Chrono plugin folder that has since gone.
    [[ $(readlink -- "$1") == */omarchy/plugins/*/bin/chrono ]]
  fi
}
