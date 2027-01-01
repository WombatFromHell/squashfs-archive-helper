#!/usr/bin/env bats
# OUT and RC are set by run_menu and asserted by the tests below.
# shellcheck disable=SC2034
# The nested Luciole menu mirrors upstream .category-menu.sh's picker shape
# (labels on stdin, `noctalia dmenu -p <hub>`, selection on stdout) but only
# for our two hubs, with no i18n/subfolder machinery. It execs the chosen
# action with Luciole's selection unchanged.

setup() {
  bats_require_minimum_version 1.5.0
  ASSETS="$(cd -- "${BATS_TEST_DIRNAME:?set}/../assets" && pwd)"
  WORK="$(mktemp -d "${BATS_RUN_TMPDIR:?set}/XXXXXX")"
  mkdir -p "$WORK/stub" "$WORK/run" "$WORK/store/Squish" "$WORK/store/Unsquish"
  export ARGVLOG="$WORK/argv.log"
  export PICKER_INPUT="$WORK/picker-input"
  export PICKER_ARGVLOG="$WORK/picker-argv.log"

  # Install the menu and the real action files the way install.sh would.
  cp "$ASSETS/luciole-menu.sh" "$WORK/store/menu.sh"
  chmod +x "$WORK/store/menu.sh"
  cp "$ASSETS"/luciole/Squish:\ Build "$WORK/store/Squish/"
  cp "$ASSETS"/luciole/Squish:\ Build\ with\ options "$WORK/store/Squish/"
  cp "$ASSETS"/luciole/Squish:\ Mount "$WORK/store/Squish/"
  cp "$ASSETS"/luciole/Squish:\ Unmount "$WORK/store/Squish/"
  cp "$ASSETS"/luciole/Squish:\ Verify "$WORK/store/Squish/"
  cp "$ASSETS"/luciole/Squish:\ Extract "$WORK/store/Unsquish/"

  local tool
  for tool in squish unsquish; do
    cat >"$WORK/stub/$tool" <<'EOF'
#!/usr/bin/env bash
printf '@@%s@@\n' "$(basename -- "$0")" >>"$ARGVLOG"
for a in "$@"; do printf '%s\n' "$a" >>"$ARGVLOG"; done
exit "${STUB_EXIT:-0}"
EOF
    chmod +x "$WORK/stub/$tool"
  done

  cat >"$WORK/stub/noctalia" <<'EOF'
#!/usr/bin/env bash
for a in "$@"; do printf '%s\n' "$a" >>"$PICKER_ARGVLOG"; done
cat >"$PICKER_INPUT"
[[ $1 == dmenu ]] || exit 2
printf '%s\n' "${PICKER_CHOICE:-}"
exit "${PICKER_EXIT:-0}"
EOF
  chmod +x "$WORK/stub/noctalia"
}

run_menu() { # $1 = hub, rest = Luciole selection paths
  local hub="$1"
  shift
  RC=0
  OUT="$(cd "$WORK/run" && PATH="${MENU_PATH:-$WORK/stub:$PATH}" "$WORK/store/menu.sh" "$hub" "$@" 2>&1)" || RC=$?
}

expect_argv() { # expected lines, one per argv element, tool marker first
  local expected="$WORK/expected"
  printf '%s\n' "$@" >"$expected"
  diff -u "$expected" "$ARGVLOG"
}

@test "Squish hub offers its actions without the Squish: prefix and picks Verify" {
  PICKER_CHOICE=Verify run_menu Squish "$WORK/a.sqsh"
  [[ $RC -eq 0 ]]
  printf '%s\n' Build 'Build with options' Mount Unmount Verify >"$WORK/expected"
  diff -u "$WORK/expected" "$PICKER_INPUT"
  printf '%s\n' dmenu -p Squish >"$WORK/expected"
  diff -u "$WORK/expected" "$PICKER_ARGVLOG"
  expect_argv '@@squish@@' --check "$WORK/a.sqsh"
}

@test "Squish hub forwards every selected source to Build" {
  PICKER_CHOICE=Build run_menu Squish "$WORK/a" "$WORK/b"
  [[ $RC -eq 0 ]]
  expect_argv '@@squish@@' --kio "$WORK/a" "$WORK/b"
}

@test "Unsquish hub offers only Extract" {
  PICKER_CHOICE=Extract run_menu Unsquish "$WORK/a.sqsh"
  [[ $RC -eq 0 ]]
  printf '%s\n' Extract >"$WORK/expected"
  diff -u "$WORK/expected" "$PICKER_INPUT"
  expect_argv '@@unsquish@@' "$WORK/a.sqsh"
}

@test "a cancelled picker exits 0 without invoking an action" {
  PICKER_EXIT=1 PICKER_CHOICE=Verify run_menu Squish "$WORK/a.sqsh"
  [[ $RC -eq 0 ]]
  [[ ! -e $ARGVLOG ]]

  PICKER_CHOICE='' run_menu Squish "$WORK/a.sqsh"
  [[ $RC -eq 0 ]]
  [[ ! -e $ARGVLOG ]]
}

@test "no noctalia on PATH fails instead of picking" {
  mkdir -p "$WORK/no-tools"
  ln -s "$(command -v bash)" "$WORK/no-tools/bash"
  MENU_PATH="$WORK/no-tools" run_menu Squish "$WORK/a.sqsh"
  [[ $RC -eq 1 ]]
  [[ ! -e $ARGVLOG ]]
}

@test "an unknown hub is rejected" {
  PICKER_CHOICE=Verify run_menu Nope "$WORK/a.sqsh"
  [[ $RC -eq 2 ]]
  [[ ! -e $ARGVLOG ]]
}
