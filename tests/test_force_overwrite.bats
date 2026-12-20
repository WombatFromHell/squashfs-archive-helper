#!/usr/bin/env bats
# -f overwrites instead of refusing: a build replaces an existing archive and
# its stale checksum pair, an extraction replaces a non-empty output directory.
# Without -f the refusals stay (test_collision_notice.bats covers the build one;
# the extract refusal is pinned here so both halves of the contract live together).

# shellcheck disable=SC2030,SC2031
# shellcheck source=tests/helpers.bash
source "$(dirname -- "${BATS_TEST_FILENAME:?set}")/helpers.bash"
# shellcheck source=tests/stubs.bash
source "$(dirname -- "${BATS_TEST_FILENAME:?set}")/stubs.bash"

mkdir -p "$WORK/plain"
printf 'hello\n' >"$WORK/plain/a.txt"

@test 'squish -f overwrites the existing archive and its stale checksum pair' {
  export MKLOG="$WORK/mk.log"
  stub_mksquashfs_argv
  use_stub_dir
  printf 'OLD\n' >"$WORK/data/out.sqsh"
  printf 'stale hash  out.sqsh\n' >"$WORK/data/out.sqsh.sha256"

  run_squish_in "$WORK/data" -f "$WORK/plain" -o "$WORK/data/out.sqsh" --pipe
  [[ $RC -eq 0 ]]
  # Overwrite means fresh: the model still refuses to append, and squish removed
  # the old file before it ran.
  grep -q -- '-noappend' "$MKLOG"
  [[ "$(cat "$WORK/data/out.sqsh")" != 'OLD' ]]
  # The stale pair is replaced by the new archive's checksum, not left behind.
  [[ "$(cat "$WORK/data/out.sqsh.sha256")" != 'stale hash  out.sqsh' ]]
}

@test 'squish -f keeps an inferred name instead of dodging to archive-DATE' {
  export MKLOG="$WORK/mk.log"
  stub_mksquashfs_argv
  use_stub_dir
  printf 'OLD\n' >"$WORK/data/plain.sqsh"

  run_squish_in "$WORK/data" -f "$WORK/plain" --pipe
  [[ $RC -eq 0 ]]
  # The stub records unquoted argv ($*), so match the bare path.
  grep -q -- "$WORK/data/plain.sqsh" "$MKLOG"
  [[ "$(cat "$WORK/data/plain.sqsh")" != 'OLD' ]]
}

@test 'unsquish refuses a non-empty output directory without -f' {
  stub_progress_emitters
  use_stub_dir
  : >"$WORK/data/archive.sqsh"
  mkdir -p "$WORK/out"
  printf 'junk\n' >"$WORK/out/junk.txt"

  run_unsquish_in "$WORK/run" --pipe -o "$WORK/out" "$WORK/data/archive.sqsh"
  [[ $RC -eq 1 ]]
  grep -q -- 'Refusing to overwrite' <<<"$OUT"
  [[ -f "$WORK/out/junk.txt" ]]
}

@test 'unsquish -f replaces a non-empty output directory' {
  stub_progress_emitters
  use_stub_dir
  : >"$WORK/data/archive.sqsh"
  mkdir -p "$WORK/out"
  printf 'junk\n' >"$WORK/out/junk.txt"

  run_unsquish_in "$WORK/run" -f -y --pipe -o "$WORK/out" "$WORK/data/archive.sqsh"
  [[ $RC -eq 0 ]]
  grep -q -- 'Successfully extracted' <<<"$OUT"
  # Overwrite means fresh: the old directory's contents are gone, not merged with.
  [[ ! -e "$WORK/out/junk.txt" ]]
}
