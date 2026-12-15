#!/usr/bin/env sh

set -eu

port=${DSH_WEB_PORT:-3080}

# When native Computer Use is enabled the graphical session is part of the
# service: an unreachable Xvfb display means the agent cannot operate anything.
if [ "${DSH_WITH_CUA:-0}" = "1" ]; then
  display=${DSH_DESKTOP_DISPLAY:-:99}
  command -v xdpyinfo >/dev/null 2>&1 || exit 1
  xdpyinfo -display "$display" >/dev/null 2>&1 || exit 1
fi

# dsh rejects wildcard binds and serves on the container's own address, so
# probe that address rather than loopback. An explicit DSH_WEB_HOST wins;
# otherwise enumerate this container's non-internal IPv4 addresses, matching
# how the entrypoint picks the bind address.
host=${DSH_WEB_HOST:-}
if [ -z "$host" ]; then
  host=$(node -e '
    const os = require("node:os");
    for (const addrs of Object.values(os.networkInterfaces())) {
      for (const addr of addrs ?? []) {
        if (addr.family === "IPv4" && !addr.internal) {
          process.stdout.write(addr.address);
          process.exit(0);
        }
      }
    }
  ' 2>/dev/null || true)
fi
[ -n "$host" ] || host=127.0.0.1

# dsh serves a 401 for unauthenticated index requests; either 200 or 401
# proves the web server is up. The /api fence accepts the listener's own
# bind address, so this request is not rejected as an untrusted authority.
code=$(curl --silent --show-error --max-time 3 \
  --output /dev/null --write-out '%{http_code}' \
  "http://${host}:${port}/" || true)
case "$code" in
  200 | 401) exit 0 ;;
  *) exit 1 ;;
esac
