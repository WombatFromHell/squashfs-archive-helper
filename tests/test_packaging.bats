# The packaged scripts must report the Makefile's version, not the source's "dev".

setup() {
  bats_require_minimum_version 1.5.0
  SRC="$(cd -- "$(dirname -- "${BATS_TEST_FILENAME:?set}")/../src" && pwd)"
  WORK="$(mktemp -d "${BATS_RUN_TMPDIR:?set}/XXXXXX")"
  stage="$WORK/build"
  mkdir -p "$stage"
  # Everything `make build` installs, staged so the repo's own dist/ is untouched.
  cp "$SRC/../Makefile" "$SRC/../LICENSE" "$SRC/../README.md" "$stage/"
  cp -R "$SRC" "$SRC/../assets" "$SRC/../squish.yazi" "$stage/"
  version="$(sed -n 's/^VERSION = //p' "$stage/Makefile")"
}

@test "make build stamps the Makefile version into the packaged scripts" {
  run make -C "$stage" build
  [[ $RC -eq 0 ]]

  local dist="$stage/dist/squashfs-archive-helper"
  for script in squish.sh unsquish.sh; do
    grep -q "^declare -r VERSION=\"$version\"\$" "$dist/$script"
    run ! grep -q 'VERSION="dev"' "$dist/$script"
  done
}

@test "make install installs the yazi plugin only when a yazi config dir exists" {
  run make -C "$stage" build
  [[ $RC -eq 0 ]]
  local dist="$stage/dist/squashfs-archive-helper"

  # No yazi config: the plugin is skipped, install still succeeds.
  local home1="$WORK/home1"
  mkdir -p "$home1"
  run env HOME="$home1" bash -c "cd '$dist' && ./install.sh"
  [[ $RC -eq 0 ]]
  [[ ! -e $home1/.config/yazi ]]

  # With it: the version-stamped plugin lands in the plugins dir.
  local home2="$WORK/home2"
  mkdir -p "$home2/.config/yazi"
  run env HOME="$home2" bash -c "cd '$dist' && ./install.sh"
  [[ $RC -eq 0 ]]
  local plugin="$home2/.config/yazi/plugins/squish.yazi/main.lua"
  grep -q "local VERSION = \"$version\"" "$plugin"
  # The keymap example ships beside the plugin so the merge source is installed too.
  [[ -f $home2/.config/yazi/plugins/squish.yazi/keymap.example.toml ]]
}

# A PATH with only the tools install.sh needs plus the given host stubs, so
# `command -v dolphin` / `command -v luciole` sees exactly what the test says.
controlled_path() { # $1 = dir, rest = host binaries to stub
  local dir="$1"
  shift
  mkdir -p "$dir"
  local tool host
  for tool in bash install ln mkdir rm basename chmod; do
    ln -sf "$(command -v "$tool")" "$dir/$tool"
  done
  for host in "$@"; do
    printf '#!/usr/bin/env bash\nexit 0\n' >"$dir/$host"
    chmod +x "$dir/$host"
  done
  printf '%s' "$dir"
}

install_with_path() { # $1 = home, $2 = XDG_DATA_HOME, $3 = PATH, $4 = dist dir
  local home="$1" xdg="$2" path="$3" dist="$4"
  run env HOME="$home" XDG_DATA_HOME="$xdg" PATH="$path" \
    bash -c "cd '$dist' && ./install.sh"
}

@test "make build ships kio menus and Luciole scripts under their own subdirs" {
  run make -C "$stage" build
  [[ $RC -eq 0 ]]
  local dist="$stage/dist/squashfs-archive-helper"
  [[ -f $dist/kio/squashfs-dir-actions.desktop ]]
  [[ -f $dist/kio/squashfs-file-actions.desktop ]]
  local count=0 f
  for f in "$dist"/luciole/*; do
    [[ -x $f ]]
    count=$((count + 1))
  done
  [[ $count -eq 6 ]]
  [[ -x $dist/luciole-menu.sh ]]
}

@test "install deploys KIO and Luciole entries only when their host is on PATH" {
  run make -C "$stage" build
  [[ $RC -eq 0 ]]
  local dist="$stage/dist/squashfs-archive-helper"

  local home1="$WORK/home1"
  local xdg1="$home1/xdg"
  # With noctalia: nested Squish/Unsquish hubs and a hidden store only.
  install_with_path "$home1" "$xdg1" "$(controlled_path "$WORK/path-nested" dolphin luciole noctalia)" "$dist"
  [[ $RC -eq 0 ]]
  [[ -f $xdg1/kio/servicemenus/squashfs-dir-actions.desktop ]]
  [[ -f $xdg1/kio/servicemenus/squashfs-file-actions.desktop ]]
  [[ -x $xdg1/luciole/scripts/Squish ]]
  [[ -x $xdg1/luciole/scripts/Unsquish ]]
  [[ -x $xdg1/luciole/scripts/.squish-actions/menu.sh ]]
  [[ -x "$xdg1/luciole/scripts/.squish-actions/Squish/Squish: Build" ]]
  [[ -x "$xdg1/luciole/scripts/.squish-actions/Squish/Squish: Verify" ]]
  [[ -x "$xdg1/luciole/scripts/.squish-actions/Unsquish/Squish: Extract" ]]
  [[ ! -e $xdg1/luciole/scripts/'Squish: Build' ]]
  [[ ! -e $home1/.local/share/kio ]]
  [[ -L $home1/.local/bin/squish ]]

  local home2="$WORK/home2"
  local xdg2="$home2/xdg"
  install_with_path "$home2" "$xdg2" "$(controlled_path "$WORK/path-none")" "$dist"
  [[ $RC -eq 0 ]]
  [[ -L $home2/.local/bin/squish ]]
  [[ ! -e $xdg2/kio ]]
  [[ ! -e $xdg2/luciole ]]

  # luciole without noctalia: the flat fallback.
  local home3="$WORK/home3"
  local xdg3="$home3/xdg"
  install_with_path "$home3" "$xdg3" "$(controlled_path "$WORK/path-luciole" luciole)" "$dist"
  [[ $RC -eq 0 ]]
  [[ -x $xdg3/luciole/scripts/'Squish: Extract' ]]
  [[ ! -e $xdg3/kio ]]
  [[ ! -e $xdg3/luciole/scripts/Squish ]]
  [[ ! -e $xdg3/luciole/scripts/.squish-actions ]]

  # A plain dmenu binary is not enough: only `noctalia dmenu` nests.
  local home4="$WORK/home4"
  local xdg4="$home4/xdg"
  install_with_path "$home4" "$xdg4" "$(controlled_path "$WORK/path-dmenu" luciole dmenu)" "$dist"
  [[ $RC -eq 0 ]]
  [[ -x $xdg4/luciole/scripts/'Squish: Build' ]]
  [[ ! -e $xdg4/luciole/scripts/Squish ]]
}

@test "uninstall removes our entries without the host on PATH, sparing upstream Luciole files" {
  run make -C "$stage" build
  [[ $RC -eq 0 ]]
  local dist="$stage/dist/squashfs-archive-helper"
  local home="$WORK/home"
  local xdg="$home/xdg"
  install_with_path "$home" "$xdg" "$(controlled_path "$WORK/path-both" dolphin luciole)" "$dist"
  [[ $RC -eq 0 ]]

  # Plant what an upstream luciole-scripts install would own.
  local scripts_dir="$xdg/luciole/scripts"
  printf 'Archive\n' >"$scripts_dir/.luciole-scripts-manifest"
  printf '# upstream helper\n' >"$scripts_dir/.common-functions.sh"

  run env HOME="$home" XDG_DATA_HOME="$xdg" PATH="$(controlled_path "$WORK/path-none")" \
    bash -c "cd '$dist' && ./install.sh --uninstall"
  [[ $RC -eq 0 ]]
  [[ ! -e "$scripts_dir/Squish: Build" ]]
  [[ ! -e $xdg/kio/servicemenus/squashfs-dir-actions.desktop ]]
  [[ -f $scripts_dir/.luciole-scripts-manifest ]]
  [[ -f $scripts_dir/.common-functions.sh ]]
  [[ -d $scripts_dir ]]
}

@test "reinstalling switches between flat and nested Luciole modes cleanly" {
  run make -C "$stage" build
  [[ $RC -eq 0 ]]
  local dist="$stage/dist/squashfs-archive-helper"
  local home="$WORK/home"
  local xdg="$home/xdg"
  local scripts_dir="$xdg/luciole/scripts"

  install_with_path "$home" "$xdg" "$(controlled_path "$WORK/path-luciole" luciole)" "$dist"
  [[ $RC -eq 0 ]]
  [[ -x $scripts_dir/'Squish: Build' ]]

  install_with_path "$home" "$xdg" "$(controlled_path "$WORK/path-nested" luciole noctalia)" "$dist"
  [[ $RC -eq 0 ]]
  [[ -x $scripts_dir/Squish ]]
  [[ ! -e $scripts_dir/'Squish: Build' ]]

  install_with_path "$home" "$xdg" "$(controlled_path "$WORK/path-luciole" luciole)" "$dist"
  [[ $RC -eq 0 ]]
  [[ -x $scripts_dir/'Squish: Build' ]]
  [[ ! -e $scripts_dir/Squish ]]
  [[ ! -e $scripts_dir/.squish-actions ]]
}

@test "uninstall removes nested Luciole menus too, sparing upstream files" {
  run make -C "$stage" build
  [[ $RC -eq 0 ]]
  local dist="$stage/dist/squashfs-archive-helper"
  local home="$WORK/home"
  local xdg="$home/xdg"
  install_with_path "$home" "$xdg" "$(controlled_path "$WORK/path-nested" luciole noctalia)" "$dist"
  [[ $RC -eq 0 ]]

  local scripts_dir="$xdg/luciole/scripts"
  printf 'Archive\n' >"$scripts_dir/.luciole-scripts-manifest"
  printf '# upstream helper\n' >"$scripts_dir/.common-functions.sh"

  run env HOME="$home" XDG_DATA_HOME="$xdg" PATH="$(controlled_path "$WORK/path-none")" \
    bash -c "cd '$dist' && ./install.sh --uninstall"
  [[ $RC -eq 0 ]]
  [[ ! -e $scripts_dir/Squish ]]
  [[ ! -e $scripts_dir/Unsquish ]]
  [[ ! -e $scripts_dir/.squish-actions ]]
  [[ -f $scripts_dir/.luciole-scripts-manifest ]]
  [[ -f $scripts_dir/.common-functions.sh ]]
  [[ -d $scripts_dir ]]
}
