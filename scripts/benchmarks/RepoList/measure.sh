#!/usr/bin/env bash
# PERF-02 在实验二进制上用 Instruments 记录滚动区间，无需附加到正式应用。
set -euo pipefail
cd "$(dirname "$0")/../../.."
source scripts/lib/debug-build-environment.sh
starcat_select_stable_xcode
cd "build/repo-list-lab${LAB_SUFFIX:-}"
umask 077
size="${1:-2000}"
first="${2:-1}"
last="${3:-5}"
experiment="${4:-trace}"
folder="results/${experiment}-${size}"
mkdir -p "$folder"
shasum -a 256 StarcatListLab lengths.txt

# 每组独立进程，轮换顺序，先检查退出码和实际工作量，再单独分析轨迹。
for ((round=first; round<=last; round++)); do
  case "$((round % 3))" in
    1) order="S A B" ;;
    2) order="A B S" ;;
    0) order="B S A" ;;
  esac
  if [[ "$experiment" == "layout" ]]; then
    if ((round % 2)); then order="S P"; else order="P S"; fi
  fi
  for variant in ${LAB_VARIANTS:-$order}; do
    name="$PWD/$folder/${round}-${variant}"
    if [[ -e "$name.json" || -e "$name.trace" ]]; then
      echo "Existing run: $name"
      exit 1
    fi
    echo "$(date '+%T') $experiment $size $round $variant"
    arguments=("$PWD/StarcatListLab" "$variant" "$size" "$PWD/lengths.txt" "$experiment")
    if [[ "$experiment" == trace || "$experiment" == pixel || "$experiment" == hot ]]; then
      xcrun xctrace record --template "Time Profiler" --instrument Hitches --instrument os_signpost \
        --time-limit 100s --no-prompt --output "$name.trace" --target-stdout "$name.log" \
        --launch -- "${arguments[@]}" >"$name.record" 2>&1
      grep '^{' "$name.log" > "$name.json"
      for schema in hitches os-signpost; do
        query="/trace-toc/run/data/table[@schema=\"$schema\"]"
        if [[ "$schema" == os-signpost ]]; then
          query="/trace-toc/run/data/table[@schema=\"os-signpost\" and @target-pid=\"SINGLE\" and not(@category)]"
        fi
        xcrun xctrace export --input "$name.trace" --xpath "$query" --output "$name.$schema.xml" >>"$name.record" 2>&1
      done
    else
      timeout 125 "${arguments[@]}" > "$name.json" 2> "$name.log"
    fi
    jq -ec '{renderer, count, onscreen, ready_ms, steady_rows, steady_pixels, duration:((.fixed_ms // .paged_ms // .pixel_ms)|add), last:(.fixed_last // .paged_last // .pixel_last), maxError:((.fixed_errors // .paged_errors // .pixel_errors)|max), peak:.max_rss_mib}' "$name.json"
  done
done
