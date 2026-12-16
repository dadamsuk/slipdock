#!/bin/sh
# A quick check on the file a coding agent just wrote (#4950).
#
# Claude Code runs this as a PostToolUse hook on Write, Edit and MultiEdit
# (.claude/settings.json), with the tool's input as JSON on stdin. It checks
# the one file the tool wrote:
#
#   .ex, .exs, .heex under lib/, test/, config/  mix format --check-formatted
#   .ex, .exs under cli/                         the same, from cli/
#   .go under daemon/                            gofmt -l
#   .js under assets/js/                         node --check (syntax only: the
#                                                repository has no JS formatter)
#
# A problem is one line on stderr, naming the file and the command that fixes
# it, and exit 2: Claude Code shows that line to the agent. Everything else
# (a clean file, any other file, a missing tool, a project not built yet, a
# check over AGENT_CHECK_TIMEOUT seconds, 10 by default) is exit 0 with no
# output. It never blocks the write, which has already happened, and it never
# compiles: a project whose dependencies aren't built is left alone.
#
# The repository is $CLAUDE_PROJECT_DIR when set, else this script's parent.

limit=${AGENT_CHECK_TIMEOUT:-10}

if [ -n "$CLAUDE_PROJECT_DIR" ]; then
  root=$CLAUDE_PROJECT_DIR
else
  root=$(dirname "$0")/..
fi
root=$(cd "$root" 2>/dev/null && pwd -P) || exit 0

# The file path from the tool's input: the first "file_path" string.
input=$(cat)
file=$(printf '%s\n' "$input" |
  sed -n 's/.*"file_path"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' |
  head -n 1)
[ -n "$file" ] || exit 0

# Relative to the repository, resolving links (macOS's /var is /private/var).
case $file in
  /*) ;;
  *) file=$root/$file ;;
esac
[ -f "$file" ] || exit 0
dir=$(cd "$(dirname "$file")" 2>/dev/null && pwd -P) || exit 0
abs=$dir/$(basename "$file")
# A file outside the repository stays absolute and matches no check below.
rel=${abs#"$root"/}

out=$(mktemp "${TMPDIR:-/tmp}/agent_check.XXXXXX") || exit 0
trap 'rm -f "$out" "$out.late"' EXIT

# Runs a command in $2.. from directory $1 with its output in $out, killed
# after $limit seconds. Sets $status; a check that was killed is 124. The
# watcher stops its own sleep and exits 0 when told to, so the shell has no
# killed job to report.
run_limited() {
  (cd "$1" && shift && exec "$@") >"$out" 2>&1 &
  pid=$!
  (
    trap 'kill "$nap" 2>/dev/null; exit 0' TERM
    sleep "$limit" &
    nap=$!
    wait "$nap"
    : >"$out.late"
    kill -TERM "$pid"
  ) >/dev/null 2>&1 &
  watcher=$!
  { wait "$pid"; } 2>/dev/null
  status=$?
  kill -TERM "$watcher" 2>/dev/null
  wait "$watcher" 2>/dev/null
  [ -e "$out.late" ] && status=124
}

say() {
  printf '%s\n' "$1" >&2
  exit 2
}

# The Mix environment whose build holds the formatter's plugins, or nothing
# when the project has dependencies that aren't built: formatting would then
# compile them, which is the agent's own `mix` to do.
mix_env_for() {
  if [ ! -f "$1/mix.exs" ] || ! grep -Eq 'import_deps|plugins' "$1/.formatter.exs" 2>/dev/null; then
    echo "${MIX_ENV:-dev}"
    return
  fi
  for env in ${MIX_ENV:-} test dev; do
    if [ -d "$1/_build/$env/lib" ]; then
      echo "$env"
      return
    fi
  done
}

check_mix() {
  # $1 the directory whose .formatter.exs covers the file, $2 the path from it
  command -v mix >/dev/null 2>&1 || exit 0
  env=$(mix_env_for "$1")
  [ -n "$env" ] || exit 0
  MIX_ENV=$env
  export MIX_ENV
  run_limited "$1" mix format --check-formatted "$2"
  if [ "$status" -ne 0 ] && grep -q 'not formatted' "$out"; then
    if [ "$1" = "$root" ]; then
      say "\`$rel\` is not formatted: run \`mix format $rel\`"
    else
      say "\`$rel\` is not formatted: run \`cd cli && mix format $2\`"
    fi
  fi
  exit 0
}

case $rel in
  lib/*.ex | lib/*.exs | lib/*.heex | test/*.ex | test/*.exs | test/*.heex | config/*.ex | config/*.exs)
    check_mix "$root" "$rel"
    ;;
  cli/*.ex | cli/*.exs)
    check_mix "$root/cli" "${rel#cli/}"
    ;;
  daemon/*.go)
    command -v gofmt >/dev/null 2>&1 || exit 0
    run_limited "$root" gofmt -l "$rel"
    if [ "$status" -eq 0 ] && [ -s "$out" ]; then
      say "\`$rel\` is not formatted: run \`gofmt -w $rel\`"
    fi
    ;;
  assets/js/*.js)
    command -v node >/dev/null 2>&1 || exit 0
    run_limited "$root" node --check "$rel"
    if [ "$status" -ne 0 ] && [ "$status" -ne 124 ]; then
      error=$(grep -m 1 'Error' "$out")
      say "\`$rel\` does not parse${error:+ ($error)}: run \`node --check $rel\`"
    fi
    ;;
esac
exit 0
