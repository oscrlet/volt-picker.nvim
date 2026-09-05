#!/usr/bin/env bash
# Run all picker harnesses. Exit non-zero if any harness fails.
#
# Usage: ./tests/picker/run_all.sh
#        ./tests/picker/run_all.sh B M Q     # subset by iter name
set -u
cd "$(dirname "$0")/../.."

iters=("$@")
if [ ${#iters[@]} -eq 0 ]; then
  iters=(B C E F H1 H2 H3 I J K L M N Q T X AH AK AK_clipboard AL AO AS AV AW AX AY BF BG BH BI BL BP)
fi

total_pass=0
total_fail=0
failed=()

# Run the stable adapter boundary contract first. Historical UI harnesses below
# may depend on host theme/clipboard geometry; their failure must not mask this
# compatibility gate. Disable ShaDa and swap for hermetic headless execution.
nvim --headless -i NONE -u tests/minimal_init.lua -c "set noswapfile" \
  -c "lua dofile('$PWD/tests/picker/snacks_adapter_spec.lua'); vim.g.volt_spec_ok = true" \
  -c "if !get(g:, 'volt_spec_ok', v:false) | cquit | endif" -c "qa!" || exit 1
nvim --headless -i NONE -u tests/minimal_init.lua -c "set noswapfile" \
  -c "lua dofile('$PWD/tests/picker/hint_bar_spec.lua'); vim.g.volt_spec_ok = true" \
  -c "if !get(g:, 'volt_spec_ok', v:false) | cquit | endif" -c "qa!" || exit 1
for spec in preview_provider_spec preview_provider_ui_spec responsive_preview_matrix_spec; do
  nvim --headless -i NONE -u tests/minimal_init.lua -c "set noswapfile" \
    -c "lua dofile('$PWD/tests/picker/${spec}.lua'); vim.g.volt_spec_ok = true" \
    -c "if !get(g:, 'volt_spec_ok', v:false) | cquit | endif" -c "qa!" || exit 1
done

for f in "${iters[@]}"; do
  path="tests/picker/iter_${f}.lua"
  if [ ! -f "$path" ]; then
    echo "SKIP iter$f (no file at $path)"
    continue
  fi
  out=$(nvim --headless -i NONE -u tests/minimal_init.lua -c "set noswapfile" \
    -c "lua dofile('$PWD/$path')" -c "qa!" 2>&1)
  rc=$?
  last=$(printf '%s\n' "$out" | grep -Eo '[0-9]+/[0-9]+ PASS' | tail -1)
  n=""
  m=""
  if [[ "$last" =~ ^([0-9]+)/([0-9]+)\ PASS$ ]]; then
    n="${BASH_REMATCH[1]}"
    m="${BASH_REMATCH[2]}"
  fi
  if [ $rc -eq 0 ] && [ -n "$n" ] && [ "$n" = "$m" ]; then
    printf "iter%-3s %s\n" "$f" "$last"
    total_pass=$((total_pass + n))
  else
    printf "iter%-3s FAIL  (%s)\n" "$f" "${last:-no-summary}"
    echo "$out" | grep -E "^FAIL" | sed 's/^/    /'
    failed+=("$f")
    total_fail=$((total_fail + 1))
    [ -n "$n" ] && total_pass=$((total_pass + n))
  fi
done

echo "─────────────────────"
echo "total assertions PASS: $total_pass"
if [ $total_fail -gt 0 ]; then
  echo "FAILED harnesses: ${failed[*]}"
  exit 1
fi
echo "all ${#iters[@]} harnesses green"
