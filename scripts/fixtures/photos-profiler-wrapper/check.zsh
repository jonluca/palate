# Run the wrapper against a private app and capture its complete command line.
work="$(mktemp -d "${TMPDIR:-/tmp}/palate-wrapper.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT
export PALATE_SKIP_PHOTOS_PROFILER_BUILD=1
export PALATE_PHOTOS_PROFILER_APP="$work/PalatePhotosProfiler.app"
export PALATE_PHOTOS_PROFILER_OPEN_COMMAND="${0:A:h}/fake-open.sh"
export PALATE_PHOTOS_PROFILER_FAKE_REPORT="$work/report.json"
export PALATE_PHOTOS_AUTHORIZATION_TIMEOUT_SECONDS=""
mkdir "$PALATE_PHOTOS_PROFILER_APP"

run_case() {
  local name="$1" expected="$2" message="${3:-}" actual=0
  export PALATE_PHOTOS_PROFILE_RESULT="$work/$name.json"
  export PALATE_PHOTOS_PROFILER_FAKE_ARGUMENTS="$work/$name.args"
  shift 2
  if (( $# )); then shift; fi
  zsh "$wrapper" "$@" > "$work/stdout" 2> "$work/stderr" || actual=$?
  if (( actual != expected )) || grep -q 'Could not extract value' "$work/stderr" \
    || { [[ -n "$message" ]] && ! grep -Fq "$message" "$work/stderr"; }; then
    print -u2 "$name expected exit $expected and '$message', got $actual"
    cat "$work/stderr" >&2
    return 1
  fi
  if (( expected == 2 )); then
    [[ ! -e "$PALATE_PHOTOS_PROFILER_FAKE_ARGUMENTS" ]]
  else
    cmp "$PALATE_PHOTOS_PROFILER_FAKE_REPORT" "$PALATE_PHOTOS_PROFILE_RESULT"
    cmp "$PALATE_PHOTOS_PROFILER_FAKE_REPORT" "$work/stdout"
    [[ "$(stat -f '%Lp' "$PALATE_PHOTOS_PROFILE_RESULT")" == 600 ]]
    if [[ "$(stat -f '%Lp' "$work")" != 700 ]]; then
      print -u2 "Saving a report changed permissions on its parent directory"
      return 1
    fi
  fi
}

assert_option_value() {
  awk -v option="$1" -v expected="$2" '
    previous == option && $0 == expected { found = 1 }
    { previous = $0 }
    END { exit !found }
  ' "$PALATE_PHOTOS_PROFILER_FAKE_ARGUMENTS"
}
