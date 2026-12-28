# mediarr

Setup a tailored set of services including the following on a Synology NAS.

- [Sonarr](https://sonarr.tv/)
- [Radarr](https://radarr.video/)
- [Bazarr](https://www.bazarr.media/)
- [Lidarr](https://lidarr.audio/)
- [Chaptarr](https://github.com/robertlordhood/chaptarr)
- [Audiobookshelf](https://www.audiobookshelf.org/)
- [Homarr](https://homarr.dev/)
- [Prowlarr](https://wiki.servarr.com/prowlarr)
- [qBittorrent](https://www.qbittorrent.org/)
- [Jellyfin](https://jellyfin.org/)
- [Seerr](https://github.com/seerr-team/seerr)
- [Cleanuparr](https://github.com/Cleanuparr/Cleanuparr)

This is done with a single user, whose ID is given in [.env](.env). All services, use their expected default ports. Use bridge networking so we can reach other containers given there name.

## File Structure

```
~arr
├── .config
│   ├── sonarr
│   ├── radarr
│   ├── etc
│   └── ...
├── mediarr (this repository)
│   ├── .env
│   └── docker-compose.yml
/volume1/the-seas
├── torrents
│   ├── audiobooks
│   ├── books
│   ├── movies
│   ├── music
│   └── tv
└── media
    ├── audiobooks
    ├── books
    ├── movies
    ├── music
    └── tv
```

Each container uses this structure in a way that doesn't require remote path mapping. Use the following commands to create these directories and change the ownership.

    ./setup-directories.sh

We will use the hardlink pattern in our services to dimish some load on storage and traffic but moreso that torrents can remain in location and seeded indefinitely even after hardlinked into the media access locations.

The compose file is meant to be a simple as possible. We can assume that this user, `arr`, exists and has rights to the docker.sock.

## Network Security

The stack is hardened so that the web UIs are not exposed to the local network. They are reachable only over Tailscale, with real HTTPS. Only key-only SSH and Plex are reachable on the LAN.

### Access model

| What            | How it is reached                                                 | Exposed to LAN |
| --------------- | ----------------------------------------------------------------- | -------------- |
| mediarr web UIs | `https://<nas>.<tailnet>.ts.net:<port>` via `tailscale serve`     | No             |
| DSM admin       | Over Tailscale, or an SSH tunnel if Tailscale is down             | No             |
| SSH             | Key-only                                                          | Yes            |
| Plex            | `https://app.plex.tv` (valid `*.plex.direct` cert), TCP 32400     | Yes            |

All container ports are published on `127.0.0.1` only (see `docker-compose.yml`). `tailscale serve` terminates TLS on the tailnet and forwards to a small nginx container (`proxy`, config in `nginx/servarr.conf`), which forwards to the app. Each service uses its own port as the HTTPS port, for example Sonarr is `https://<nas>.<tailnet>.ts.net:8989`.

The proxy exists because the *arr apps build absolute redirects (such as the login redirect) with `http://` and ignore `X-Forwarded-Proto`. Nginx rewrites those `Location` headers to `https://`. Each app listens on the proxy at its public port plus 10000 (Sonarr is 18989), bound to `127.0.0.1`. Add a `server` block, a compose port and a line in `scripts/serve-setup.sh` for any new service.

### Publishing services with `tailscale serve`

`scripts/serve-setup.sh` maps every service. It is idempotent.

```bash
# once, as root, so your user can manage serve without sudo
sudo /var/packages/Tailscale/target/bin/tailscale set --operator=<user>

./scripts/serve-setup.sh
```

Tailscale on Synology runs in userspace mode (no `tailscale0` interface). Serve works in this mode, but the NAS cannot connect to its own `*.ts.net` name, so test from another tailnet device. Keep Funnel off. MagicDNS and HTTPS certificates must be enabled in the Tailscale admin console.

### Docker and the Synology Firewall

Docker publishes ports with NAT rules that bypass the Synology Firewall. Binding to `127.0.0.1` keeps ports off the LAN. As a second layer, drop anything forwarded in from the LAN interface:

```bash
iptables -I DOCKER-USER -i eth0 -j DROP
```

The `raw` iptables table does not exist in Synology's kernel, so `DOCKER-USER` is the place for this. The rule is lost on reboot, so create a root boot task that re-adds it after Docker starts:

```bash
sh -c '(sleep 120 && (iptables -C DOCKER-USER -i eth0 -j DROP 2>/dev/null || iptables -I DOCKER-USER -i eth0 -j DROP))&'
```

Check it after Docker or DSM updates with `sudo iptables -S DOCKER-USER`.

In the Synology Firewall (Control Panel, Security, Firewall), allow only SSH and Plex (TCP 32400) from the LAN subnet, then deny everything else.

### SSH

Use key-only authentication. In `/etc/ssh/sshd_config`:

```
PasswordAuthentication no
ChallengeResponseAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
MaxAuthTries 3

Match User <user>
	AllowTcpForwarding yes
```

On DSM's OpenSSH, `ChallengeResponseAuthentication no` is what actually turns off the keyboard-interactive (PAM) prompt; `KbdInteractiveAuthentication` alone does not. `AllowTcpForwarding` is `no` globally on DSM, so the `Match User` block is needed for tunnels. Validate with `sudo sshd -t` and restart with `sudo synosystemctl restart sshd`. DSM updates can reset this file, so re-check it after each one. Test with:

```bash
ssh -o PreferredAuthentications=publickey -o PasswordAuthentication=no <user>@<nas> true
ssh -o PreferredAuthentications=password,keyboard-interactive -o PubkeyAuthentication=no <user>@<nas> true   # must be denied
```

### DSM admin without Tailscale

DSM serves HTTPS on 5443 (not 5001; 443 is Web Station). Tunnel to it over SSH:

```bash
ssh -L 8443:127.0.0.1:5443 <user>@<nas-ip>
# then open https://localhost:8443
```

The same trick reaches any mediarr service from a machine without Tailscale, for example `ssh -L 8096:127.0.0.1:8096 <user>@<nas-ip>`, then `http://localhost:8096`. SSH encrypts the traffic.

### Plex

Plex is the native DSM package, not part of this compose file. It is reachable two ways: on the LAN (TCP 32400 is allowed by the firewall) and over the tailnet through a serve mapping:

```bash
tailscale serve --bg --https=32400 https+insecure://127.0.0.1:32400
```

`https+insecure` skips certificate checking on the local hop only, because Plex's own certificate matches `*.plex.direct`, not `localhost`. Clients see the valid `ts.net` certificate. Plex still requires a signed-in account and token on every API call.

Settings, Network:

- Secure connections: Required (`secureConnections="0"` in `Preferences.xml` means Required; 1 is Preferred and 2 is Disabled).
- Leave the allowed-without-auth list empty and turn off GDM.
- Remote Access: on, with "Manually specify public port" set to 32400. This makes Plex publish its connection list to plex.tv, which the mobile and TV apps need. Manual mode stops Plex asking the router to forward a port; the "not reachable from outside" warning is expected and harmless.
- Custom server access URLs: `https://<nas>.<tailnet>.ts.net:32400`.
- LAN Networks: add `100.64.0.0/10` so tailnet clients are not treated as remote. Never put this range in the allowed-without-auth list.

On the LAN use `https://app.plex.tv`, which connects to a valid `*.plex.direct` certificate. Do not browse to the raw IP on port 32400. Devices off the LAN need the Tailscale app running.

### Container-to-container traffic

Prowlarr shares gluetun's network, so it reaches Sonarr, Radarr and Lidarr by the Docker gateway address (`172.20.0.1`), and they reach Prowlarr the same way. Those four ports are therefore also published on `172.20.0.1`, an address that exists only on the Docker bridge and is not reachable from the LAN. If you set "Allowed Hosts" in Sonarr, Radarr or Prowlarr (Settings, General, Host), include `172.20.0.1` and the container name, or the apps reject each other with HTTP 400.

### Application login

With `tailscale serve`, apps see connections from the Docker gateway (`172.20.0.1`), which the *arr apps count as a local address, so "Disabled for Local Addresses" does not protect the UIs. Require login in each app if the tailnet has more than one user. qBittorrent must keep "Bypass authentication for clients on localhost" on, because `scripts/update-qbittorrent-port.sh` calls `127.0.0.1:8080` from inside the gluetun network. Do not whitelist `172.16.0.0/12` there.

### Verifying

From a LAN machine without Tailscale, scan the NAS (`nmap -p- <nas-ip>`); only SSH and Plex should answer. On the NAS, `netstat -ltn` must show every mediarr port on `127.0.0.1`, never `0.0.0.0` or `::`.

## Configuration Backup and Restore

Two scripts are provided to backup and restore all service configurations:

### Backup Script (`backup-configs.sh`)

Creates timestamped tarballs of all service configurations:

```bash
./backup-configs.sh
```

**Features:**

- Backs up all service configs from `~/.config/`
- Includes `docker-compose.yml` and `.env` files (if present)
- Creates timestamped backups: `mediarr-configs_YYYYMMDD_HHMMSS.tar.gz`
- Automatically keeps only the 5 most recent backups
- Shows backup size and contents for verification

### Restore Script (`restore-configs.sh`)

Restores configurations from backup tarballs:

```bash
# List available backups
./restore-configs.sh --list

# Preview what would be restored (dry run)
./restore-configs.sh backups/mediarr-configs_20241215_143022.tar.gz --dry-run

# Restore from backup
./restore-configs.sh backups/mediarr-configs_20241215_143022.tar.gz
```

**Features:**

- Lists available backup files with timestamps and sizes
- Dry-run mode to preview changes without making them
- Safety confirmations before overwriting existing configs
- Warns if Docker services are running during restore
- Sets proper file ownership after restoration

**Best Practices:**

- Run backup before making major configuration changes
- Stop services (`docker-compose down`) before restoring
- Use dry-run mode first to verify restore contents
- Consider adding backup script to cron for regular backups

## inotify Configuration for Jellyfin

Jellyfin's real-time monitoring requires increased inotify limits on Synology NAS to prevent directory watcher errors. Create these scheduled tasks in DSM:

### Task 1: Increase max_user_watches

- **Task**: `inotify_watches`
- **User**: `root`
- **Command**: `sh -c '(sleep 90 && echo 204800 > /proc/sys/fs/inotify/max_user_watches)&'`
- **Schedule**: Run on boot

### Task 2: Increase max_user_instances

- **Task**: `inotify_instances`
- **User**: `root`
- **Command**: `sh -c '(sleep 90 && echo 512 > /proc/sys/fs/inotify/max_user_instances)&'`
- **Schedule**: Run on boot

These tasks increase the kernel limits needed for Jellyfin to monitor large media directories and detect new files in real-time.

## Synology Startup Configuration

For the `arr` user to have SSH access and services to start automatically on boot, create these scheduled tasks in DSM:

### Task 1: Enable SSH for arr user

- **Task**: `enable_ssh_arr`
- **User**: `root`
- **Command**: `sh -c '(sleep 30 && sed -i "s|arr:\([^:]*\):\([^:]*\):\([^:]*\):\([^:]*\):\([^:]*\):/sbin/nologin|arr:\1:\2:\3:\4:\5:/bin/sh|" /etc/passwd)&'`
- **Schedule**: Run on boot

### Task 2: Start mediarr services

- **Task**: `start_mediarr_services`
- **User**: `arr`
- **Command**: `sh -c '(sleep 60 && cd /var/services/homes/arr && docker compose up -d)&'`
- **Schedule**: Run on boot

The first task enables SSH access by changing the shell from `/sbin/nologin` to `/bin/sh` for the `arr` user. The second task starts all Docker services after a delay to ensure the system is fully initialized.

> [!warning] Keep `CONFIG_ROOT` an absolute path
> DSM runs boot tasks without a usable `HOME`, so `CONFIG_ROOT=~/.config` expands to `/.config` there. After a reboot, `docker compose up -d` then recreates every container with `/.config/<app>` mounts and none of them can start (`Bind mount failed: '/.config/sonarr' does not exist`). Use `CONFIG_ROOT=/var/services/homes/arr/.config` in `.env`. If it ever happens, fix the line and run `docker compose up -d` again. The data in `~arr/.config` is never touched.

## Quality Profile Management with Recyclarr

Recyclarr automatically syncs TRaSH Guide quality profiles and custom formats to Sonarr and Radarr:

### Setup

1. **Get API keys** from Sonarr (Settings → General → Security) and Radarr (Settings → General → Security)
2. **Add to `config/recyclarr/secrets.yml`**:
   ```yaml
   sonarr_base_url: http://sonarr:8989
   sonarr_apikey: your_sonarr_api_key
   radarr_base_url: http://radarr:7878
   radarr_apikey: your_radarr_api_key
   ```

### Load Profiles

```bash
# Start services first
docker compose up -d sonarr radarr

# Sync TRaSH Guide profiles (run once, then monthly)
docker compose run --rm recyclarr sync
```

This creates optimized quality profiles:
- **Sonarr**: WEB-1080p (prioritizes web releases, good audio, blocks low quality)
- **Radarr**: HD Bluray + WEB (prioritizes Bluray > WEB, comprehensive quality scoring)

## Book & Audiobook Management with Chaptarr

Chaptarr (a Readarr fork) automatically imports and organizes books and audiobooks from torrents. It handles both ebooks and audiobooks in a single instance with hardlinking.

### Setup

After starting Chaptarr for the first time, configure it via the web UI at `https://<nas>.<tailnet>.ts.net:8789`:

1. **File Management Settings**:
   - Set to use **hardlinks** (not move/copy)
   - This preserves files in qBittorrent for seeding

2. **Add Libraries**:
   - **Books root path**: `/downloads/media/books`
   - **Audiobooks root path**: `/downloads/media/audiobooks`
   - These must be inside the `/downloads` mount, like Radarr and Sonarr's `/downloads/media/...`. The compose file also mounts `/books` and `/audiobooks` (for Audiobookshelf's benefit), but a root folder there cannot hardlink: a link between two bind mounts fails with `Invalid cross-device link` and Chaptarr silently falls back to a copy.
   - Never add a second root folder that points at a directory an existing root already covers. Chaptarr scans it and registers every existing file a second time.

3. **Download Clients**:
   - Configure qBittorrent integration (optional, for direct interaction)

4. **Import Settings**:
   - Torrents land in `/downloads/torrents/books` and `/downloads/torrents/audiobooks`

### File Retention

- Files are hardlinked from `/downloads/torrents/{books,audiobooks}` to `/downloads/media/{books,audiobooks}`
- **Files remain in qBittorrent** after import and are not removed by Chaptarr
- Chaptarr leaves a hardlinked file alone when it would rewrite it (it copies to a new inode first), and tag writing is off, so seeds are not modified
- Check that an import really linked: the library file and the torrent file must show the same inode and a link count of 2 (`stat -c '%i %h' <file>`). `copyUsingHardlinks` only means "hardlink, or copy if that fails"

### Importing an existing pile of books

If you ever have to bulk-import with the API instead of letting downloads flow in, know these traps (learned the hard way, see `AGENTS.md`):

- Pointing a manual import at a collection folder also imports every nested folder as the same book. Import each book's own folder.
- Multi-disc audiobooks whose discs all use the same file names (`Track01.mp3` in every disc folder) collide when Chaptarr flattens them into one folder, and most files are silently dropped while the import still reports success.
- A completed import command does not mean files landed. Compare the book's files in the library with what you sent.
- Chaptarr can only import a book it has a matching edition for. An audiobook for a catalogue entry with no audiobook edition does nothing.
- qBittorrent manages file deletion based on configured torrent limits and ratios

## WireGuard Kernel Module Installation (Synology Required)

Synology NAS devices require a custom WireGuard kernel module for proper VPN container functionality:

### Install WireGuard SPK:

1. **Download the correct module** for your Synology model from [BlackVoid Club](https://www.blackvoid.club/wireguard-spk-for-your-synology-nas/)
2. **Follow their installation instructions** carefully for your specific DSM version and CPU architecture
3. **Reboot your NAS** after installation
4. **SSH as root** and run the startup script as instructed on their page
5. **Verify installation** by checking if WireGuard module is loaded:
   ```bash
   lsmod | grep wireguard
   ```

### TUN Module Startup Script:

VPN containers also require the TUN kernel module. Create a scheduled task in DSM:

- **Task**: `load_tun_module`
- **User**: `root`
- **Command**: `sh -c '(sleep 15 && insmod /lib/modules/tun.ko)&'`
- **Schedule**: Run on boot

This loads the TUN module needed for VPN tunnel functionality.

**Important Notes:**
- **Must reboot AND run startup script** - installation alone is not sufficient
- If upgrading DSM versions, **uninstall and reinstall** the WireGuard module
- Without this kernel module, Gluetun will cause system hangs and container management issues

## VPN Kill Switch Configuration

For secure torrenting with private trackers, the main Docker compose file includes VPN configuration that routes qBittorrent and Prowlarr through the VPN container:

```bash
echo "WIREGUARD_PRIVATE_KEY=your_private_key_here" >> .env
```

### How the Kill Switch Works

The VPN kill switch is built into the Docker configuration and doesn't require additional firewall rules:

#### Automatic Protection:
- **qBittorrent uses `network_mode: "service:gluetun"`** - all traffic must go through the VPN container
- **If Gluetun stops, qBittorrent loses internet access** - complete network isolation
- **Gluetun has internal firewall** (`FIREWALL=on`) that blocks non-VPN traffic
- **Other services use direct connections** - not affected by VPN issues

#### Verification:
```bash
# Check qBittorrent uses VPN IP (should show ProtonVPN IP)
docker exec qbittorrent  wget -qO- https://ipinfo.io/ip
docker exec gluetun wget -qO- https://ipinfo.io/ip

# Check host uses real IP (should show your real IP)
curl -s https://ipinfo.io/ip

# Test kill switch - stop VPN and verify qBittorrent loses internet
docker stop gluetun
docker exec qbittorrent  wget -qO- https://ipinfo.io/ip
docker start gluetun
```

## Troubleshooting

This troubleshooting guide was written in panicky haste, so it maybe incorrect in places.

### Synology DSM "System is getting ready" Hung on Boot

If DSM shows "System is getting ready" for extended periods (30+ minutes) after a reboot, especially following Docker/qBittorrent I/O issues:

#### Symptoms:
- DSM web interface shows "System is getting ready" indefinitely
- SSH access works but web UI won't load
- `docker compose logs` or `docker inspect` commands hang
- System logs show messages like:
  ```
  INFO: task qbittorrent-nox:19976 blocked for more than 120 seconds
  ```

#### Solution:
1. **SSH into the Synology** (this usually works even when web UI doesn't)
2. **Force complete the boot sequence**:
   ```bash
   sudo synobootseq --set-boot-done
   sudo synobootseq --is-ready  # Should now show "Boot done"
   ```
3. **Web interface should immediately become accessible**

#### Root Cause:
This occurs when:
- Docker containers (especially qBittorrent) create I/O deadlock
- System crashes or is force-rebooted during heavy I/O operations
- Boot state file doesn't get written properly during shutdown
- System remains stuck in "shutting down" state after reboot

### Preventing qBittorrent I/O Deadlock

To avoid system hangs caused by excessive torrent I/O on Synology with BTRFS:

#### Configure qBittorrent limits:
1. **Access qBittorrent Web UI** (port 8080)
2. **Options → Downloads**:
   - Global maximum number of connections: **100-200** (not unlimited)
   - Maximum active downloads: **3-5**
   - Maximum active torrents: **10**
3. **Options → Advanced**:
   - Disk cache: **32-64 MB**
   - Disk cache expiry: **60 seconds**

#### Add Docker resource limits to `docker-compose.yml`:
```yaml
qbittorrent:
  # ... existing configuration ...
  mem_limit: 1g
  cpus: '0.5'
  ulimits:
    nofile:
      soft: 4096
      hard: 8192
```

#### Consider filesystem alternatives:
- **BTRFS**: Poor performance with torrents due to Copy-on-Write overhead
- **EXT4**: Much better for heavy I/O workloads, faster recovery after crashes

### If Docker Commands Hang

When `docker ps`, `docker compose logs`, or similar commands hang indefinitely:

1. **Check for I/O wait**:
   ```bash
   uptime  # Look for high I/O wait percentages
   dmesg | tail -50  # Check for hung task warnings
   ```

2. **Force restart Docker/Container Manager**:
   ```bash
   sudo synopkg restart ContainerManager
   # If that hangs:
   sudo killall -9 dockerd containerd
   sudo synoservice --restart pkgctl-ContainerManager
   ```

3. **Last resort - Force reboot**:
   - Hold physical power button for 4 seconds (controlled shutdown)
   - If no response after 2 minutes, hold for 10+ seconds (force power off)
   - Wait 60 seconds before powering back on
   - After reboot, run `sudo synobootseq --set-boot-done` if needed

```bash
sudo cat /proc/flashcache/*/flashcache_stats
sudo dmsetup status | grep -i cache
```
