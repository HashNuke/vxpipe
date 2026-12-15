#!/usr/bin/env bash
set -euo pipefail

source bin/lib/livetests-telnyx-sip.sh
scratch="$(mktemp -d)"
trap 'rm -rf -- "$scratch"' EXIT
journal="$scratch/journal"
trunk=123
echo '{"origin":"+100","destination":"+200","trunk":"123"}' > "$journal"
echo '2026-01-01T00:00:00Z' > "$scratch/stop.started"
report() { echo "$*"; }
cleanup_error() { echo "$*" >&2; return 1; }
cleanup_request() {
  [[ "$1 $2" == 'telnyx GET' && "$3" == *'filter[connection_id]='"${record_id:-123}"'&filter[started_at][gte]=2026-01-01T00:00:00Z'* ]] || return 1
  echo "$records"
}
# Advance the polling deadline without a real carrier or wall-clock wait.
sleep() { SECONDS=$((SECONDS+90)); }

records='{"data":[]}'
sip_passed=false
sip_confirm_end "$scratch/stop" >"$scratch/out" 2>&1 || { echo 'empty records after a failed dial blocked recovery'; exit 1; }
grep -q 'unconfirmed' "$scratch/out" || exit 1
touch "$scratch/stop.answered"
if sip_confirm_end "$scratch/stop"; then echo 'missing records after answer released recovery'; exit 1; fi
rm "$scratch/stop.answered"
sip_passed=true
if sip_confirm_end "$scratch/stop"; then echo 'missing records confirmed a successful run'; exit 1; fi

sip_passed=false
records='{"data":[{"connection_id":123,"cli":"100","cld":"200","finished_at":null}]}'
if sip_confirm_end "$scratch/stop"; then echo 'an open leg passed verification'; exit 1; fi
records='{"data":[{"connection_id":123,"cli":"100","cld":"200","finished_at":"2026-01-01T00:00:15Z"}]}'
sip_confirm_end "$scratch/stop" || exit 1
touch "$scratch/stop.answered"
if sip_confirm_end "$scratch/stop"; then echo 'unanswered records released an answered call'; exit 1; fi
records="$(jq -c '.data[0] += {answered_at:"2026-01-01T00:00:01Z",direction:"outbound",hangup_cause:"ORIGINATOR_CANCEL"} | .data += [.data[0] + {direction:"inbound"}]' <<< "$records")"
sip_confirm_end "$scratch/stop" || { echo 'finished legs after a failed test blocked recovery'; exit 1; }
sip_passed=true
if sip_confirm_end "$scratch/stop"; then echo 'abnormal hangup passed a successful run'; exit 1; fi
records="$(jq -c '.data[].hangup_cause="NORMAL_CLEARING"' <<< "$records")"
sip_confirm_end "$scratch/stop" || exit 1
records="$(jq -c '.data |= .[:1]' <<< "$records")"
if sip_confirm_end "$scratch/stop"; then echo 'one answered direction confirmed both'; exit 1; fi
echo '{"origin":"+100","destination":"+200","trunk":"123","mode":"cancel"}' > "$journal"
rm "$scratch/stop.answered"
records="$(jq -c '.data[0] += {answered_at:null, hangup_cause:"ORIGINATOR_CANCEL"}' <<< "$records")"
if sip_confirm_end "$scratch/stop"; then echo 'one cancelled direction confirmed both'; exit 1; fi
records="$(jq -c '.data += [.data[0] + {direction:"inbound"}]' <<< "$records")"
sip_confirm_end "$scratch/stop" || { echo 'finished pre-answer cancellation was rejected'; exit 1; }
records="$(jq -c '.data[] += {answered_at:"2026-01-01T00:00:01Z",hangup_cause:"NORMAL_CLEARING"}' <<< "$records")"
if sip_confirm_end "$scratch/stop"; then echo 'answered call passed pre-answer cancellation'; exit 1; fi
echo '{"origin":"+100","destination":"+200","trunk":"123","mode":"mixed","app":"456"}' > "$journal"
record_id=456
records="$(jq -c '.data |= map(select(.direction=="inbound") | . + {connection_id:"456",is_callcontrol:true})' <<< "$records")"
if sip_confirm_end "$scratch/stop"; then echo 'wrong direction confirmed a SIP to WebSocket call'; exit 1; fi
records="$(jq -c '.data[0] += {cli:"200",cld:"100"}' <<< "$records")"
sip_confirm_end "$scratch/stop" || { echo 'finished Call Control receiver was rejected'; exit 1; }
records="$(jq -c '.data += [.data[0]]' <<< "$records")"
if sip_confirm_end "$scratch/stop"; then echo 'duplicate receiver passed the mixed test'; exit 1; fi
records="$(jq -c '.data |= .[:1] | .data[0].is_callcontrol=false' <<< "$records")"
if sip_confirm_end "$scratch/stop"; then echo 'unverified receiver passed the mixed test'; exit 1; fi
echo 'SIP carrier record checks passed'
