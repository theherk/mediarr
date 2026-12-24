#!/bin/sh
# Publish the mediarr web UIs on the tailnet over HTTPS with `tailscale serve`.
# Every container port is bound to 127.0.0.1; this is the only way in.
# Each HTTPS port forwards to the nginx proxy (public port + 10000), which
# rewrites http:// redirects to https:// and then forwards to the app.
# Idempotent: re-running replaces each mapping. Run on the NAS as a tailscale operator.

set -e

TAILSCALE="${TAILSCALE:-/var/packages/Tailscale/target/bin/tailscale}"

# <https port> <proxy port>
MAPPINGS="
8080 18080
9696 19696
8989 18989
7878 17878
8686 18686
8789 18789
6767 16767
8096 18096
13378 23378
5055 15055
7575 17575
11011 21011
"

echo "$MAPPINGS" | while read -r https proxy; do
	[ -z "$https" ] && continue
	"$TAILSCALE" serve --bg --https="$https" "http://127.0.0.1:$proxy" >/dev/null
	echo "https:$https -> 127.0.0.1:$proxy"
done

"$TAILSCALE" serve status
