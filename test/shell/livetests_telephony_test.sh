#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
scratch="$(mktemp -d -t vxpipe-livetests-telephony.XXXXXXXX)"
trap 'rm -rf -- "$scratch"' EXIT

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

mkdir -p "$scratch/bin" "$scratch/api/telnyx" "$scratch/api/twilio"

# Fake curl backed by JSON state files for the Telnyx v2 and Twilio REST APIs
# that provisioning uses. Every call is logged with its argv and its stdin config.
cat > "$scratch/bin/curl" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
api="$FAKE_API_DIR"
method=GET body="" form=() url=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -X) method="$2"; shift 2 ;;
    -w|-H) shift 2 ;;
    -K) shift 2 ;;
    --data-binary) [[ "$2" == "@/dev/fd/3" ]] || exit 6; private_body="$(cat <&3)"; shift 2 ;;
    --data) body="$2"; shift 2 ;;
    --data-urlencode) form+=("$2"); shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
  esac
done
config="$(cat)"
printf 'ARGV %s %s %s %s\n' "$method" "$url" "$body" "${form[*]:-}" >> "$api/log"
printf 'CONFIG %s\n' "$config" >> "$api/log"

reply() { printf '%s\n%s' "$2" "$1"; exit 0; }
query() { sed -n "s/.*[?&]$1=\\([^&]*\\).*/\\1/p" <<< "$url" | sed 's/%2B/+/g'; }
next_id() { local n; n="$(cat "$api/next" 2>/dev/null || echo 100)"; echo $((n + 1)) > "$api/next"; echo "$n"; }
field() { local f; for f in "${form[@]}"; do [[ "$f" == "$1="* ]] && printf '%s' "${f#*=}"; done; }

path="${url#https://api.telnyx.com/v2}"
if [[ "$path" != "$url" ]]; then
  grep -q 'Authorization: Bearer ' <<< "$config" || reply 401 '{"errors":[{"detail":"no auth"}]}'
  path="${path%%\?*}"
  case "$method $path" in
    "GET /detail_records")
      if [[ ! -e "$api/cdr-pending" ]]; then
        touch "$api/cdr-pending"
        reply 200 "$(jq '.data[1].finished_at=null' "$api/records.json")"
      fi
      touch "$api/cdr-check"
      reply 200 "$(cat "$api/records.json")" ;;
    "GET /credential_connections")
      reply 200 "$(jq -c '{data:.}' "$api/telnyx/credential_connections.json")" ;;
    "GET /credential_connections/1234567890123456789")
      reply 200 "$(jq -c '{data:first}' "$api/telnyx/credential_connections.json")" ;;
    "POST /credential_connections")
      jq -e '.encrypted_media=="SRTP" and (.password|length)>=24 and (.user_name|test("^[A-Za-z0-9]{4,32}$"))' <<< "$private_body" > /dev/null || exit 5
      jq -c '[. + {id:"1234567890123456789"}]' <<< "$private_body" > "$api/telnyx/credential_connections.json"
      reply 201 "$(jq -c '{data:first}' "$api/telnyx/credential_connections.json")" ;;
    "GET /outbound_voice_profiles")
      name="$(query 'filter\[name\]\[contains\]')"
      reply 200 "$(jq -c --arg n "$name" '{data: [.[] | select(.name | contains($n))]}' "$api/telnyx/profiles.json")" ;;
    "POST /outbound_voice_profiles")
      id="$(next_id)"
      jq --argjson b "$body" --arg id "$id" '. + [$b + {id: $id}]' "$api/telnyx/profiles.json" > "$api/t" && mv "$api/t" "$api/telnyx/profiles.json"
      reply 201 "$(jq -c --argjson b "$body" --arg id "$id" '{data: ($b + {id: $id})}' <<< null)" ;;
    "GET /call_control_applications")
      name="$(query 'filter\[application_name\]\[contains\]')"
      reply 200 "$(jq -c --arg n "$name" '{data: [.[] | select(.application_name | contains($n))]}' "$api/telnyx/apps.json")" ;;
    "GET /call_control_applications/"*)
      id="${path##*/}"
      reply 200 "$(jq -c --arg id "$id" '{data:first(.[] | select(.id == $id))}' "$api/telnyx/apps.json")" ;;
    "POST /call_control_applications")
      id="$(next_id)"
      jq --argjson b "$body" --arg id "$id" '. + [$b + {id: $id}]' "$api/telnyx/apps.json" > "$api/t" && mv "$api/t" "$api/telnyx/apps.json"
      reply 201 "$(jq -c --argjson b "$body" --arg id "$id" '{data: ($b + {id: $id})}' <<< null)" ;;
    "PATCH /call_control_applications/"*)
      id="${path##*/}"
      jq --argjson b "$body" --arg id "$id" 'map(if .id == $id then . * $b else . end)' "$api/telnyx/apps.json" > "$api/t" && mv "$api/t" "$api/telnyx/apps.json"
      reply 200 "$(jq -c --arg id "$id" '{data: (.[] | select(.id == $id))}' "$api/telnyx/apps.json")" ;;
    "GET /phone_numbers")
      tag="$(query 'filter\[tag\]')"; number="$(query 'filter\[phone_number\]')"
      page="$(query 'page\[number\]')"; page="${page:-1}"
      reply 200 "$(jq -c --arg t "$tag" --arg p "$number" --argjson page "$page" '
        [.[] | select(($t == "" or ((.tags // []) | index($t))) and ($p == "" or .phone_number == $p))]
        | {data: .[(($page - 1) * 2):($page * 2)], meta: {total_pages: ((length / 2) | ceil)}}' "$api/telnyx/numbers.json")" ;;
    "GET /phone_numbers/"*)
      id="${path##*/}"
      if [[ -f "$api/telnyx/claim-on-read" ]]; then
        jq --arg id "$id" 'map(if .id == $id then .connection_id = "other-app" else . end)' \
          "$api/telnyx/numbers.json" > "$api/t" && mv "$api/t" "$api/telnyx/numbers.json"
      fi
      reply 200 "$(jq -c --arg id "$id" '{data: first(.[] | select(.id == $id))}' "$api/telnyx/numbers.json")" ;;
    "PATCH /phone_numbers/"*)
      id="${path##*/}"
      jq --argjson b "$body" --arg id "$id" 'map(if .id == $id then . + $b else . end)' "$api/telnyx/numbers.json" > "$api/t" && mv "$api/t" "$api/telnyx/numbers.json"
      reply 200 "$(jq -c --arg id "$id" '{data: (.[] | select(.id == $id))}' "$api/telnyx/numbers.json")" ;;
    "GET /available_phone_numbers")
      reply 200 "$(jq -c --slurpfile owned "$api/telnyx/numbers.json" '{data: [map(select(. as $p | ($owned[0] | map(.phone_number) | index($p)) | not))[0:1][] | {phone_number: .}]}' "$api/telnyx/available.json")" ;;
    "POST /number_orders")
      [[ -f "$api/telnyx/order_error" ]] && reply 422 "$(cat "$api/telnyx/order_error")"
      number="$(jq -r '.phone_numbers[0].phone_number' <<< "$body")"
      connection="$(jq -r '.connection_id' <<< "$body")"
      id="$(next_id)"
      jq --arg p "$number" --arg c "$connection" --arg id "$id" '. + [{id: $id, phone_number: $p, connection_id: $c, status: "active", tags: []}]' "$api/telnyx/numbers.json" > "$api/t" && mv "$api/t" "$api/telnyx/numbers.json"
      reply 200 '{"data":{"status":"success"}}' ;;
  esac
  reply 404 "{\"errors\":[{\"detail\":\"unexpected $method $path\"}]}"
fi

path="${url#https://api.twilio.com/2010-04-01/Accounts/}"
if [[ "$path" != "$url" ]]; then
  grep -q '^user = "AC' <<< "$config" || reply 401 '{"message":"no auth"}'
  [[ -f "$api/twilio/inactive" ]] && reply 401 '{"message":"authentication failed, account ACtestonly with status 4 is not active"}'
  path="/${path#*/}"
  path="${path%%\?*}"
  case "$method $path" in
    "GET /IncomingPhoneNumbers.json")
      name="$(query FriendlyName)"
      reply 200 "$(jq -c --arg n "$name" '{incoming_phone_numbers: [.[] | select(.friendly_name == $n)]}' "$api/twilio/numbers.json")" ;;
    "POST /IncomingPhoneNumbers.json")
      [[ -f "$api/twilio/purchase_error" ]] && reply 401 "$(cat "$api/twilio/purchase_error")"
      sid="PN$(next_id)"
      jq --arg s "$sid" --arg p "$(field PhoneNumber)" --arg f "$(field FriendlyName)" --arg v "$(field VoiceUrl)" --arg m "$(field VoiceMethod)" \
        '. + [{sid: $s, phone_number: $p, friendly_name: $f, voice_url: $v, voice_method: $m}]' "$api/twilio/numbers.json" > "$api/t" && mv "$api/t" "$api/twilio/numbers.json"
      reply 201 "$(jq -c --arg s "$sid" '.[] | select(.sid == $s)' "$api/twilio/numbers.json")" ;;
    "POST /IncomingPhoneNumbers/"*)
      sid="${path##*/}"; sid="${sid%.json}"
      jq --arg s "$sid" --arg v "$(field VoiceUrl)" --arg m "$(field VoiceMethod)" \
        'map(if .sid == $s then . + {voice_url: $v, voice_method: $m} else . end)' "$api/twilio/numbers.json" > "$api/t" && mv "$api/t" "$api/twilio/numbers.json"
      reply 200 "$(jq -c --arg s "$sid" '.[] | select(.sid == $s)' "$api/twilio/numbers.json")" ;;
    "GET /AvailablePhoneNumbers/US/Local.json")
      reply 200 "$(jq -c '{available_phone_numbers: [.[0:1][] | {phone_number: .}]}' "$api/twilio/available.json")" ;;
  esac
  reply 404 "{\"message\":\"unexpected $method $path\"}"
fi
echo "unexpected url $url" >&2
exit 7
FAKE

# Fake tailscale: the host node supplies the tailnet DNS suffix.
cat > "$scratch/bin/tailscale" <<'FAKE'
#!/usr/bin/env bash
[[ "$*" == "status --json" ]] && { echo '{"MagicDNSSuffix":"tail0000.ts.net"}'; exit 0; }
echo "unexpected tailscale call: $*" >&2
exit 1
FAKE

cat > "$scratch/bin/mix" <<'MIX'
#!/usr/bin/env bash
if [[ "$*" == *live_sip* ]]; then
  read -r setup || exit 9
  jq -e --slurpfile connection "$FAKE_API_DIR/telnyx/credential_connections.json" '
    .login.username == $connection[0][0].user_name and .login.password == $connection[0][0].password
    and .trunk == $connection[0][0].id' <<< "$setup" >/dev/null || exit 15
  setup="$(jq -c 'del(.login)' <<< "$setup")"
  if [[ "$*" == *live_sip_registration* ]]; then
    jq -e 'has("destination") | not' <<< "$setup" >/dev/null || exit 16
    if jq -e '.mode == "intervals"' <<< "$setup" >/dev/null; then
      echo intervals >> "$FAKE_API_DIR/order"
      exit "${FAKE_SIP_STATUS:-0}"
    fi
    if jq -e '.mode != "register"' <<< "$setup" >/dev/null; then
      [[ ! -e "$FAKE_API_DIR/reject-call" ]] || exit 17
      exit 0
    fi
    echo registration >> "$FAKE_API_DIR/order"
    exit "${FAKE_SIP_STATUS:-0}"
  fi
  jq -e --argjson setup "$setup" '
    any(.[]; .connection_id == $setup.trunk and .phone_number == $setup.destination)
    and any(.[]; .phone_number == $setup.origin and .connection_id != $setup.trunk)
    and $setup.ip == "8.8.8.8"' "$FAKE_API_DIR/telnyx/numbers.json" >/dev/null || exit 10
  if [[ -f "$FAKE_API_DIR/change-route" ]]; then
    jq --argjson setup "$setup" 'map(if .phone_number==$setup.destination then .connection_id="foreign" else . end)' \
      "$FAKE_API_DIR/telnyx/numbers.json" > "$FAKE_API_DIR/new"
    mv "$FAKE_API_DIR/new" "$FAKE_API_DIR/telnyx/numbers.json"
  fi
  stop="$(jq -er .stop <<< "$setup")" || exit 11
  date -u +%FT%TZ > "$stop.started"
  jq -nc --argjson call "$setup" '{data:[("inbound","outbound") |
    {direction:.,cli:$call.origin,cld:$call.destination,connection_id:$call.trunk,
     answered_at:"2026-01-01T00:00:00Z", finished_at:"2026-01-01T00:00:02Z",
     hangup_cause:"NORMAL_CLEARING"}]}' > "$FAKE_API_DIR/records.json"
  echo sip >> "$FAKE_API_DIR/order"
  if [[ "$*" == *live_sip_mixed* ]]; then
    [[ "$*" == *vxpipe_console/test/integration/live_telephony_test.exs* ]] || exit 24
    [[ -n "$TELEPHONY_TEST_PUBLIC_URL" && -n "$TELEPHONY_TEST_PORT" ]] || exit 25
    jq -e --arg app "$TELNYX_APP_ID" --arg ws "$TELNYX_TEST_FROM" --arg sip "$TELNYX_TEST_TO" \
      '.mode == "mixed" and .app == $app and .origin == $ws and .destination == $sip' <<< "$setup" >/dev/null || exit 26
    jq -c --arg app "$TELNYX_APP_ID" '.data |= map(select(.direction=="inbound") |
      .cli as $cli | .cli=.cld | .cld=$cli | .connection_id=$app | .is_callcontrol=true)' \
      "$FAKE_API_DIR/records.json" > "$FAKE_API_DIR/mixed"
    mv "$FAKE_API_DIR/mixed" "$FAKE_API_DIR/records.json"
    echo mixed >> "$FAKE_API_DIR/order"
  fi
  for mode in restart startup; do
    if [[ "$*" == *live_sip_"$mode"* ]]; then
      [[ "$*" == *vxpipe_console/test/integration/live_telephony_test.exs* ]] || exit 22
      jq -e --arg mode "$mode" '.mode == $mode' <<< "$setup" >/dev/null || exit 23
      echo "$mode" >> "$FAKE_API_DIR/order"
    fi
  done
  if [[ "$*" == *live_sip_loss* ]]; then
    [[ "$*" == *carrier_test.exs* ]] || exit 20
    jq -e '.mode == "loss"' <<< "$setup" >/dev/null || exit 21
    echo loss >> "$FAKE_API_DIR/order"
  fi
  if [[ "$*" == *live_sip_room* ]]; then
    [[ "$*" == *telnyx_call_harness_test.exs* ]] || exit 18
    jq -e '.mode == "room"' <<< "$setup" >/dev/null || exit 19
    echo room >> "$FAKE_API_DIR/order"
  fi
  if [[ "$*" == *live_sip_cancel* ]]; then
    jq -e '.mode == "cancel"' <<< "$setup" >/dev/null || exit 14
    jq -c '.data[] += {answered_at:null, hangup_cause:"ORIGINATOR_CANCEL"}' "$FAKE_API_DIR/records.json" > "$FAKE_API_DIR/cancelled"
    mv "$FAKE_API_DIR/cancelled" "$FAKE_API_DIR/records.json"
  fi
  if [[ -e "$FAKE_API_DIR/interrupt" ]]; then
    touch "$FAKE_API_DIR/connected"
    for _ in {1..100}; do
      if [[ -e "$stop" ]]; then
        jq -e --argjson s "$setup" 'any(.[]; .connection_id==$s.trunk)' "$FAKE_API_DIR/telnyx/numbers.json" >/dev/null || exit 12
        touch "$FAKE_API_DIR/disconnected"
        exit 1
      fi
      sleep 0.05
    done
    exit 13
  fi
  exit "${FAKE_SIP_STATUS:-0}"
fi
echo regular >> "$FAKE_API_DIR/order"
env | grep -E '^(TELNYX_APP_ID|TELNYX_TEST_FROM|TELNYX_TEST_TO|TELNYX_TEST_DESTINATION|TWILIO_TEST_FROM|TWILIO_TEST_DESTINATION)=' | sort > "$VXPIPE_LIVE_RUNNER_TEST_OUTPUT"
MIX
chmod +x "$scratch/bin/"*

reset_api() {
  rm -f "$scratch/state/vxp-test-rocksalt/telnyx-profile.json" "$scratch/api/telnyx/claim-on-read"
  echo '[]' > "$scratch/api/telnyx/profiles.json"
  echo '[]' > "$scratch/api/telnyx/apps.json"
  # Another machine's resources must never be touched or adopted.
  echo '[{"id":"9","phone_number":"+13125550100","tags":["vxp-test-wheeljack"],"connection_id":"wheeljack-app"}]' \
    > "$scratch/api/telnyx/numbers.json"
  echo '["+13125550142","+13125550143"]' > "$scratch/api/telnyx/available.json"
  rm -f "$scratch/api/telnyx/order_error" "$scratch/api/twilio/inactive"
  echo '[{"sid":"PN9","phone_number":"+14155550100","friendly_name":"vxp-test-wheeljack","voice_url":"https://wheeljack/voice","voice_method":"POST"}]' \
    > "$scratch/api/twilio/numbers.json"
  echo '["+14155550199"]' > "$scratch/api/twilio/available.json"
  : > "$scratch/api/log"
}

export FAKE_API_DIR="$scratch/api"
export VXPIPE_LIVETESTS_CURL_BIN="$scratch/bin/curl"
export VXPIPE_LIVETESTS_TAILSCALE_BIN="$scratch/bin/tailscale"
export VXPIPE_LIVE_PROVIDERS_MIX_BIN="$scratch/bin/mix"
export VXPIPE_LIVE_RUNNER_TEST_OUTPUT="$scratch/output"
export VXPIPE_LIVE_PROVIDERS_ENV_FILE="$scratch/credentials.fixture"
export VXPIPE_LIVETESTS_STATE_DIR="$scratch/state"
export VXP_TEST_MACHINE=rocksalt
cat > "$VXPIPE_LIVE_PROVIDERS_ENV_FILE" <<'ENV'
TELNYX_API_KEY=KEYtestonly
TWILIO_ACCOUNT_SID=ACtestonly
TWILIO_AUTH_TOKEN=twilio-token-test-only
ENV

livetests() { "$repo_root/bin/livetests" "$@"; }
log_has() { rg -q -F -- "$1" "$scratch/api/log"; }
url="https://vxp-test-rocksalt.tail0000.ts.net"

# Borrowing uses the two application identities and preserves the original inventory.
reset_api
echo '[{"id":"qa","application_name":"vxpipe-rocksalt-qa"},{"id":"test","application_name":"vxpipe-rocksalt-test"}]' > "$scratch/api/telnyx/apps.json"
echo '[{"id":"a","status":"active","connection_id":"qa","tags":["keep","vxpipe-rocksalt","vxp-rocksalt-test"]},{"id":"b","status":"active","connection_id":"qa","tags":["vxpipe-rocksalt","vxp-rocksalt-test"]},{"id":"reserved","connection_id":"qa","status":"active","tags":["vxpipe-rocksalt"]},{"id":"c","status":"active","connection_id":"test"}]' > "$scratch/api/telnyx/numbers.json"
original="$(jq -cS . "$scratch/api/telnyx/numbers.json")"
jq '. + [{"id":"foreign","application_name":"vxpipe-other-qa"}]' "$scratch/api/telnyx/apps.json" > "$scratch/apps"
mv "$scratch/apps" "$scratch/api/telnyx/apps.json"
if livetests telnyx:numbers plan vxpipe-other-qa; then fail "cross-machine plan accepted"; fi
livetests telnyx:numbers plan vxpipe-rocksalt-qa || fail "switch preview failed"
log_has 'ARGV PATCH' && fail "preview changed assignments"
livetests telnyx:numbers borrow vxpipe-rocksalt-qa || fail "borrow failed"
livetests telnyx:numbers borrow vxpipe-rocksalt-qa || fail "retry failed"
jq -e 'all(.[]; if .id == "reserved" then .connection_id == "qa" else .connection_id == "test" end)' "$scratch/api/telnyx/numbers.json" >/dev/null || fail "numbers not borrowed"
cp "$scratch/api/telnyx/apps.json" "$scratch/valid-apps"
jq 'map(if .id == "qa" then .application_name = "vxpipe-other-qa" else . end)' "$scratch/valid-apps" > "$scratch/api/telnyx/apps.json"
if livetests telnyx:numbers restore; then fail "restored across machine pools after rename"; fi
jq -e 'all(.[]; if .id == "reserved" then .connection_id == "qa" else .connection_id == "test" end)' "$scratch/api/telnyx/numbers.json" >/dev/null || fail "cross-pool restore occurred"
mv "$scratch/valid-apps" "$scratch/api/telnyx/apps.json"
jq 'map(if .id == "b" then .connection_id = "third" else . end)' "$scratch/api/telnyx/numbers.json" > "$scratch/new"
mv "$scratch/new" "$scratch/api/telnyx/numbers.json"
if livetests telnyx:numbers restore; then fail "stole externally reassigned number"; fi
jq -e '.[] | select(.id == "b" and .connection_id == "third")' "$scratch/api/telnyx/numbers.json" >/dev/null || fail "third application changed"
jq 'map(if .id == "b" then .connection_id = "test" else . end)' "$scratch/api/telnyx/numbers.json" > "$scratch/new"
mv "$scratch/new" "$scratch/api/telnyx/numbers.json"
livetests telnyx:numbers restore || fail "restore failed"
[[ "$(jq -cS . "$scratch/api/telnyx/numbers.json")" == "$original" ]] || fail "restore changed inventory"

# Fill a two-number requirement from both pools, even across inventory pages.
# A number in both pools counts once; assigned, inactive and untagged numbers are excluded.
reset_api
cat > "$scratch/api/telnyx/numbers.json" <<'JSON'
[
  {"id":"busy","phone_number":"+13125550100","status":"active","connection_id":"other-app","tags":["vxpipe-rocksalt","vxp-rocksalt-test"]},
  {"id":"untagged","phone_number":"+13125550101","status":"active","connection_id":null,"tags":[]},
  {"id":"inactive","phone_number":"+13125550102","status":"purchase-pending","connection_id":null,"tags":["vxpipe-rocksalt","vxp-rocksalt-test"]},
  {"id":"global-1","phone_number":"+13125550145","status":"active","connection_id":null,"tags":["vxpipe-rocksalt","vxp-rocksalt-test","keep-me"]},
  {"id":"machine-1","phone_number":"+13125550142","status":"active","connection_id":null,"tags":["vxpipe-rocksalt","vxp-rocksalt-test"]},
  {"id":"global-2","phone_number":"+13125550144","status":"active","connection_id":null,"tags":["vxpipe-test"]}
]
JSON
livetests telephony:provision > "$scratch/out" 2> "$scratch/err" || fail "did not reuse machine and shared pools"
app_id="$(jq -r '.[0].id' "$scratch/api/telnyx/apps.json")"
jq -e --arg app "$app_id" '[.[] | select(.connection_id == $app) | .id] | sort == ["global-1","machine-1"]' \
  "$scratch/api/telnyx/numbers.json" > /dev/null || fail "selected wrong pool numbers"
jq -e '.[] | select(.id == "global-1") | .tags | sort == ["keep-me","vxp-rocksalt-test","vxpipe-rocksalt"]' \
  "$scratch/api/telnyx/numbers.json" > /dev/null || fail "shared number tags not preserved and extended"
log_has 'POST https://api.telnyx.com/v2/number_orders' && fail "purchased instead of reusing pool"
profile="$scratch/state/vxp-test-rocksalt/telnyx-profile.json"
jq -e --arg app "$app_id" '.application_id == $app and .caller_number_id == "machine-1" and .receiver_number_id == "global-1"' \
  "$profile" > /dev/null || fail "caller and receiver roles not saved locally"
[[ "$(stat -c %a "$profile")" == 600 ]] || fail "profile is not private"

# Persisted roles survive reordered API responses and an extra assigned number.
jq --arg app "$app_id" 'reverse + [{id:"extra",phone_number:"+13125550103",status:"active",connection_id:$app,tags:["vxpipe-rocksalt","vxp-rocksalt-test"]}]' \
  "$scratch/api/telnyx/numbers.json" > "$scratch/t" && mv "$scratch/t" "$scratch/api/telnyx/numbers.json"
: > "$scratch/api/log"
livetests telephony:status > "$scratch/out"
rg -q '^telnyx number: \+13125550142$' "$scratch/out" || fail "saved caller changed"
rg -q '^telnyx second: \+13125550145$' "$scratch/out" || fail "saved receiver changed"
grep '^ARGV' "$scratch/api/log" | grep -qvE '^ARGV GET ' && fail "status changed carrier resources"

# A stale caller selection must not take the receiver's role or reclaim another app's number.
jq 'map(if .id == "machine-1" then .connection_id = "other-app" else . end)' \
  "$scratch/api/telnyx/numbers.json" > "$scratch/t" && mv "$scratch/t" "$scratch/api/telnyx/numbers.json"
livetests telephony:provision > "$scratch/out" 2> "$scratch/err" || fail "could not replace stale caller"
jq -e '.caller_number_id == "extra" and .receiver_number_id == "global-1"' "$profile" > /dev/null || fail "stale profile disturbed valid receiver"
jq -e '.[] | select(.id == "machine-1") | .connection_id == "other-app"' "$scratch/api/telnyx/numbers.json" > /dev/null || fail "reclaimed a busy number"

# Missing local state is recoverable from existing application assignments without buying.
rm "$profile"
: > "$scratch/api/log"
livetests telephony:provision > "$scratch/out" 2> "$scratch/err" || fail "did not rebuild missing profile"
grep '^ARGV' "$scratch/api/log" | grep -qvE '^ARGV GET ' && fail "recovery changed carrier resources"
jq -e '.caller_number_id != .receiver_number_id' "$profile" > /dev/null || fail "recovery selected a number twice"

# Recheck ownership immediately before assignment, including a change since discovery.
reset_api
echo '[{"id":"raced","phone_number":"+13125550142","status":"active","connection_id":null,"tags":["vxpipe-rocksalt","vxp-rocksalt-test"]}]' > "$scratch/api/telnyx/numbers.json"
touch "$scratch/api/telnyx/claim-on-read"
if livetests telephony:provision > "$scratch/out" 2> "$scratch/err"; then fail "accepted a number assigned during discovery"; fi
log_has 'PATCH https://api.telnyx.com/v2/phone_numbers/' && fail "overwrote a concurrent assignment"

# Exhaust the machine pool before using the shared pool; allocate exactly two.
reset_api
cat > "$scratch/api/telnyx/numbers.json" <<'JSON'
[
  {"id":"shared","phone_number":"+13125550101","status":"active","connection_id":null,"tags":["vxpipe-test"]},
  {"id":"local-1","phone_number":"+13125550142","status":"active","connection_id":null,"tags":["vxpipe-rocksalt","vxp-rocksalt-test"]},
  {"id":"local-2","phone_number":"+13125550143","status":"active","connection_id":null,"tags":["vxpipe-rocksalt","vxp-rocksalt-test"]},
  {"id":"local-3","phone_number":"+13125550144","status":"active","connection_id":null,"tags":["vxpipe-rocksalt","vxp-rocksalt-test"]}
]
JSON
livetests telephony:provision > "$scratch/out" 2> "$scratch/err" || fail "did not reuse machine pool"
jq -e '[.[] | select(.connection_id != null) | .id] == ["local-1","local-2"]' \
  "$scratch/api/telnyx/numbers.json" > /dev/null || fail "did not prefer exactly two machine numbers"

# Purchase only the shortage after consuming an available pool number.
reset_api
echo '[{"id":"local-1","phone_number":"+13125550142","status":"active","connection_id":null,"tags":["vxpipe-rocksalt","vxp-rocksalt-test"]}]' > "$scratch/api/telnyx/numbers.json"
livetests telephony:provision --allow-purchase > "$scratch/out" 2> "$scratch/err" || fail "did not fill the pool shortage"
[[ "$(rg -c '^ARGV POST https://api.telnyx.com/v2/number_orders ' "$scratch/api/log")" == 1 ]] || fail "bought more than the shortage"

# A Telnyx API error stops provisioning with a failure instead of reporting success.
reset_api
echo '{"errors":[{"detail":"Number is no longer available."}]}' > "$scratch/api/telnyx/order_error"
if livetests telephony:provision --allow-purchase > "$scratch/out" 2> "$scratch/err"; then
  fail "provision reported success after a Telnyx error"
fi
rg -q -F 'no longer available' "$scratch/err" || fail "Telnyx error not shown"
rg -q -F 'ready' "$scratch/out" && fail "provision printed ready after a Telnyx error"

# Twilio is optional: its errors are reported, Telnyx is still provisioned, and no secret leaks.
reset_api
echo '{"message":"Primary compliance profile is not approved."}' > "$scratch/api/twilio/purchase_error"
livetests telephony:provision --allow-purchase > "$scratch/out" 2> "$scratch/err" ||
  fail "a Twilio error stopped Telnyx provisioning"
rg -q -F 'compliance profile' "$scratch/err" || fail "Twilio error not shown"
rg -q -F 'twilio unavailable' "$scratch/out" || fail "unavailable Twilio not reported"
rg -q -F 'ACtestonly' "$scratch/err" && fail "account SID printed in an error"
rm "$scratch/api/twilio/purchase_error"

# Without --allow-purchase nothing is bought and the missing numbers are named.
reset_api
if livetests telephony:provision > "$scratch/out" 2> "$scratch/err"; then
  fail "provision without numbers succeeded"
fi
log_has 'POST https://api.telnyx.com/v2/number_orders' && fail "bought a Telnyx number without --allow-purchase"
log_has 'POST https://api.twilio.com/2010-04-01/Accounts/ACtestonly/IncomingPhoneNumbers.json' \
  && fail "bought a Twilio number without --allow-purchase"
rg -q -F -- '--allow-purchase' "$scratch/err" || fail "missing purchase flag not explained"

# With --allow-purchase every missing resource is created and wired.
reset_api
livetests telephony:provision --allow-purchase > "$scratch/out"
profile_id="$(jq -r '.[] | select(.name == "vxp-test-rocksalt") | .id' "$scratch/api/telnyx/profiles.json")"
[[ -n "$profile_id" ]] || fail "outbound profile not created"
[[ "$(jq -c '.[] | select(.name == "vxp-test-rocksalt") | .whitelisted_destinations' "$scratch/api/telnyx/profiles.json")" == '["US"]' ]] \
  || fail "outbound profile does not allow US"
app="$(jq -c '.[] | select(.application_name == "vxpipe-rocksalt-test")' "$scratch/api/telnyx/apps.json")"
[[ "$(jq -r '.webhook_event_url' <<< "$app")" == "$url/webhooks/platform/telnyx" ]] || fail "app webhook wrong: $app"
[[ "$(jq -r '.outbound.outbound_voice_profile_id' <<< "$app")" == "$profile_id" ]] || fail "profile not attached"
app_id="$(jq -r '.id' <<< "$app")"
number="$(jq -c '.[] | select(.phone_number == "+13125550142")' "$scratch/api/telnyx/numbers.json")"
[[ "$(jq -r '.connection_id' <<< "$number")" == "$app_id" ]] || fail "Telnyx number not assigned to the app"
[[ "$(jq -c '.tags | sort' <<< "$number")" == '["vxp-rocksalt-test","vxpipe-rocksalt"]' ]] || fail "Telnyx number not tagged"
# A second Telnyx number receives the Telnyx-to-Telnyx calls.
second="$(jq -c '.[] | select(.phone_number == "+13125550143")' "$scratch/api/telnyx/numbers.json")"
[[ "$(jq -r '.connection_id' <<< "$second")" == "$app_id" ]] || fail "second Telnyx number not assigned to the app"
[[ "$(jq -c '.tags | sort' <<< "$second")" == '["vxp-rocksalt-test","vxpipe-rocksalt"]' ]] || fail "second Telnyx number not tagged: $second"
rg -q -F '+13125550143' "$scratch/out" || fail "second Telnyx number not reported"
twilio="$(jq -c '.[] | select(.friendly_name == "vxp-test-rocksalt")' "$scratch/api/twilio/numbers.json")"
[[ "$(jq -r '.phone_number' <<< "$twilio")" == "+14155550199" ]] || fail "Twilio number not bought"
[[ "$(jq -r '.voice_url' <<< "$twilio")" == "$url/api/telephony/twilio/vxp-test-twilio/voice" ]] || fail "Twilio voice URL wrong"
rg -q -F '+13125550142' "$scratch/out" || fail "Telnyx number not reported"
rg -q -F '+14155550199' "$scratch/out" || fail "Twilio number not reported"

# Secrets travel only in curl's stdin config, never argv.
rg -q -F 'twilio-token-test-only' <(grep '^ARGV' "$scratch/api/log") && fail "Twilio token in argv"
rg -q -F 'KEYtestonly' <(grep '^ARGV' "$scratch/api/log") && fail "Telnyx key in argv"

# Existing applications must repair v1/default cost settings even when URLs match.
jq 'map(.webhook_api_version = "1" | .call_cost_in_webhooks = false)' \
  "$scratch/api/telnyx/apps.json" > "$scratch/app-drift.json"
mv "$scratch/app-drift.json" "$scratch/api/telnyx/apps.json"
livetests telephony:provision > "$scratch/out"
jq -e 'all(.[]; .webhook_api_version == "2" and .call_cost_in_webhooks == true)' \
  "$scratch/api/telnyx/apps.json" >/dev/null || fail "Telnyx v2/cost settings were not repaired"

# A second run finds everything and changes nothing.
: > "$scratch/api/log"
livetests telephony:provision --allow-purchase > "$scratch/out" 2>&1
grep '^ARGV' "$scratch/api/log" | grep -qvE '^ARGV GET ' && fail "second provision run changed something"
rg -q found "$scratch/out" || fail "second run did not report found resources"

# Drifted settings are repaired in place.
jq 'map(.webhook_event_url = "https://old.example/hook")' "$scratch/api/telnyx/apps.json" > "$scratch/t" && mv "$scratch/t" "$scratch/api/telnyx/apps.json"
jq 'map(if .friendly_name == "vxp-test-rocksalt" then .voice_url = "https://old.example/voice" else . end)' "$scratch/api/twilio/numbers.json" > "$scratch/t" && mv "$scratch/t" "$scratch/api/twilio/numbers.json"
livetests telephony:provision > /dev/null
[[ "$(jq -r '.[] | select(.application_name == "vxpipe-rocksalt-test") | .webhook_event_url' "$scratch/api/telnyx/apps.json")" == "$url/webhooks/platform/telnyx" ]] \
  || fail "app webhook not repaired"
[[ "$(jq -r '.[] | select(.friendly_name == "vxp-test-rocksalt") | .voice_url' "$scratch/api/twilio/numbers.json")" == "$url/api/telephony/twilio/vxp-test-twilio/voice" ]] \
  || fail "Twilio voice URL not repaired"

# The other machine's resources were never modified.
[[ "$(jq -r '.[] | select(.id == "9") | .connection_id' "$scratch/api/telnyx/numbers.json")" == wheeljack-app ]] || fail "touched wheeljack's Telnyx number"
[[ "$(jq -r '.[] | select(.sid == "PN9") | .voice_url' "$scratch/api/twilio/numbers.json")" == https://wheeljack/voice ]] || fail "touched wheeljack's Twilio number"

# telephony:status is read-only and reports what exists.
: > "$scratch/api/log"
livetests telephony:status > "$scratch/out"
grep '^ARGV' "$scratch/api/log" | grep -qvE '^ARGV GET ' && fail "telephony:status changed something"
rg -q -F '+13125550142' "$scratch/out" || fail "status missing Telnyx number"
rg -q -F "$app_id" "$scratch/out" || fail "status missing Telnyx app"

# Telephony runs export the discovered resources; each number calls the other.
printf 'TELEPHONY_TEST_PUBLIC_URL=%s\n' "$url" >> "$VXPIPE_LIVE_PROVIDERS_ENV_FILE"
: > "$scratch/api/log"
# The default run checks an encrypted call before the usual provider tests.
echo '[]' > "$scratch/api/telnyx/credential_connections.json"

cat > "$scratch/bin/ip" <<'STUB'
#!/usr/bin/env bash
echo '[{"prefsrc":"8.8.8.8"}]'
STUB
chmod +x "$scratch/bin/ip"
export PATH="$scratch/bin:$PATH"
before="$(jq -cS . "$scratch/api/telnyx/numbers.json")"
: > "$scratch/api/order"
livetests run --only live_sip_registration || fail "registration without a call"
[[ "$(cat "$scratch/api/order")" == registration ]] || fail "registration did not use the test connection"
[[ "$(jq -cS . "$scratch/api/telnyx/numbers.json")" == "$before" ]] || fail "registration changed routing"
: > "$scratch/api/order"
[[ ! -e "$scratch/api/cdr-check" ]] || fail "registration placed a call"
livetests run --only live_sip_intervals || fail "automatic SIP renewal failed"
[[ "$(cat "$scratch/api/order")" == intervals ]] || fail "expected only SIP renewal"
[[ "$(jq -cS . "$scratch/api/telnyx/numbers.json")" == "$before" ]] || fail "renewal changed routing"
[[ ! -e "$scratch/api/cdr-check" ]] || fail "renewal placed a call"
: > "$scratch/api/order"
livetests run || fail "default SIP and provider run"
[[ -e "$scratch/api/cdr-check" ]] || fail "default run skipped SIP call teardown"
[[ "$(jq -cS . "$scratch/api/telnyx/numbers.json")" == "$before" ]] || fail "default did not restore routing"
if grep -qE '(/ips|/ip_connections|password)' "$scratch/api/log"; then fail "unexpected SIP IP authorization or credentials in command line"; fi
[[ "$(cat "$scratch/api/order")" == $'sip\nregular' ]] || fail "missing automatic SIP check"
: > "$scratch/api/order"
FAKE_SIP_STATUS=4 livetests run && fail "default ignored failed SIP" || [[ $? == 4 ]] || fail "wrong default status"
[[ "$(cat "$scratch/api/order")" == $'sip\nregular' ]] || fail "SIP failure stopped remaining tests"
rm -f "$scratch/api/cdr-check"
touch "$scratch/api/reject-call"
livetests run --only live_sip && fail "routed without TLS listener" || [[ $? == 17 ]] || fail "missing preflight"
rm "$scratch/api/reject-call"
[[ ! -e "$scratch/api/cdr-check" ]] || fail "preflight changed routing"
FAKE_SIP_STATUS=4 livetests run apps/vxpipe_gateway/test/integration/sip/carrier_test.exs --only live_sip && fail "SIP failure ignored" || [[ $? == 4 ]] || fail "wrong SIP status"
[[ "$(jq -cS . "$scratch/api/telnyx/numbers.json")" == "$before" ]] || fail "SIP changed routing"
[[ "$(jq length "$scratch/api/telnyx/credential_connections.json")" == 1 ]] || fail "SIP trunk not reused"
: > "$scratch/api/order"
livetests run --only live_sip_cancel || fail "SIP cancellation test failed"
[[ "$(cat "$scratch/api/order")" == sip ]] || fail "SIP cancellation bypassed the dedicated runner"
: > "$scratch/api/order"
livetests run --only live_sip_room || fail "SIP room test failed"
[[ "$(cat "$scratch/api/order")" == $'sip\nroom' ]] || fail "SIP room bypassed the dedicated runner"
[[ "$(jq -cS . "$scratch/api/telnyx/numbers.json")" == "$before" ]] || fail "SIP room changed routing"
: > "$scratch/api/order"
livetests run --only live_sip_loss || fail "SIP loss test failed"
[[ "$(cat "$scratch/api/order")" == $'sip\nloss' ]] || fail "SIP loss bypassed the dedicated runner"
[[ "$(jq -cS . "$scratch/api/telnyx/numbers.json")" == "$before" ]] || fail "SIP loss changed routing"
for mode in restart startup mixed; do
  : > "$scratch/api/order"
  livetests run --only "live_sip_$mode" || fail "SIP $mode test failed"
  [[ "$(cat "$scratch/api/order")" == $'sip\n'"$mode" ]] || fail "SIP $mode bypassed the dedicated runner"
  [[ "$(jq -cS . "$scratch/api/telnyx/numbers.json")" == "$before" ]] || fail "SIP $mode changed routing"
done
# Ctrl+C reaches the foreground group. The dialog owner must still send BYE.
touch "$scratch/api/interrupt"
rm -f "$scratch/api/cdr-check"
python3 - "$repo_root/bin/livetests" "$scratch/api" <<'PY'
import os, pathlib, signal, subprocess, sys, time

api = pathlib.Path(sys.argv[2])
with subprocess.Popen([sys.argv[1], "run", "--only", "live_sip"], start_new_session=True) as runner:
    deadline = time.monotonic() + 15
    while not (api / "connected").exists():
        if runner.poll() is not None or time.monotonic() > deadline:
            sys.exit("fake SIP call never connected")
        time.sleep(0.05)
    os.killpg(runner.pid, signal.SIGINT)
    status = runner.wait(timeout=15)
    if not (api / "disconnected").exists():
        sys.exit("Ctrl+C stopped SIP before the guard could hang up")
    if status not in (130, -signal.SIGINT):
        sys.exit(f"unexpected Ctrl+C status {status}")
PY
rm "$scratch/api/interrupt"
[[ -e "$scratch/api/cdr-check" ]] || fail "interrupted SIP skipped carrier verification"
[[ "$(jq -cS . "$scratch/api/telnyx/numbers.json")" == "$before" ]] || fail "interrupt changed routing"
touch "$scratch/api/change-route"
if livetests run --only live_sip; then fail "lost externally changed route"; fi
rm "$scratch/api/change-route"
jq -e 'any(.[]; .connection_id=="foreign")' "$scratch/api/telnyx/numbers.json" >/dev/null || fail "stole an external route"
echo "$before" > "$scratch/api/telnyx/numbers.json"
livetests telnyx:sip:restore || fail "journal recovery"
jq '.[0].encrypted_media = null' "$scratch/api/telnyx/credential_connections.json" > "$scratch/t"
mv "$scratch/t" "$scratch/api/telnyx/credential_connections.json"
if livetests run --only live_sip; then fail "used trunk without SRTP"; fi
jq '.[0].encrypted_media = "SRTP" | .[0].tags=["vxp-rocksalt-test-other"]'  "$scratch/api/telnyx/credential_connections.json" > "$scratch/t"
mv "$scratch/t" "$scratch/api/telnyx/credential_connections.json"
if livetests run --only live_sip; then fail "used trunk with unrelated tag"; fi
: > "$scratch/api/log"
livetests run --only live_twilio apps/vxpipe_gateway/test/integration
grep '^ARGV' "$scratch/api/log" | grep -qvE '^ARGV GET ' && fail "run changed carrier state"
diff <(cat "$scratch/output") <(sort <<EOF
TELNYX_APP_ID=$app_id
TELNYX_TEST_FROM=+13125550142
TELNYX_TEST_TO=+13125550143
TELNYX_TEST_DESTINATION=+13125550143
TWILIO_TEST_FROM=+14155550199
TWILIO_TEST_DESTINATION=+13125550142
EOF
) || fail "discovered resources not exported"

# With Twilio unusable, telephony runs on Telnyx alone; an explicit Twilio selection fails.
touch "$scratch/api/twilio/inactive"
livetests run --only live_telephony apps/vxpipe_console/test/integration 2> "$scratch/err" ||
  fail "an inactive Twilio account stopped a Telnyx telephony run"
diff <(cat "$scratch/output") <(sort <<EOF
TELNYX_APP_ID=$app_id
TELNYX_TEST_FROM=+13125550142
TELNYX_TEST_TO=+13125550143
TELNYX_TEST_DESTINATION=+13125550143
EOF
) || fail "Telnyx-only resources not exported"
rg -q -F 'Twilio' "$scratch/err" || fail "unavailable Twilio not reported"
rg -q -F 'ACtestonly' "$scratch/err" && fail "account SID printed from a Twilio error"
rm -f "$scratch/output"
if livetests run --only live_twilio apps/vxpipe_gateway/test/integration 2> "$scratch/err"; then
  fail "a Twilio selection ran without Twilio"
fi
[[ ! -e "$scratch/output" ]] || fail "Twilio tests started without Twilio"
rm "$scratch/api/twilio/inactive"

# A run against an unprovisioned account names the fix and does not start tests.
reset_api
rm -f "$scratch/output"
if livetests run --only live_telnyx apps/vxpipe_gateway/test/integration 2> "$scratch/err"; then
  fail "run without provisioned resources succeeded"
fi
rg -q -F 'telephony:provision' "$scratch/err" || fail "missing provisioning not explained"
[[ ! -e "$scratch/output" ]] || fail "tests started without provisioned resources"

printf 'livetests telephony checks passed\n'
