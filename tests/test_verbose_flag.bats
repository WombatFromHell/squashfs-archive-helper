#!/usr/bin/env bats
# -v: the build's own stdout/stderr reaches the terminal. The dialog pipeline
# routes bare percentages into a gauge and drops whatever else the tool printed
# when it is killed, so a failure message can vanish; verbose never opens it.

# bats runs every test in its own subshell, so exporting a fixture variable is
# local to that test on purpose — the stub tools read it from the environment.
# shellcheck disable=SC2030,SC2031
# shellcheck source=tests/helpers.bash
source "$(dirname -- "${BATS_TEST_FILENAME:?set}")/helpers.bash"
# shellcheck source=tests/stubs.bash
source "$(dirname -- "${BATS_TEST_FILENAME:?set}")/stubs.bash"

# Each test picks its own mksquashfs model: both write the same stub path, so
# the one chosen has to be the last one written.
make_source() { printf 'data\n' >"$WORK/data/src.txt"; }
@test "-v prints mksquashfs's own lines and opens no compression gauge" {
  stub_progress_emitters
  stub_yad_receipt
  export RECEIPT="$WORK/receipt"
  : >"$RECEIPT"
  use_stub_dir
  make_source
  run_squish -v "$WORK/data" -o "$WORK/out.sqsh"
  [[ $RC -eq 0 ]]
  grep -q 'Parallel model emitter' <<<"$OUT"
  # The gauge text is recorded in the dialog argv; verbose must never get there.
  run ! grep -q 'Compressing' "$RECEIPT"
}

@test "-v drops the -percentage flag the gauge reads" {
  stub_mksquashfs_argv
  stub_yad_receipt
  export MKLOG="$WORK/mklog"
  : >"$MKLOG"
  use_stub_dir
  make_source
  run_squish --verbose "$WORK/data" -o "$WORK/out.sqsh"
  [[ $RC -eq 0 ]]
  grep -q -- '-progress' "$MKLOG"
  run ! grep -q -- '-percentage' "$MKLOG"
}

@test "-v shows unsquashfs's own lines and feeds no gauge percentages" {
  stub_progress_emitters
  stub_yad_receipt
  export RECEIPT="$WORK/receipt"
  : >"$RECEIPT"
  use_stub_dir
  printf 'archive bytes\n' >"$WORK/data/a.sqsh"
  (cd "$WORK/data" && sha256sum a.sqsh >a.sqsh.sha256)
  run_unsquish_in "$WORK/data" "$WORK/data/a.sqsh" -v -o "$WORK/extracted"
  [[ $RC -eq 0 ]]
  grep -q 'Parallel model extractor' <<<"$OUT"
  # Bare percentages only exist when -percentage is passed; verbose must not pass it.
  run ! grep -q '^100$' <<<"$OUT"
  run ! grep -q 'Extracting' "$RECEIPT"
}

