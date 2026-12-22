#!/bin/bash
# One container, four isolated processes. Only the web application inherits
# the database credentials. No service runs with the supervisor's privileges.
set -euo pipefail
umask 077
children=()
# Called by Bash on EXIT, including a normal stop or early startup error.
# shellcheck disable=SC2317,SC2329
stop_all() {
	trap - EXIT TERM INT
	if ((${#children[@]})); then
		kill -TERM "${children[@]}" 2>/dev/null || true
		wait || true
	fi
}
trap 'exit 0' TERM INT
trap 'stop_all' EXIT
as_service() {
	local uid="$1"
	shift
	exec /usr/bin/setpriv --reuid="$uid" --regid="$uid" --clear-groups --no-new-privs \
		/usr/bin/env -i PATH=/usr/local/bin:/usr/sbin:/usr/bin:/bin HOME=/tmp \
		GOMAXPROCS=2 GOMEMLIMIT=256MiB SUPPRESS_TLS_HANDSHAKE_ERROR_LOGGING=true "$@"
}
if [[ ${TESLAMATE_BUNDLED_FLEET:-false} == true ]]; then
	# Only the authenticated Fleet broker is needed. Keep all other listeners
	# except the mTLS receiver and web UI on the container's loopback interface.
	as_service 1883 /opt/broker/loader --library-path /opt/broker /opt/broker/mosquitto -c /etc/teslamate-mqtt.conf &
	children+=("$!")
	as_service 1000 /usr/local/bin/tesla-http-proxy \
		-tls-key /run/tesla-proxy/proxy-key.pem -cert /run/tesla-proxy/proxy-cert.pem \
		-key-file /run/tesla-proxy/fleet-key.pem -host 127.0.0.1 -port 4443 &
	children+=("$!")
	for _ in {1..40}; do
		if nc -z -w 1 127.0.0.1 1883; then break; fi
		kill -0 "${children[0]}"
		sleep 0.25
	done
	nc -z -w 2 127.0.0.1 1883
	as_service 1000 /usr/local/bin/fleet-telemetry -config /config/server.json &
	children+=("$!")
fi
/usr/bin/setpriv --reuid=10000 --regid=10001 --clear-groups --no-new-privs /bin/dash /entrypoint.sh "$@" &
children+=("$!")
# If a component dies, never leave a deceptively healthy partial stack.
wait -n "${children[@]}" || true
echo 'A TeslaMate component stopped. Stopping the other components.' >&2
exit 1
