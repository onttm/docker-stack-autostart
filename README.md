# docker-stack-autostart

A systemd service that safely brings up a Docker Compose stack on boot — only after storage mounts are verified and core containers are healthy.

## The problem

Docker's `restart: unless-stopped` fires before external storage is ready. Services that depend on NAS mounts or network volumes start against empty or missing directories, causing silent data loss or corrupted state. Keeping those services at `restart: "no"` is safer, but then nothing comes back up after a power outage.

## What it does

On every boot, in order:

1. **Docker daemon** — waits until `docker info` responds
2. **Storage mounts** — verifies each configured mount is active and optionally checks for a canary path inside it
3. **Core containers** — waits for gateway/auth containers to reach `running` or `healthy` state before starting the dependent stack

All checks poll with configurable retries. If any check fails after all retries, the service fails cleanly and logs to journald.

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/onttm/docker-stack-autostart/main/install.sh | sudo bash
```

The installer runs an interactive wizard that asks for:

- Mount points to verify (with optional canary subpaths)
- Docker Compose file path and profiles
- Core containers to wait for (running state vs healthy state)
- Retry count and interval

## Configuration

Config lives at `/etc/docker-stack-autostart/config`. Edit it directly and restart the service to apply changes.

```bash
# Mount canaries: space-separated "mountpoint:canary_subpath" pairs
MOUNT_CANARIES="/mnt/nas:media /mnt/nas/media/movies /mnt/plexmeta:Library"

# Containers with no Docker healthcheck (polls State.Status == running)
WAIT_RUNNING_CONTAINERS="traefik"

# Containers with a Docker healthcheck (polls Health.Status == healthy)
WAIT_HEALTHY_CONTAINERS="authentik authentik-worker"

RETRIES=30
INTERVAL=10
```

## Usage

```bash
# Test immediately (stack must not already be running)
sudo systemctl start docker-stack-autostart

# Watch logs
journalctl -u docker-stack-autostart -f

# Reconfigure and restart
sudo nano /etc/docker-stack-autostart/config
sudo systemctl restart docker-stack-autostart

# Disable
sudo systemctl disable docker-stack-autostart
```

## How timeout is calculated

`TimeoutStartSec` is set to `(RETRIES × INTERVAL × 3) + 60` to cover all three check stages with a buffer. With the defaults (30 retries × 10s), that's 16 minutes.

## Re-running the installer

The installer is idempotent — re-running it overwrites the config and unit with new values.

```bash
curl -fsSL https://raw.githubusercontent.com/onttm/docker-stack-autostart/main/install.sh | sudo bash
```
