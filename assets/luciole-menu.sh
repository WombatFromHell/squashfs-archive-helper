#!/usr/bin/env bash
# Luciole hub menu: pick one action from .squish-actions/<hub> via
# `noctalia dmenu` and exec it with Luciole's selection ("$@") unchanged.
# A minimal stand-in for upstream luciole-scripts' .category-menu.sh: no
# i18n, no subfolders, no Categories back — just our two hubs.
set -u

if (($# < 1)); then
  echo "Usage: $0 <Squish|Unsquish> [selection...]" >&2
  exit 2
fi
hub="$1"
shift
SCRIPT_DIR="${BASH_SOURCE[0]%/*}"
[[ $SCRIPT_DIR == "${BASH_SOURCE[0]}" ]] && SCRIPT_DIR=.
hub_dir="$SCRIPT_DIR/$hub"
if [[ ! -d $hub_dir ]]; then
  echo "$0: unknown hub: $hub" >&2
  exit 2
fi
if ! command -v noctalia &>/dev/null; then
  echo "$0: 'noctalia' is required for the dmenu picker." >&2
  exit 1
fi

shopt -s nullglob
targets=() labels=()
declare -A used=()
for f in "$hub_dir"/*; do
  [[ -f $f && -x $f ]] || continue
  label="${f##*/}"
  label="${label#Squish: }"
  if [[ ${used[$label]+set} ]]; then
    n=2
    while [[ ${used["$label ($n)"]+set} ]]; do n=$((n + 1)); done
    label="$label ($n)"
  fi
  used[$label]=1
  labels+=("$label")
  targets+=("$f")
done
if ((${#labels[@]} == 0)); then
  exit 0
fi

# Cancel (picker failure or empty selection) is a no-op, not an error.
selection="$(printf '%s\n' "${labels[@]}" | noctalia dmenu -p "$hub")" || exit 0
[[ -n $selection ]] || exit 0

for i in "${!labels[@]}"; do
  if [[ ${labels[$i]} == "$selection" ]]; then
    target="${targets[$i]}"
    # The picker only ever offers files from this hub; refuse anything else.
    case "$target" in
    "$hub_dir"/*) exec "$target" "$@" ;;
    *)
      echo "$0: refusing to run $target" >&2
      exit 1
      ;;
    esac
  fi
done

echo "$0: unknown selection: $selection" >&2
exit 1
