# Preserve a valid report even when a benchmark or its validation fails.
SCRIPT_DIR=${0:A:h}
ROOT_DIR=${SCRIPT_DIR:h}
work="$(mktemp -d "${TMPDIR:-/tmp}/palate-report.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT
report="$work/report.json"

report_value() {
  /usr/bin/plutil -extract "$1" raw -expect "$2" -o - "$report" 2>/dev/null || true
}

save_report() {
  local result="$1" run_status="$2"
  shift 2
  if (( argv[(I)--help] || argv[(I)-h] )) && grep -q '^Usage: Palate' "$report"; then
    cat "$report"
    exit "$run_status"
  fi
  if [[ ! -s "$report" ]]; then
    print -u2 "Profiler produced no JSON output"
    exit 1
  fi
  /usr/bin/plutil -convert json -o /dev/null "$report"
  mkdir -p -- "${result:h}"
  /usr/bin/install -m 600 "$report" "$result"
  cat "$report"
  if (( run_status != 0 )); then exit "$run_status"; fi
  [[ "$(report_value status string)" == ok ]] || exit 1
}

run_profiler() {
  local app="$1" result="$2" launcher="$3" run_status=0
  shift 3
  if [[ ! -d "$app" || ! -x "$launcher" ]]; then
    print -u2 "Cannot launch profiler at $app with $launcher"
    exit 1
  fi
  "$launcher" -n -W --stdout "$report" --stderr "$work/stderr" "$app" --args "$@" || run_status=$?
  if [[ -s "$work/stderr" ]]; then cat "$work/stderr" >&2; fi
  save_report "$result" "$run_status" "$@"
}
