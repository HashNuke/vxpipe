# Only published registrar sockets can select the host route.
sip_registrar() {
  case "$1:$2" in
    eu:primary) echo 185.246.41.140 ;;
    eu:secondary) echo 185.246.41.141 ;;
    us:primary) echo 192.76.120.10 ;;
    us:secondary) echo 64.16.250.10 ;;
    *) return 1 ;;
  esac
}

# Explicit split-pool mode. The caller stays on its existing connection.
# Only the QA receiver uses the normal route journal.
sip_split_pair() {
  telnyx_number_inventory | jq -ce --arg machine "$telnyx_machine_tag" --arg test "$telnyx_test_tag" --arg app "$1" --arg source "$2" '
    map(select(.status=="active" and ((.tags // [])|contains([$machine,$test])))) |
    select(length==2) | {caller:map(select(.connection_name==$source and .connection_id!=$app))|first,
    receiver:map(select(.connection_id==$app))|first} |
    select(.caller.id and .receiver.id and .caller.id!=.receiver.id and (.caller.connection_id|test("^[0-9]+$")))'
}

# Sourced by bin/livetests. Only bind a directly attached, public IPv4 address.
sip_local_ip() {
  ip -j -4 route get "$1" | python3 -c '
import ipaddress, json, sys
route, = json.load(sys.stdin)
address = ipaddress.IPv4Address(route["prefsrc"])
if not address.is_global or address.is_multicast:
    sys.exit("live SIP needs a directly routed public IPv4 address")
print(address)'
}

# Use only the tagged credential connection for this machine. Never expose
# the generated login to curl arguments, the journal, exported variables or logs.
sip_connection() {
  local profile="$1" connections desired body id
  local sip_name="$telnyx_machine_tag-test-sip-tls" codecs
  case "${VXPIPE_SIP_TEST_CODEC:-pcmu}" in
    pcmu) codecs='["G711U"]' ;;
    g722) sip_name+="-g722"; codecs='["G722","G711U"]' ;;
    *) return 1 ;;
  esac
  connections="$(cleanup_request telnyx GET "/credential_connections?filter[connection_name][contains]=$sip_name&page[size]=250" |
    jq -ce --arg name "$sip_name" 'select((.meta.total_pages // 1) <= 1) |
      [.data[] | select(.connection_name == $name)] | select(length <= 1)')" || return 1
  desired="$(jq -nc --argjson codecs "$codecs" --arg name "$sip_name" --arg profile "$profile" --arg tag "$telnyx_test_tag" '
    {connection_name:$name, tags:[$tag], active:true, encrypted_media:"SRTP",
     dtmf_type:"RFC 2833", anchorsite_override:"Amsterdam, Netherlands",
     inbound:{ani_number_format:"+E.164",dnis_number_format:"+e164",
              codecs:$codecs,prack_enabled:false,channel_limit:1},
     outbound:{outbound_voice_profile_id:$profile,channel_limit:1}}')" || return 1
  if [[ "$connections" == '[]' ]]; then
    body="$(python3 -c '
import json, secrets, sys
data = json.load(sys.stdin)
data.update(user_name="vx"+secrets.token_hex(10), password=secrets.token_hex(24))
print(json.dumps(data))' <<< "$desired")" || return 1
    id="$(cleanup_request telnyx POST /credential_connections -H 'Content-Type: application/json' \
      --data-binary @/dev/fd/3 3<<< "$body" | jq -er '.data.id')" || return 1
  else
    id="$(jq -er --arg tag "$telnyx_test_tag" 'first | select(.tags==[$tag]) | .id' <<< "$connections")" || return 1
  fi
  [[ "$id" =~ ^[0-9]+$ ]] || return 1
  cleanup_request telnyx GET "/credential_connections/$id" |
    jq -ce --arg id "$id" --argjson desired "$desired" '.data | select(
      .id==$id and .tags==$desired.tags and .connection_name==$desired.connection_name and
      .encrypted_media=="SRTP" and .inbound.codecs==$desired.inbound.codecs and
      .outbound.outbound_voice_profile_id==$desired.outbound.outbound_voice_profile_id and
      contains($desired) and (.user_name | test("^[A-Za-z0-9]{4,32}$")) and
      (.password | type=="string" and length>=8 and length<=128)) |
      {trunk:.id,login:{username:.user_name,password:.password}}'
}

# Telnyx returns connection_id as a JSON integer on /ips. Normalize before
# handing it to jq, whose double representation can lose the last digits.
sip_ip_response() {
  python3 -c '
import json, sys
response = json.load(sys.stdin)
data = response["data"]
for record in data if isinstance(data, list) else [data]:
    record["connection_id"] = str(record["connection_id"])
json.dump(response, sys.stdout)'
}

sip_ips() {
  telnyx_api GET '/ips?page[size]=250' | sip_ip_response |
    jq -ce 'select((.meta.total_pages // 1) <= 1) | .data | arrays'
}

sip_number_route() {
  local id="$1" number="$2"
  telnyx_api GET "/phone_numbers/$id" |
    jq -er --arg id "$id" --arg phone "$number" --arg machine "$telnyx_machine_tag" --arg test "$telnyx_test_tag" '
      .data | select(.id == $id and .phone_number == $phone and .status == "active" and
      ((.tags // []) as $t | ($t | index($machine)) != null and ($t | index($test)) != null)) | .connection_id | strings'
}

sip_route() {
  local id="$1" phone="$2" from="$3" to="$4" current
  current="$(sip_number_route "$id" "$phone")" || return 1
  [[ "$current" != "$to" ]] || return 0
  [[ "$current" == "$from" ]] || return 1
  telnyx_api PATCH "/phone_numbers/$id" "$(jq -nc --arg to "$to" '{connection_id:$to}')" |
    jq -e --arg id "$id" --arg to "$to" '.data | .id == $id and .connection_id == $to' >/dev/null || return 1
  [[ "$(sip_number_route "$id" "$phone")" == "$to" ]]
}

# The live process owns the dialogs. A direct trunk has no Call Control ID.
sip_request_hangup() {
  local journal="$node_dir/sip-route.json" token
  [[ -f "$journal" ]] || return 0
  token="$(jq -er '.token' "$journal")" && [[ "$token" =~ ^[[:alnum:]]{8}$ ]] || return 1
  (umask 077; touch "$node_dir/sip-stop-$token") || return 1
  report telnyx SIP 'hangup requested, check the live runner for carrier confirmation'
}

# Call records settle asynchronously. Only count the dedicated trunk and the
# exact pair for this run. Preserve 64-bit identifiers before comparing in jq.
sip_confirm_end() {
  local stop="$1" started path outcome seen=false deadline=$((SECONDS + 75))
  [[ -f "$stop.started" ]] || return 0
  local require_answer="$sip_passed"
  if [[ -f "$stop.answered" ]]; then require_answer=true; fi
  started="$(cat "$stop.started")" || return 1
  [[ "$started" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] || return 1
  # A mixed on-net call can produce only the receiving application's record.
  # The SIP caller independently waits for its confirmed BYE in ExUnit.
  local record_connection="$trunk"
  if jq -e '.mode == "mixed"' "$journal" >/dev/null; then
    record_connection="$(jq -er '.app | strings | select(test("^[0-9]+$"))' "$journal")" || return 1
  fi
  path="/detail_records?filter[record_type]=sip-trunking&filter[connection_id]=$record_connection&filter[started_at][gte]=$started&page[size]=100"
  while (( SECONDS < deadline )); do
    outcome="$(cleanup_request telnyx GET "$path" | sip_ip_response |
      jq -er --argjson passed "$sip_passed" --argjson answered_call "$require_answer" --slurpfile run "$journal" '
        def digits: tostring | ltrimstr("+");
        $run[0] as $r |
        select((.meta.total_pages // 1) <= 1) | .data | arrays |
        (if $r.mode=="mixed" then $r.app else $r.trunk end) as $connection |
        map(select(.connection_id==$connection and
          ([.cli,.cld] | map(digits) | sort) == ([$r.origin,$r.destination] | map(digits) | sort))) |
        map(select(.answered_at != null)) as $answered |
        if length == 0 then "absent"
        elif any(.[]; .finished_at | type!="string" or length==0) then "pending"
        elif $passed and $r.mode=="cancel" then
          if ($answered|length)==0 and (map(.direction)|sort)==["inbound","outbound"] and
             all(.[]; has("answered_at")) then "ended" else "pending" end
        elif ($answered|length)==0 and ($answered_call|not) then "ended"
        elif $r.mode=="mixed" then
          if length==1 and ($answered|length)==1 and .[0].direction=="inbound" and
             .[0].is_callcontrol==true and
             (.[0].cli|digits)==($r.destination|digits) and (.[0].cld|digits)==($r.origin|digits) and
             (($passed|not) or .[0].hangup_cause=="NORMAL_CLEARING") then "ended" else "pending" end
        elif ($answered|map(.direction)|sort)==["inbound","outbound"] and
             (($passed|not) or all($answered[]; .hangup_cause=="NORMAL_CLEARING")) then "ended"
        else "pending" end')" || return 1
    case "$outcome" in
      ended) report telnyx SIP 'carrier records confirm termination'; return 0 ;;
      pending) seen=true ;;
    esac
    sleep 3
  done
  if [[ "$require_answer" == false && "$seen" == false ]]; then
    # A rejected local submission need never produce a carrier record. Preserve
    # the test failure but do not permanently lock out future routing changes.
    report telnyx SIP 'unconfirmed failed dial, no matching carrier records' >&2
    return 0
  fi
  cleanup_error 'SIP termination not confirmed by Telnyx, check the dedicated trunk before retrying'
}

sip_restore() {
  local app trunk name id phone ip record token stop failed=false
  [[ -f "$journal" ]] || return 0
  IFS=$'\t' read -r app trunk name id phone ip < <(
    jq -er '[.app,.trunk,.name,.id,.destination,.ip] | select(all(.[];type=="string" and length>0)) | @tsv' "$journal"
  ) || return 1
  [[ "$name" == "$telnyx_test_app" || "$name" == "$telnyx_qa_app" ]] || return 1
  if [[ "$(switch_application_id "$name")" != "$app" ]] || ! sip_route "$id" "$phone" "$trunk" "$app"; then
    failed=true
  fi
  # Only older interrupted IP runs can have a temporary IP to release.
  if jq -e 'has("credential_connection") | not' "$journal" >/dev/null; then
    record="$(sip_ips | jq -er --arg ip "$ip" --arg trunk "$trunk" '
      [.[] | select(.connection_id==$trunk and .ip_address==$ip and .port==25060)] |
      select(length<=1) | first.id // "absent"')" || return 1
    if [[ "$record" != absent ]]; then
      [[ "$record" =~ ^[0-9]+$ ]] || return 1
      telnyx_api DELETE "/ips/$record" >/dev/null || return 1
      sip_ips | jq -e --arg id "$record" 'all(.[]; .id != $id)' >/dev/null || return 1
    fi
  fi
  [[ "$failed" == false ]] || return 1
  report telnyx SIP 'original routing verified'
  token="$(jq -r '.token // empty' "$journal")" || return 1
  if [[ -n "$token" ]]; then
    [[ "$token" =~ ^[[:alnum:]]{8}$ ]] || return 1
    stop="$node_dir/sip-stop-$token"
    sip_confirm_end "$stop" || return 1
    rm -f -- "$stop" "$stop.started" "$stop.answered" || return 1
  fi
  rm -- "$journal"
}

# Keep the owner alive until the guard has had a chance to end both dialogs.
# Waiting here also keeps the route assigned until the SIP exchange finishes.
sip_interrupt() {
  trap '' HUP INT TERM
  sip_request_hangup || report telnyx SIP 'could not request early termination' >&2
  wait
  exit "$1"
}

sip_udp_remove() {
  cleanup_request telnyx DELETE "/credential_connections/$1" >/dev/null || return 1
  cleanup_request telnyx GET "/credential_connections?filter[connection_name][contains]=$telnyx_machine_tag-udp-&page[size]=250" |
    jq -e --arg prefix "$telnyx_machine_tag-udp-" --arg id "$1" '
      ((.meta.total_pages // 1) <= 1) and (.data|type=="array") and
      all(.data[]; .id != $id and (.connection_name | startswith($prefix) | not))' >/dev/null
}

# A dedicated, short-lived login without a voice profile or numbers. Never
# reuse the encrypted connection or expose the generated secret to argv.
sip_udp_test() (
  set -e
  local body id
  body="$(python3 - "$telnyx_machine_tag" "$telnyx_test_tag" <<'PY'
import json, secrets, sys
print(json.dumps(dict(connection_name=sys.argv[1]+"-udp-"+secrets.token_hex(8),
                      tags=[sys.argv[2]], active=True, encrypted_media="SRTP",
                      user_name="vx"+secrets.token_hex(10),password=secrets.token_hex(24))))
PY
)"
  id="$(cleanup_request telnyx POST /credential_connections -H 'Content-Type: application/json' \
        --data-binary @/dev/fd/3 3<<< "$body" | jq -er '.data.id | strings | select(test("^[0-9]+$"))')" || die "could not create isolated UDP fixture"
  trap 'sip_udp_remove "$id" || die "verify removal of temporary UDP credential connections"' EXIT
  jq -c --arg ip "$ip" --arg region "$region" --arg role "$role" --arg id "$id" \
    '{trunk:$id,ip:$ip,region:$region,role:$role,login:{username:.user_name,password:.password}}' <<< "$body" |
    "$mix_bin" test --only live_sip_udp apps/vxpipe_gateway/test/integration/sip/carrier_test.exs 9>&-
)

run_sip() (
  set -e
  source "$repo_root/bin/lib/livetests-call-cleanup.sh"
  require_carrier_credentials optional
  umask 077
  mkdir -p "$node_dir"
  exec 9>"$node_dir/number-switch.lock"
  flock -n 9 || die "another number switch is active"
  sip_passed=false
  journal="$node_dir/sip-route.json"
  sip_restore || die "cannot recover earlier SIP assignment, journal retained"
  [[ "$1" != restore ]] || exit 0
  command -v setsid >/dev/null || die "live SIP requires setsid"

  region="${VXPIPE_SIP_TEST_REGION:-eu}"
  role="${VXPIPE_SIP_TEST_REGISTRAR:-primary}"
  registrar="$(sip_registrar "$region" "$role")" || die "expected eu or us and primary or secondary"
  ip="$(sip_local_ip "$registrar")" || die "cannot select public SIP address"
  if [[ "$1" == udp ]]; then
    sip_udp_test
    exit 0
  fi
  profile="$(ensure_telnyx_profile check)" || die "missing machine outbound voice profile"
  login="$(sip_connection "$profile")" || die "could not confirm dedicated encrypted SIP connection"
  trunk="$(jq -er .trunk <<< "$login")" || die "missing credential connection"

  # No number may move before TLS registration and the requested listener are verified.
  report telnyx SIP 'checking TLS registration and removal without a call'
  setup="$(jq -ce --arg ip "$ip" --arg mode "$1" --arg region "$region" --arg role "$role" '. + {ip:$ip,mode:$mode,region:$region,role:$role}' <<< "$login")"
  "$mix_bin" test --only live_sip_registration apps/vxpipe_gateway/test/integration/sip/carrier_test.exs 9>&- <<< "$setup"
  [[ "$1" != register && "$1" != intervals && "$1" != compatible && "$1" != failover ]] || exit 0
  if [[ -n "${VXPIPE_SIP_TEST_CALLER_CONNECTION:-}" ]]; then
    [[ "$1" != mixed && ! -e "$node_dir/number-switch.json" ]] || die "split SIP pair unavailable"
    name="$telnyx_qa_app"
    app="$(switch_application_id "$name")" || die "QA application missing"
    pair="$(sip_split_pair "$app" "$VXPIPE_SIP_TEST_CALLER_CONNECTION")" || die "expected one tagged QA receiver and one tagged caller on the selected connection"
    caller_app="$(jq -er .caller.connection_id <<< "$pair")"
  else
    for name in "$telnyx_test_app" "$telnyx_qa_app"; do
      app="$(switch_application_id "$name")" || continue
      if pair="$(ensure_telnyx_numbers check false "$app" 3>/dev/null)"; then break; fi
      pair=''
    done
    [[ -n "${pair:-}" ]] || die "SIP needs two tagged numbers on the machine test or QA application"
    caller_app="$app"
  fi
  origin="$(jq -er .caller.phone_number <<< "$pair")"
  destination="$(jq -er .receiver.phone_number <<< "$pair")"
  id="$(jq -er .receiver.id <<< "$pair")"
  [[ "$origin" =~ ^\+1[0-9]{10}$ && "$destination" =~ ^\+1[0-9]{10}$ && "$origin" != "$destination" ]] ||
    die "expected distinct US test numbers"
  if [[ "$1" == mixed ]]; then
    [[ "$name" == "$telnyx_test_app" && "$app" == "$TELNYX_APP_ID" &&
       "$origin" == "$TELNYX_TEST_FROM" && "$destination" == "$TELNYX_TEST_TO" ]] ||
      die "mixed SIP test requires the same two numbers on the webhook test application"
  fi
  temp="$(mktemp "$node_dir/.sip-route.XXXXXXXX")"
  token="${temp##*.}"
  jq -nc --arg mode "$1" --arg token "$token" --arg app "$app" --arg trunk "$trunk" --arg name "$name" --arg id "$id" \
    --arg origin "$origin" --arg destination "$destination" --arg ip "$ip" \
    '{credential_connection:true,mode:$mode,token:$token,app:$app,trunk:$trunk,name:$name,id:$id,origin:$origin,destination:$destination,ip:$ip}' > "$temp"
  trap 'trap "" HUP INT TERM; sip_restore || die "SIP recovery required, run bin/livetests telnyx:sip:restore"' EXIT
  trap 'sip_interrupt 129' HUP
  trap 'sip_interrupt 130' INT
  trap 'sip_interrupt 143' TERM
  mv "$temp" "$journal"
  [[ "$(sip_number_route "$(jq -r .caller.id <<< "$pair")" "$origin")" == "$caller_app" ]] || die "caller changed"
  sip_route "$id" "$destination" "$app" "$trunk" || die "SIP route not confirmed"
  local test_file=apps/vxpipe_gateway/test/integration/sip/carrier_test.exs
  if [[ "$1" == room ]]; then
    tag=live_sip_room
    test_file=apps/vxpipe_gateway/test/vxpipe/gateway/telephony/telnyx_call_harness_test.exs
    report telnyx SIP 'checking encrypted incoming room, local staff transfer and hangup'
  elif [[ "$1" == mixed ]]; then
    tag=live_sip_mixed
    test_file=apps/vxpipe_console/test/integration/live_telephony_test.exs
    report telnyx SIP 'checking a SIP caller and a separate tenant receiving via Call Control'
  elif [[ "$1" == restart || "$1" == startup ]]; then
    tag="live_sip_$1"
    test_file=apps/vxpipe_console/test/integration/live_telephony_test.exs
    report telnyx SIP "checking encrypted published Flow cleanup on $1"
  elif [[ "$1" == loss ]]; then
    tag=live_sip_loss
    report telnyx SIP 'checking hangup on simulated registration expiry during an encrypted call'
  elif [[ "$1" == cancel ]]; then
    tag=live_sip_cancel
    report telnyx SIP 'checking caller ID and pre-answer cancellation'
  else
    tag=live_sip
    report telnyx SIP 'checking caller ID, two-way media, interruption and hangup'
  fi
  setup="$(jq -ce --arg region "$region" --arg role "$role" --slurpfile run "$journal" --arg stop "$node_dir/sip-stop-$token" '$run[0]+{stop:$stop,login:.login,region:$region,role:$role}' <<< "$login")"
  # A terminal interrupt must reach the runner without taking down the BEAM.
  setsid --wait "$mix_bin" test --only "$tag" "$test_file" 9>&- <<< "$setup" &
  wait "$!"
  sip_passed=true
)
