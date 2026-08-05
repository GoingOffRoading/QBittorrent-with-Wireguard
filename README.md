# qBittorrent with WireGuard (Leak-Protected)

This project runs qBittorrent inside a Docker container that:

- Brings up WireGuard from your own `wg0.conf`
- Uses a kill-switch firewall (default deny)
- Exits if WireGuard does not connect or becomes stale
- Forces DNS to WireGuard DNS servers from your config

## What this protects against

- Traffic leak outside VPN tunnel: blocked
- DNS leak to non-VPN resolvers: blocked
- App continuing after VPN handshake loss: blocked (container exits)

## Prerequisites

- Docker and Docker Compose installed
- A valid WireGuard client config file from your VPN provider
- Linux host with `/dev/net/tun` available to Docker

## 1) Prepare files

Create folders:

```bash
mkdir -p config/wireguard downloads
```

Put your WireGuard config at:

```text
config/wireguard/wg0.conf
```

Important: keep `Endpoint` in `host:port` format and include `DNS` in your `[Interface]` section.

Example (provider values will differ):

```ini
[Interface]
PrivateKey = <your-private-key>
Address = 10.64.0.2/32
DNS = 10.64.0.1

[Peer]
PublicKey = <provider-public-key>
AllowedIPs = 0.0.0.0/0, ::/0
Endpoint = 203.0.113.10:51820
PersistentKeepalive = 25
```

## 2) Optional environment override

Copy `.env.example` to `.env` if you want to change host web UI port:

```bash
cp .env.example .env
```

## 3) Build and run

```bash
docker compose up -d --build
```

Open qBittorrent Web UI:

```text
http://localhost:8080
```

## Kubernetes deployment

This image can run in a Kubernetes pod, but the Docker `HEALTHCHECK` in the image is not used by kubelet. Use the example manifest in [k8s/qbittorrent-wireguard.yaml](k8s/qbittorrent-wireguard.yaml) or wire `/usr/local/bin/healthcheck.sh` into your own probes.

Minimum pod requirements:

- `NET_ADMIN` capability
- `/dev/net/tun` mounted into the container
- `wg0.conf` mounted at `/config/wireguard/wg0.conf`
- writable volumes for `/config`, `/downloads`, `/tmp`, and `/run`

The manifest uses a Secret for `wg0.conf`, two PVCs for config and downloads, a `hostPath` mount for `/dev/net/tun`, and startup/liveness/readiness exec probes.

To deploy it, replace the image reference in the manifest with your built image, then run:

```bash
kubectl apply -f k8s/qbittorrent-wireguard.yaml
```

## 4) Verify behavior

Check logs:

```bash
docker logs -f qbittorrent-wireguard
```

Expected behavior:

- If WireGuard fails initial handshake in about 45 seconds, container exits
- If handshake later goes stale (default 180 seconds), container exits
- If default route is no longer `wg0`, container exits

## Runtime tunables

Set these in `docker-compose.yml` environment section if needed:

- `WG_CONFIG` (default: `/config/wireguard/wg0.conf`)
- `WEBUI_PORT` (container port, default: `8080`)
- `HEALTH_MAX_STALE` in seconds (default: `180`)
- `MONITOR_INTERVAL` in seconds (default: `20`)

## Security model notes

- Firewall policy is `DROP` for `INPUT`, `OUTPUT`, and `FORWARD` by default.
- Only WireGuard endpoint UDP traffic is allowed on WAN before tunnel establishment.
- After tunnel is up, traffic is allowed through `wg0`.
- DNS servers from WireGuard config are written to `/etc/resolv.conf`.
- Web UI ingress is allowed on the mapped TCP port.
- In Kubernetes, the same healthcheck script should be wired into liveness/startup probes.

## Stop

```bash
docker compose down
```

## Disclaimer

This setup is designed to reduce leak risk significantly, but no configuration can guarantee absolute anonymity. Verify your setup regularly (IP, DNS, and WebRTC leak tests where relevant).