#!/bin/dash
set -eu
nc -z -w 2 127.0.0.1 "${PORT:-3000}"
nc -z -w 2 "$DATABASE_HOST" "${DATABASE_PORT:-5432}"
if [ "${TESLAMATE_BUNDLED_FLEET:-false}" = true ]; then
  # Both publisher and subscriber must be connected. A broker that only
  # accepts TCP but rejects authentication is not a healthy deployment.
  awk '$2 == "0100007F:075B" && $4 == "01" { n++ } END { exit n < 2 }' /proc/net/tcp
  awk '$2 == "0100007F:115B" && $4 == "0A" { found=1 } END { exit !found }' /proc/net/tcp
  curl --noproxy '*' --fail --silent --max-time 3 http://127.0.0.1:8080/status >/dev/null
fi
