#!/usr/bin/env bash
# Score Zone: outside watch for the API on Render.
#
# One run asks the health URL once. If the answer changed since the last run,
# it sends one Telegram message and records the new answer; if it did not
# change, it sends nothing. That is what keeps a long outage to one alert and a
# recovery to one message, no matter how often the schedule runs.
#
# The state lives in a small file in this repository (.alert-state), committed
# by the workflow, so it survives between runs without any other service.
#
# Environment (all optional except BOT_TOKEN when a message must go out):
#   HEALTH_URL          default https://scorezone-api.onrender.com/healthz
#   CHAT_ID             default 1345354719 (the admin chat)
#   BOT_TOKEN           the @scorezone1bot token; a GitHub secret
#   STATE_FILE          default .alert-state
#   TELEGRAM_API_BASE   default https://api.telegram.org (tests point this at a fake)
#   DRY_RUN             "1" prints the message instead of sending it, and does not
#                       write the state file
set -u

HEALTH_URL="${HEALTH_URL:-https://scorezone-api.onrender.com/healthz}"
CHAT_ID="${CHAT_ID:-1345354719}"
STATE_FILE="${STATE_FILE:-.alert-state}"
API_BASE="${TELEGRAM_API_BASE:-https://api.telegram.org}"
DRY_RUN="${DRY_RUN:-0}"

now_cairo() { TZ=Africa/Cairo date '+%H:%M, %d %b'; }

# One request. A cold Render service can take a minute to answer, so the
# timeout is generous; a hung service and a dead one look the same here.
raw=$("${CURL:-curl}" -sS -m 90 -w '\n%{http_code}' "$HEALTH_URL" 2>/dev/null || true)
code=$(printf '%s\n' "$raw" | tail -n 1)
body=$(printf '%s\n' "$raw" | sed '$d')
ok=$(printf '%s' "$body" | jq -r 'if type == "object" then (.ok // false) else false end' 2>/dev/null || echo false)

if [ "$code" = "200" ] && [ "$ok" = "true" ]; then
    now=up
else
    now=down
fi

# The file holds "<state> <date>". The date is rewritten every run so the
# workflow makes one small commit a day, which is what keeps GitHub from
# disabling the schedule after 60 days without repository activity.
was_line=$(cat "$STATE_FILE" 2>/dev/null | tr -d '\r' || true)
was=${was_line%% *}
[ -n "$was" ] || was=up

echo "health: HTTP ${code:-no-answer}, ok=${ok:-unknown} -> ${now} (last run: ${was})"

if [ "$now" = "$was" ]; then
    echo "no change: no message"
    if [ "$DRY_RUN" != "1" ]; then
        printf '%s %s\n' "$now" "$(TZ=Africa/Cairo date +%F)" > "$STATE_FILE"
    fi
    exit 0
fi

if [ "$now" = "down" ]; then
    if [ -z "${code:-}" ]; then
        reason="no answer from the server (timeout or DNS)"
    elif [ "$code" = "200" ]; then
        reason="it answered HTTP 200 but its health check said not ok"
    else
        reason="HTTP $code"
    fi
    text="🔴 Score Zone API is down
$HEALTH_URL did not answer properly ($reason) at $(now_cairo) Cairo.
The app will not load until Render is back up."
else
    text="🟢 Score Zone API is back at $(now_cairo) Cairo.
It answers normally again."
fi

if [ "$DRY_RUN" = "1" ]; then
    echo "--- would send ---"
    printf '%s\n' "$text"
    echo "------------------"
    exit 0
fi

if [ -z "${BOT_TOKEN:-}" ]; then
    echo "::error::BOT_TOKEN is not set in this repository's Actions secrets; the alert could not be sent."
    exit 1
fi

resp=$("${CURL:-curl}" -sS -m 20 -X POST "$API_BASE/bot$BOT_TOKEN/sendMessage" \
    --data-urlencode "chat_id=$CHAT_ID" \
    --data-urlencode "text=$text" \
    --data-urlencode "disable_web_page_preview=true" 2>/dev/null || true)

if ! printf '%s' "$resp" | jq -e '.ok == true' >/dev/null 2>&1; then
    echo "::error::Telegram refused the message: $resp"
    exit 1
fi

echo "message sent: $now"
if [ "$DRY_RUN" != "1" ]; then
    printf '%s %s\n' "$now" "$(TZ=Africa/Cairo date +%F)" > "$STATE_FILE"
fi
