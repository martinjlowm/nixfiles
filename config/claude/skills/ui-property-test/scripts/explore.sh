#!/usr/bin/env bash
# Explores one route of a signed-in web app with Bombadil.
#
#   UI_TOKEN=<key> explore.sh <origin> <route> <spec.ts> <trace file> [bombadil flags]
#
# Pass `--time-limit 60s --exit-on-violation` to explore, or `--reproduce <trace>`
# to replay a trace. Exit 0: every property held. Exit 2: a property was violated.
# Anything else: the run itself failed and says nothing about the app.
set -euo pipefail

origin="${1:?an origin is required}"
route="${2:?a route is required}"
spec="${3:?a specification file is required}"
trace="${4:?a trace file is required}"
shift 4
token="${UI_TOKEN:?UI_TOKEN is required}"
export AGENT_BROWSER_SESSION="ui-property-test"

page="${origin%/}/${route#/}"
separator='?'
case "$page" in *\?*) separator='&' ;; esac

fail() {
  echo "explore: $*" >&2
  exit 1
}

trap 'agent-browser close >/dev/null 2>&1 || true' EXIT
agent-browser close >/dev/null 2>&1 || true

# A dev server compiles a route on its first request, which can outlast the
# browser's own load timeout.
curl --silent --insecure --output /dev/null --max-time 300 "$page" || fail "$page did not answer"

# The app moves the key from the URL to session storage, which belongs to the
# tab. The second load is on the clean URL, because a stack trace quotes the URL
# its document loaded from.
agent-browser open "$page${separator}token=$token" >/dev/null 2>&1 || fail "the signed-in page did not load"
agent-browser wait --load networkidle >/dev/null 2>&1 || true
agent-browser open "$page" >/dev/null 2>&1 || fail "the page did not load"
agent-browser wait --load networkidle >/dev/null 2>&1 || true
current="$(agent-browser get url | tail -n 1)"
case "$current" in
  "${origin%/}"/auth/*) fail "the app sent the session to sign-in" ;;
  "${origin%/}"/*) ;;
  *) fail "the page left $origin" ;;
esac

endpoint="$(agent-browser get cdp-url | tail -n 1 | sed -E 's#^wss?://([^/]+)/.*#http://\1#')"
# Bombadil attaches to the first page target and does not navigate it.
curl --silent --fail "$endpoint/json/list" |
  jq -r --arg origin "${origin%/}/" '.[] | select(.type == "page" and (.url | startswith($origin) | not)) | .id' |
  while read -r target; do curl --silent --output /dev/null "$endpoint/json/close/$target"; done
[ "$(curl --silent --fail "$endpoint/json/list" | jq '[.[] | select(.type == "page")] | length')" = 1 ] ||
  fail "the browser holds more than one page"

mkdir -p "$(dirname "$trace")"
status=0
bombadil browser test-external --remote-debugger "$endpoint" --width 1440 --height 900 \
  --output-path "$trace" --output-path-overwrite "$@" "$page" "$spec" 2>&1 |
  sed "s/${token//\//\\/}/<token>/g" || status="${PIPESTATUS[0]}"
exit "$status"
