#!/usr/bin/env bash
# Run a freshly built fx binary through quick commands. Each command must exit
# zero, print to stdout, and leave stderr empty.
set -euo pipefail

if [ "$#" -ne 1 ]; then
  printf 'usage: %s <fx-binary>\n' "$0" >&2
  exit 2
fi

binary="$1"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
umask 077
mkdir -p "$work_dir/home/.fx"

run_fx() {
  env -i HOME="$work_dir/home" FX_HOME="$work_dir/home/.fx" PATH="$PATH" \
    FX_DISABLE_KEYCHAIN=1 FX_SOUND=0 "$binary" "$@"
}

check() {
  local label="$1"
  shift
  if ! run_fx "$@" >"$work_dir/stdout" 2>"$work_dir/stderr"; then
    printf '::error title=Binary smoke test::fx %s exited with an error\n' "$label"
    cat "$work_dir/stderr" >&2
    return 1
  fi
  if [ ! -s "$work_dir/stdout" ]; then
    printf '::error title=Binary smoke test::fx %s printed nothing\n' "$label"
    return 1
  fi
  if [ -s "$work_dir/stderr" ]; then
    printf '::error title=Binary smoke test::fx %s wrote to stderr\n' "$label"
    cat "$work_dir/stderr" >&2
    return 1
  fi
  printf 'fx %s: ok\n' "$label"
}

check "--version" --version
check "help" help
# A clean fleet binary must refuse implicit routing; the configured smoke case
# uses the approved local no-credential connection, never a live provider.
if run_fx status --json >"$work_dir/stdout" 2>"$work_dir/stderr"; then
  printf '::error title=Binary smoke test::fx status admitted an unconfigured route\n' >&2
  exit 1
fi
grep -q 'set "provider"' "$work_dir/stderr"
cat > "$work_dir/home/.fx/settings.json" <<'EOF'
{"provider":"omlx","providers":{"omlx":{"protocol":"openai-chat-completions","base_url":"http://127.0.0.1:1/v1","auth":{"type":"none"}}},"models":{"omlx":"local"}}
EOF
check "status --json" status --json
