#!/usr/bin/env bash
set -euo pipefail
shopt -s nullglob

# Configuration
PRIO_BIN_DIR="$HOME/.local/bin/scripts"
BIN_DIR="$HOME/.local/bin"
BINS=("squish.sh" "unsquish.sh")
COMMON="squish-common.sh"

# $XDG_DATA_HOME when absolute, else the default data directory. The KIO and
# Luciole destinations both live under it, as upstream luciole-scripts does.
data_home() {
  local dir="${XDG_DATA_HOME:-}"
  if [[ -z $dir || $dir != /* ]]; then
    dir="$HOME/.local/share"
  fi
  printf '%s' "${dir%/}"
}

kio_dir() { printf '%s/kio/servicemenus' "$(data_home)"; }
luciole_dir() { printf '%s/luciole/scripts' "$(data_home)"; }
luciole_store_dir() { printf '%s/.squish-actions' "$(luciole_dir)"; }

# Hub grouping is by executable: every action under Squish invokes squish,
# the single Unsquish action invokes unsquish.
SQUISH_ACTIONS=("Squish: Build" "Squish: Build with options" "Squish: Verify" "Squish: Mount" "Squish: Unmount")
UNSQUISH_ACTIONS=("Squish: Extract")

refresh_kde_cache() {
  # Refresh KDE cache if tools exist
  local found_kde_tool=false cmd
  for cmd in kbuildsycoca6 kbuildsycoca5; do
    if command -v "$cmd" &>/dev/null; then
      echo "Refreshing KDE cache with $cmd..."
      "$cmd" --noincremental >/dev/null 2>&1 || true
      found_kde_tool=true
      break
    fi
  done

  if [[ $found_kde_tool == "false" ]]; then
    echo "Warning: No KDE cache refresh tool found (kbuildsycoca6/5). You may need to restart your session to see the new context menu actions."
  fi
}

install_kio_menus() {
  if ! command -v dolphin &>/dev/null; then
    echo "Skipping KDE service menus: 'dolphin' is not on PATH."
    return 0
  fi

  local kde_dir desktop
  kde_dir="$(kio_dir)"
  mkdir -p "$kde_dir"

  local -a desktops=(kio/*.desktop)
  for desktop in "${desktops[@]}"; do
    echo "  -> $kde_dir/$(basename -- "$desktop")"
    install -m 755 "$desktop" "$kde_dir/"
  done
  refresh_kde_cache
}

remove_flat_luciole() {
  local dir script
  dir="$(luciole_dir)"
  for script in luciole/*; do
    rm -f "$dir/$(basename -- "$script")"
  done
  rm -f "$dir/Squish" "$dir/Unsquish"
}

remove_nested_luciole() {
  # .squish-actions/ is ours alone (upstream uses .luciole-actions/).
  rm -rf "$(luciole_store_dir)"
}

install_flat_luciole() {
  local dir script
  dir="$(luciole_dir)"
  mkdir -p "$dir"
  # Clear any hubs left by a previous nested install.
  rm -f "$dir/Squish" "$dir/Unsquish"
  local -a scripts=(luciole/*)
  for script in "${scripts[@]}"; do
    echo "  -> $dir/$(basename -- "$script")"
    install -m 755 "$script" "$dir/"
  done
}

write_luciole_hub() { # $1 = hub name
  local dir
  dir="$(luciole_dir)"
  # shellcheck disable=SC2016 # $SCRIPT_DIR/$@ must expand when the hub runs, not now.
  printf '#!/usr/bin/env bash\nSCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"\nexec "$SCRIPT_DIR/.squish-actions/menu.sh" "%s" "$@"\n' "$1" >"$dir/$1"
  chmod 755 "$dir/$1"
  echo "  -> $dir/$1"
}

install_nested_luciole() {
  local store action
  store="$(luciole_store_dir)"
  mkdir -p "$store/Squish" "$store/Unsquish"
  echo "  -> $store/menu.sh"
  install -m 755 luciole-menu.sh "$store/menu.sh"
  for action in "${SQUISH_ACTIONS[@]}"; do
    echo "  -> $store/Squish/$action"
    install -m 755 "luciole/$action" "$store/Squish/"
  done
  for action in "${UNSQUISH_ACTIONS[@]}"; do
    echo "  -> $store/Unsquish/$action"
    install -m 755 "luciole/$action" "$store/Unsquish/"
  done
  write_luciole_hub Squish
  write_luciole_hub Unsquish
}

install_luciole_scripts() {
  if ! command -v luciole &>/dev/null; then
    echo "Skipping Luciole scripts: 'luciole' is not on PATH."
    return 0
  fi

  # Nested hubs need the `noctalia dmenu` picker; without noctalia the
  # flat scripts are the fallback. Either way, clear the other mode first
  # so a reinstall never shows both. Never touch the upstream manifest,
  # helpers, .po/, or .luciole-actions/ here.
  if command -v noctalia &>/dev/null; then
    echo "Installing nested Luciole menus (noctalia dmenu)..."
    remove_flat_luciole
    install_nested_luciole
  else
    echo "Installing flat Luciole scripts (no noctalia dmenu picker)..."
    remove_nested_luciole
    install_flat_luciole
  fi
}

do_install() {
  echo "Installing SquashFS Archive Helper..."
  mkdir -p "$BIN_DIR"

  # Determine target directory for binaries (.sh files)
  # Use PRIO_BIN_DIR if it exists, otherwise fall back to BIN_DIR
  local target_dir="$BIN_DIR"
  if [[ -d $PRIO_BIN_DIR ]]; then
    target_dir="$PRIO_BIN_DIR"
  fi

  # Install binaries and create shortened links in BIN_DIR
  for bin in "${BINS[@]}"; do
    if [[ -f $bin ]]; then
      local bin_dest="$target_dir/$bin"
      local link_dest="$BIN_DIR/${bin%.sh}"

      echo "  -> $bin_dest"
      install -m 755 "$bin" "$bin_dest"

      echo "  -> $link_dest (link)"
      ln -sf "$bin_dest" "$link_dest"
    fi
  done

  # Install shared library alongside the binaries (no link; it is sourced)
  if [[ -f $COMMON ]]; then
    echo "  -> $target_dir/$COMMON"
    install -m 644 "$COMMON" "$target_dir/$COMMON"
  fi

  install_kio_menus
  install_luciole_scripts

  # Install the yazi plugin when a yazi config dir exists
  if [[ -d $HOME/.config/yazi ]]; then
    local plugin_dir="$HOME/.config/yazi/plugins/squish.yazi" file
    for file in main.lua keymap.example.toml; do
      echo "  -> $plugin_dir/$file"
      install -Dm 644 "squish.yazi/$file" "$plugin_dir/$file"
    done
  fi

  echo "Installation complete. Ensure $BIN_DIR is in your PATH."
}

do_uninstall() {
  echo "Uninstalling..."
  for bin in "${BINS[@]}"; do
    # Remove shortened links
    rm -f "$BIN_DIR/${bin%.sh}"
    # Remove binaries from both possible locations
    rm -f "$BIN_DIR/$bin"
    rm -f "$PRIO_BIN_DIR/$bin"
  done
  rm -f "$BIN_DIR/$COMMON"
  rm -f "$PRIO_BIN_DIR/$COMMON"
  # Unconditional: cleanup must still work after the host app is gone.
  # Only our own files are removed, never the Luciole scripts directory.
  local desktop
  for desktop in kio/*.desktop; do
    rm -f "$(kio_dir)/$(basename -- "$desktop")"
  done
  remove_flat_luciole
  remove_nested_luciole
  rm -f "$HOME/.config/yazi/plugins/squish.yazi/main.lua"
  echo "Uninstalled successfully."
}

case "${1:-}" in
-u | --uninstall) do_uninstall ;;
-h | --help)
  echo "Usage: $0 [-u|--uninstall]"
  exit 0
  ;;
*) do_install ;;
esac
