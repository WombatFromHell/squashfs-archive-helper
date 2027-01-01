#!/usr/bin/env bats
# OUT and RC are set by run_luciole and asserted by the tests below.
# shellcheck disable=SC2034
# Luciole wrappers are thin: Luciole passes native paths as positional
# arguments (no %U/%f URIs), so each script must forward exactly the argv
# its KDE counterpart's Exec= line names, minus the KIO URI handling.

setup() {
  bats_require_minimum_version 1.5.0
  LUCIOLE_DIR="$(cd -- "${BATS_TEST_DIRNAME:?set}/../assets/luciole" && pwd)"
  WORK="$(mktemp -d "${BATS_RUN_TMPDIR:?set}/XXXXXX")"
  mkdir -p "$WORK/stub" "$WORK/run"
  export ARGVLOG="$WORK/argv.log"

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
}

run_luciole() { # $1 = script name under assets/luciole, rest = Luciole arguments
  local name="$1"
  shift
  RC=0
  OUT="$(cd "$WORK/run" && PATH="${LUCIOLE_PATH:-$WORK/stub:$PATH}" "$LUCIOLE_DIR/$name" "$@" 2>&1)" || RC=$?
}

expect_argv() { # expected lines, one per argv element, tool marker first
  local expected="$WORK/expected"
  printf '%s\n' "$@" >"$expected"
  diff -u "$expected" "$ARGVLOG"
}

@test "ships exactly the six Squish scripts, executable and self-contained" {
  local -a names=()
  while IFS= read -r -d '' f; do names+=("$(basename -- "$f")"); done \
    < <(find "$LUCIOLE_DIR" -mindepth 1 -maxdepth 1 -type f ! -name '.*' -print0 | LC_ALL=C sort -z)
  [[ ${#names[@]} -eq 6 ]]
  printf '%s\n' "${names[@]}" | grep -qxF 'Squish: Build'
  printf '%s\n' "${names[@]}" | grep -qxF 'Squish: Build with options'
  printf '%s\n' "${names[@]}" | grep -qxF 'Squish: Verify'
  printf '%s\n' "${names[@]}" | grep -qxF 'Squish: Extract'
  printf '%s\n' "${names[@]}" | grep -qxF 'Squish: Mount'
  printf '%s\n' "${names[@]}" | grep -qxF 'Squish: Unmount'

  for name in "${names[@]}"; do
    [[ -x "$LUCIOLE_DIR/$name" ]]
    head -n1 "$LUCIOLE_DIR/$name" | grep -qx '#!/usr/bin/env bash'
    run ! grep -q '.common-functions' "$LUCIOLE_DIR/$name"
  done
}

@test "Build forwards every source in order with --kio" {
  run_luciole 'Squish: Build' "$WORK/a" "$WORK/b"
  [[ $RC -eq 0 ]]
  expect_argv '@@squish@@' --kio "$WORK/a" "$WORK/b"
}

@test "Build with options adds --prompt before --kio" {
  run_luciole 'Squish: Build with options' "$WORK/a"
  [[ $RC -eq 0 ]]
  expect_argv '@@squish@@' --prompt --kio "$WORK/a"
}

@test "Verify, Extract, Mount and Unmount forward a single archive" {
  run_luciole 'Squish: Verify' "$WORK/a.sqsh"
  [[ $RC -eq 0 ]]
  expect_argv '@@squish@@' --check "$WORK/a.sqsh"

  rm -f "$ARGVLOG"
  run_luciole 'Squish: Extract' "$WORK/a.sqsh"
  [[ $RC -eq 0 ]]
  expect_argv '@@unsquish@@' "$WORK/a.sqsh"

  rm -f "$ARGVLOG"
  run_luciole 'Squish: Mount' "$WORK/a.sqsh"
  [[ $RC -eq 0 ]]
  expect_argv '@@squish@@' -m --open "$WORK/a.sqsh"

  rm -f "$ARGVLOG"
  run_luciole 'Squish: Unmount' "$WORK/a.sqsh"
  [[ $RC -eq 0 ]]
  expect_argv '@@squish@@' -u "$WORK/a.sqsh"
}

@test "single-archive actions reject zero or two selections without invoking the tool" {
  for name in 'Squish: Verify' 'Squish: Extract' 'Squish: Mount' 'Squish: Unmount'; do
    run_luciole "$name"
    [[ $RC -eq 1 ]]
    [[ ! -e $ARGVLOG ]]
    run_luciole "$name" "$WORK/a.sqsh" "$WORK/b.sqsh"
    [[ $RC -eq 1 ]]
    [[ ! -e $ARGVLOG ]]
  done
}

@test "Build actions reject no selection without invoking the tool" {
  for name in 'Squish: Build' 'Squish: Build with options'; do
    run_luciole "$name"
    [[ $RC -eq 1 ]]
    [[ ! -e $ARGVLOG ]]
  done
}

@test "a missing squish/unsquish on PATH fails instead of running" {
  mkdir -p "$WORK/no-tools"
  ln -s "$(command -v bash)" "$WORK/no-tools/bash"
  LUCIOLE_PATH="$WORK/no-tools" run_luciole 'Squish: Verify' "$WORK/a.sqsh"
  [[ $RC -eq 1 ]]
  [[ ! -e $ARGVLOG ]]
}

@test "the tool exit code propagates through exec" {
  STUB_EXIT=7 run_luciole 'Squish: Build' "$WORK/a"
  [[ $RC -eq 7 ]]
}
