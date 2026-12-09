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
#   TEST_MESSAGE        "1" sends one clearly labelled test message and stops,
#                       without reading or writing the state file
#   DRY_RUN             "1" prints the message instead of sending it, and does not
#                       write the state file
set -u

HEALTH_URL="${HEALTH_URL:-https://scorezone-api.onrender.com/healthz}"
CHAT_ID="${CHAT_ID:-1345354719}"
STATE_FILE="${STATE_FILE:-.alert-state}"
API_BASE="${TELEGRAM_API_BASE:-https://api.telegram.org}"
DRY_RUN="${DRY_RUN:-0}"
TEST_MESSAGE="${TEST_MESSAGE:-0}"

now_cairo() { TZ=Africa/Cairo date '+%d %b, %H:%M'; }

# Send one message. Returns non-zero only when a message had to go out and did
# not, which is what makes the workflow run fail and say so in the log.
send_message() {
    if [ "$DRY_RUN" = "1" ]; then
        echo "--- would send ---"
        printf '%s\n' "$1"
        echo "------------------"
        return 0
    fi
    if [ -z "${BOT_TOKEN:-}" ]; then
        echo "::error::BOT_TOKEN is not set in this repository's Actions secrets; the alert could not be sent."
        return 1
    fi
    resp=$("${CURL:-curl}" -sS -m 20 -X POST "$API_BASE/bot$BOT_TOKEN/sendMessage" \
        --data-urlencode "chat_id=$CHAT_ID" \
        --data-urlencode "text=$1" \
        --data-urlencode "disable_web_page_preview=true" 2>/dev/null || true)
    if ! printf '%s' "$resp" | jq -e '.ok == true' >/dev/null 2>&1; then
        echo "::error::Telegram refused the message: $resp"
        return 1
    fi
    return 0
}

# A test run sends one labelled message and touches nothing else, so it can be
# used to prove the alert reaches his chat without pretending an outage.
if [ "$TEST_MESSAGE" = "1" ]; then
    send_message "🧪 اختبار تنبيه: لو وصلتك الرسالة دي يبقى تنبيهات الأعطال شغالة. مفيش عطل حصل." || exit 1
    echo "test message sent"
    exit 0
fi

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
        reason="مفيش رد من السيرفر (timeout أو DNS)"
    elif [ "$code" = "200" ]; then
        reason="رد HTTP 200 بس الـ health check قال مش تمام"
    else
        reason="HTTP $code"
    fi
    text="🔴 Score Zone: الـ API واقف
$HEALTH_URL مش بيرد صح ($reason)
التطبيق مش هيفتح لحد ما Render يرجع.
$(now_cairo) Cairo"
else
    text="🟢 Score Zone: الـ API رجع
بيرد عادي تاني، والتطبيق شغال.
$(now_cairo) Cairo"
fi

send_message "$text" || exit 1

echo "message sent: $now"
if [ "$DRY_RUN" != "1" ]; then
    printf '%s %s\n' "$now" "$(TZ=Africa/Cairo date +%F)" > "$STATE_FILE"
fi
