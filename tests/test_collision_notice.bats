#!/usr/bin/env bats
# Reusing an output name is refused: a GUI run says so in a window, a piped caller
# gets the log line, and the archive that was already there is left untouched.

# bats runs every test in its own subshell, so exporting a fixture variable is
# local to that test on purpose — the stub tools read it from the environment.
# shellcheck disable=SC2030,SC2031
# shellcheck source=tests/helpers.bash
source "$(dirname -- "${BATS_TEST_FILENAME:?set}")/helpers.bash"
# shellcheck source=tests/stubs.bash
source "$(dirname -- "${BATS_TEST_FILENAME:?set}")/stubs.bash"

mkdir -p "$WORK/plain"
printf 'hello\n' >"$WORK/plain/a.txt"

@test 'a GUI run over an existing archive pops a refusal and builds nothing' {
  export DIALOGLOG="$WORK/dialog.log" MKLOG="$WORK/mk.log"
  stub_yad_argv
  stub_mksquashfs_argv
  use_stub_dir
  printf 'OLD\n' >"$WORK/data/out.sqsh"

  run_squish_in "$WORK/data" "$WORK/plain" -o "$WORK/data/out.sqsh"
  [[ $RC -eq 1 ]]
  grep -q -- '--error' "$DIALOGLOG"
  grep -q -- 'already exists' "$DIALOGLOG"
  # The refusal happens before mksquashfs runs, so nothing is appended to it.
  [[ ! -s "$MKLOG" ]]
  [[ "$(cat "$WORK/data/out.sqsh")" == 'OLD' ]]
  [[ ! -f "$WORK/data/out.sqsh.sha256" ]]
}

@test 'an inferred name that collides is renamed and the notice reaches stdout' {
  export MKLOG="$WORK/mk.log"
  stub_dialog_ready zenity
  stub_mksquashfs_argv
  use_stub_dir
  printf 'OLD\n' >"$WORK/data/plain.sqsh"
  printf 'OLD\n' >"$WORK/data/archive-$(date +%Y%m%d)-1.sqsh"

  run_squish_in "$WORK/data" "$WORK/plain" --pipe
  [[ $RC -eq 0 ]]
  [[ -f "$WORK/data/archive-$(date +%Y%m%d)-2.sqsh" ]]
  [[ "$(cat "$WORK/data/plain.sqsh")" == 'OLD' ]]
  [[ "$(cat "$WORK/data/archive-$(date +%Y%m%d)-1.sqsh")" == 'OLD' ]]
  grep -q -- "An archive named 'plain.sqsh' already exists." <<<"$OUT"
  grep -q -- "This build writes to 'archive-$(date +%Y%m%d)-2.sqsh' instead." <<<"$OUT"
}

@test 'a piped caller gets the refusal in the log, not in a window' {
  export DIALOGLOG="$WORK/dialog.log" MKLOG="$WORK/mk.log"
  stub_yad_argv
  stub_mksquashfs_argv
  use_stub_dir
  printf 'OLD\n' >"$WORK/data/out.sqsh"

  run_squish_in "$WORK/data" "$WORK/plain" -o "$WORK/data/out.sqsh" --pipe -c 3
  [[ $RC -eq 1 ]]
  # Never spoken on stdout: --pipe is machine-readable.
  [[ ! -s "$DIALOGLOG" ]]
  grep -q -- '\[ERROR\]' <<<"$OUT"
  grep -q -- 'squish does not append' <<<"$OUT"
  [[ "$(cat "$WORK/data/out.sqsh")" == 'OLD' ]]
  [[ ! -s "$MKLOG" ]]
}

@test 'a fresh build never lets mksquashfs append to an existing file' {
  export MKLOG="$WORK/mk.log"
  stub_dialog_ready zenity
  stub_mksquashfs_argv
  use_stub_dir

  run_squish_in "$WORK/data" "$WORK/plain" -o "$WORK/data/new.sqsh" -c 3 --pipe
  [[ $RC -eq 0 ]]
  grep -q -- 'Successfully created' <<<"$OUT"
  grep -q -- '-noappend' "$MKLOG"
}
