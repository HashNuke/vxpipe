#!/usr/bin/env bash
set -euo pipefail
source bin/lib/livetests-telnyx-sip.sh
telnyx_machine_tag=machine
telnyx_test_tag=test
scratch="$(mktemp -d)"
trap 'rm -rf -- "$scratch"' EXIT

cleanup_request() {
  case "$2 $3" in
    "GET /credential_connections?"*)
      [[ "$3" == *"=$expected_name&page"* ]] || return 1
      echo '{"data":[]}' ;;
    "POST /credential_connections")
      jq -e --arg name "$expected_name" --argjson codecs "$expected_codecs" '
        select(.connection_name==$name and .tags==["test"] and
               .encrypted_media=="SRTP" and .inbound.codecs==$codecs) |
        {data:(. + {id:"42"})}' <&3 > "$scratch/response" || return 1
      echo '{"data":{"id":"42"}}' ;;
    "GET /credential_connections/42")
      jq "${mutation:-.}" "$scratch/response" ;;
    *) return 1 ;;
  esac
}

expected_name=machine-test-sip-tls
expected_codecs='["G711U"]'
unset VXPIPE_SIP_TEST_CODEC
sip_connection 123 | jq -e '.trunk=="42"' >/dev/null
export VXPIPE_SIP_TEST_CODEC=g722
expected_name=machine-test-sip-tls-g722
expected_codecs='["G722","G711U"]'
sip_connection 123 | jq -e '.trunk=="42"' >/dev/null
for mutation in '.data.inbound.codecs|=reverse' '.data.inbound.codecs=["G711U"]' '.data.tags=[]'; do
  if sip_connection 123 >/dev/null; then exit 1; fi
done
unset mutation
export VXPIPE_SIP_TEST_CODEC=unknown
if sip_connection 123 >/dev/null; then exit 1; fi
