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
