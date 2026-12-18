#!/usr/bin/env bash
set -euo pipefail

source bin/lib/livetests-telnyx-sip.sh
[[ "$(sip_registrar eu primary)" == 185.246.41.140 ]]
[[ "$(sip_registrar eu secondary)" == 185.246.41.141 ]]
[[ "$(sip_registrar us primary)" == 192.76.120.10 ]]
[[ "$(sip_registrar us secondary)" == 64.16.250.10 ]]
if sip_registrar us bad || sip_registrar unknown primary; then exit 1; fi

telnyx_machine_tag=machine
telnyx_test_tag=test
numbers='[{"id":"1","connection_id":"42","status":"active","tags":["test","machine"]},{"id":"2","connection_id":"43","connection_name":"other","status":"active","tags":["test","machine"]}]'
telnyx_number_inventory() { printf '%s\n' "$numbers"; }
sip_split_pair 42 other | jq -e '.caller.id=="2" and .receiver.id=="1"' >/dev/null
if sip_split_pair 42 different; then exit 1; fi
baseline=$numbers
for change in '.[1].tags=[]' '.[0].status="inactive"' '.[1].connection_id="42"' '.+.[0:1]' '.[1].id="1"'; do
  numbers=$(jq "$change" <<<"$baseline")
  if sip_split_pair 42 other; then exit 1; fi
done

# No number, outbound voice profile or reusable TLS login can enter the UDP check.
ip=192.0.2.1
region=us
role=primary
mix_bin=udp_fixture
udp_fixture() {
  jq -e '.region=="us" and .role=="primary" and .ip=="192.0.2.1" and .trunk=="42" and
    (.login.password|length)>=40 and (has("destination")|not)' >/dev/null
}
cleanup_request() {
  case "$2 $3" in
    "POST /credential_connections")
      jq -e '(.connection_name|contains("udp")) and (.outbound==null) and .tags==["test"]' <&3 >/dev/null || return 1
      echo '{"data":{"id":"42"}}' ;;
    "DELETE /credential_connections/42") echo removed >&4 ;;
    "GET /credential_connections?"*) echo verified >&4; echo '{"data":[]}' ;;
    *) return 1 ;;
  esac
}
[[ "$(sip_udp_test 4>&1)" == $'removed\nverified' ]]
udp_fixture() { cat >/dev/null; return 13; }
if output="$(sip_udp_test 4>&1)"; then exit 1; fi
[[ "$output" == $'removed\nverified' ]]
grep -q 'live_sip_failover) run_sip failover' bin/livetests
