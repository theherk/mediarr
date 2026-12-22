#!/bin/sh
# Publish the mediarr web UIs on the tailnet over HTTPS with `tailscale serve`.
# Every container port is bound to 127.0.0.1; this is the only way in.
# Idempotent: re-running replaces each mapping. Run on the NAS as a tailscale operator.

set -e

TAILSCALE="${TAILSCALE:-/var/packages/Tailscale/target/bin/tailscale}"

# <https port> <local port>
MAPPINGS="
8080 8080
9696 9696
8989 8989
7878 7878
8686 8686
8789 8789
6767 6767
8096 8096
13378 13378
5055 5055
7575 7575
11011 11011
"

echo "$MAPPINGS" | while read -r https local; do
	[ -z "$https" ] && continue
	"$TAILSCALE" serve --bg --https="$https" "http://127.0.0.1:$local" >/dev/null
	echo "https:$https -> 127.0.0.1:$local"
done

"$TAILSCALE" serve status
