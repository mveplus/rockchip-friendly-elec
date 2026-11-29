#!/usr/bin/env bash
#
# Power control for the NanoPC-T6 through its JetKVM (DC power extension),
# over MQTT at mqtt.lambev.pro. Runs the Mosquitto clients inside the
# broker's container on rpi5-ai as the "claude" user, whose ACL allows
# reading jetkvm/# and publishing only dc_power/set and dc_restore/set.
# Broker setup: lambev-pro-tls repo, docs/mqtt.md.
#
#   tools/jetkvm.sh status          online, DC power (V/A/W), HDMI signal
#   tools/jetkvm.sh on|off          switch DC power, wait for the state to follow
#   tools/jetkvm.sh cycle [secs]    off, wait (default 5 s), on
#
# Serial console during a cycle: the sLogic is on rpi5-ai, /dev/ttyACM0 @1.5M.
set -euo pipefail

PI_HOST="${PI_HOST:-mtl@rpi5-ai.lan}"

# Run a Mosquitto client on the Pi. Arguments are quoted for the remote shell.
mq() {
	ssh -o BatchMode=yes "$PI_HOST" \
		"docker exec -e XDG_CONFIG_HOME=/mosquitto/clients/claude mosquitto $(printf '%q ' "$@")"
}

# Retained messages arrive straight away; -W stops the wait. Exit code 27
# (timed out) is the normal end here.
snapshot() { mq mosquitto_sub -t "$1" -v -W "${2:-3}" 2> >(grep -v '^Timed out$' >&2) || [[ $? -eq 27 ]]; }

device_id() {
	local id
	id="$(snapshot 'jetkvm/+/status' | awk -F/ 'NR==1{print $2}')"
	[[ -n "$id" ]] || { echo "jetkvm: no JetKVM is publishing to mqtt.lambev.pro (check its MQTT settings)" >&2; exit 1; }
	echo "$id"
}

dc_on() { # prints true/false from the retained dc/state
	snapshot "jetkvm/$1/dc/state" 2 | sed -nE 's/.*"isOn": *(true|false).*/\1/p' | tail -1
}

set_power() { # <id> ON|OFF
	local id="$1" want="$2" expect
	[[ "$want" == ON ]] && expect=true || expect=false
	# Not retained: a retained command would fire again whenever the JetKVM
	# reconnects.
	mq mosquitto_pub -t "jetkvm/$id/dc_power/set" -m "$want"
	for _ in $(seq 1 10); do
		[[ "$(dc_on "$id")" == "$expect" ]] && { echo "jetkvm: DC power $want"; return 0; }
		sleep 2
	done
	echo "jetkvm: sent $want, but dc/state did not follow within ~30 s" >&2
	return 1
}

cmd="${1:-status}"
id="$(device_id)"
case "$cmd" in
status)
	# dc/state republishes every few seconds: keep the latest of each topic.
	snapshot "jetkvm/$id/#" | grep -E '/(status|dc/state|video/state|system/state) ' |
		sed "s#^jetkvm/$id/##" | awk '{k=$1; if (!(k in v)) o[++n]=k; v[k]=$0} END{for(i=1;i<=n;i++) print v[o[i]]}'
	;;
on) set_power "$id" ON ;;
off) set_power "$id" OFF ;;
cycle)
	set_power "$id" OFF
	sleep "${2:-5}"
	set_power "$id" ON
	;;
*)
	sed -n '9,13p' "$0"
	exit 2
	;;
esac
