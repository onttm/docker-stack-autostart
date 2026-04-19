#!/bin/bash
# docker-stack-autostart installer
# Usage: curl -fsSL https://raw.githubusercontent.com/onttm/docker-stack-autostart/main/install.sh | bash
set -euo pipefail

REPO_RAW="https://raw.githubusercontent.com/onttm/docker-stack-autostart/main"
SCRIPT_DEST="/usr/local/bin/docker-stack-precheck"
CONFIG_DIR="/etc/docker-stack-autostart"
CONFIG_FILE="$CONFIG_DIR/config"
UNIT_FILE="/etc/systemd/system/docker-stack-autostart.service"

RED='\033[0;31m'; YELLOW='\033[1;33m'; GREEN='\033[0;32m'; CYAN='\033[0;36m'; NC='\033[0m'
info()    { echo -e "${CYAN}[+]${NC} $*"; }
success() { echo -e "${GREEN}[✓]${NC} $*"; }
warn()    { echo -e "${YELLOW}[!]${NC} $*"; }
die()     { echo -e "${RED}[✗]${NC} $*" >&2; exit 1; }

# ---------------------------------------------------------------------------
# Preflight
# ---------------------------------------------------------------------------
[[ $EUID -eq 0 ]] || die "Run as root (sudo bash install.sh or pipe through sudo)"
command -v docker      &>/dev/null || die "docker not found"
command -v systemctl   &>/dev/null || die "systemctl not found"
command -v systemd-escape &>/dev/null || die "systemd-escape not found"

echo
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  docker-stack-autostart — boot-time stack health guard"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo

# ---------------------------------------------------------------------------
# Interactive config wizard
# ---------------------------------------------------------------------------
prompt() {
    local var="$1" msg="$2" default="$3"
    local input
    read -rp "$(echo -e "${CYAN}?${NC} $msg [${default}]: ")" input
    echo "${input:-$default}"
}

prompt_required() {
    local var="$1" msg="$2"
    local input
    while true; do
        read -rp "$(echo -e "${CYAN}?${NC} $msg: ")" input
        [[ -n "$input" ]] && break
        warn "This field is required."
    done
    echo "$input"
}

echo -e "${YELLOW}── Storage Mounts ────────────────────────────────────────${NC}"
echo "Enter mount points that MUST be present before starting the stack."
echo "Format: /path/to/mount[:canary_subpath]  (canary is optional)"
echo "Example: /mnt/nas:media  /mnt/nas/media/movies  /mnt/plexmeta:Library"
echo
MOUNT_CANARIES=$(prompt_required "mounts" "Mount points (space-separated)")

echo
echo -e "${YELLOW}── Docker Compose ────────────────────────────────────────${NC}"
COMPOSE_FILE=$(prompt_required "compose" "Path to docker-compose file")
COMPOSE_PROFILES=$(prompt "profiles" "Profiles to start (space-separated, leave blank for none)" "")
# Tip: include any profiles that define services your target containers depend_on,
# even if those services are already running (e.g. 'core' for gluetun/network deps).

echo
echo -e "${YELLOW}── Core Containers ───────────────────────────────────────${NC}"
echo "Containers that must be running/healthy before the stack starts."
WAIT_RUNNING_CONTAINERS=$(prompt "running" "Containers to wait for (running state, no healthcheck)" "")
WAIT_HEALTHY_CONTAINERS=$(prompt "healthy" "Containers to wait for (healthy state, has Docker healthcheck)" "")

echo
echo -e "${YELLOW}── Retry Settings ────────────────────────────────────────${NC}"
RETRIES=$(prompt "retries" "Max retry attempts per check stage" "30")
INTERVAL=$(prompt "interval" "Seconds between retries" "10")

# ---------------------------------------------------------------------------
# Derive systemd unit fragments from mount paths
# ---------------------------------------------------------------------------
AFTER_UNITS="docker.service network-online.target"
CONDITION_MOUNTS=""

for entry in $MOUNT_CANARIES; do
    path="${entry%%:*}"
    unit=$(systemd-escape --path --suffix=mount "$path")
    AFTER_UNITS="$AFTER_UNITS $unit"
    CONDITION_MOUNTS="${CONDITION_MOUNTS}ConditionPathIsMountPoint=${path}\n"
done

# Build ExecStart
if [[ -n "$COMPOSE_PROFILES" ]]; then
    PROFILE_FLAGS=""
    for p in $COMPOSE_PROFILES; do
        PROFILE_FLAGS="$PROFILE_FLAGS --profile $p"
    done
    EXEC_START="docker compose -f ${COMPOSE_FILE}${PROFILE_FLAGS} up -d"
else
    EXEC_START="docker compose -f ${COMPOSE_FILE} up -d"
fi

TIMEOUT=$(( (RETRIES * INTERVAL * 3) + 60 ))  # 3 check stages + buffer

# ---------------------------------------------------------------------------
# Install precheck script
# ---------------------------------------------------------------------------
info "Downloading precheck script..."
if command -v curl &>/dev/null; then
    curl -fsSL "$REPO_RAW/precheck.sh" -o "$SCRIPT_DEST"
elif command -v wget &>/dev/null; then
    wget -qO "$SCRIPT_DEST" "$REPO_RAW/precheck.sh"
else
    die "Neither curl nor wget found"
fi
chmod 755 "$SCRIPT_DEST"
success "Installed $SCRIPT_DEST"

# ---------------------------------------------------------------------------
# Write config
# ---------------------------------------------------------------------------
info "Writing config..."
mkdir -p "$CONFIG_DIR"
cat > "$CONFIG_FILE" <<EOF
# docker-stack-autostart config — generated by install.sh
# Edit and run: systemctl restart docker-stack-autostart

# Mount canaries: space-separated "mountpoint:canary_subpath" pairs
# Omit ":canary" to just verify the mountpoint is active
MOUNT_CANARIES="${MOUNT_CANARIES}"

# Containers to wait for (no Docker healthcheck — polls State.Status == running)
WAIT_RUNNING_CONTAINERS="${WAIT_RUNNING_CONTAINERS}"

# Containers to wait for (has Docker healthcheck — polls Health.Status == healthy)
WAIT_HEALTHY_CONTAINERS="${WAIT_HEALTHY_CONTAINERS}"

# Retry settings
RETRIES=${RETRIES}
INTERVAL=${INTERVAL}
EOF
chmod 600 "$CONFIG_FILE"
success "Config written to $CONFIG_FILE"

# ---------------------------------------------------------------------------
# Write systemd unit
# ---------------------------------------------------------------------------
info "Writing systemd unit..."
cat > "$UNIT_FILE" <<EOF
[Unit]
Description=Start Docker Compose stack after storage and core containers are ready
After=${AFTER_UNITS}
Wants=network-online.target
Requires=docker.service
$(echo -e "$CONDITION_MOUNTS")
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStartPre=${SCRIPT_DEST}
ExecStart=${EXEC_START}
TimeoutStartSec=${TIMEOUT}
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
EOF
success "Unit written to $UNIT_FILE"

# ---------------------------------------------------------------------------
# Enable
# ---------------------------------------------------------------------------
info "Enabling service..."
systemctl daemon-reload
systemctl enable docker-stack-autostart
success "docker-stack-autostart enabled"

echo
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo -e "${GREEN}  Installation complete!${NC}"
echo
echo "  Test now:    sudo systemctl start docker-stack-autostart"
echo "  View logs:   journalctl -u docker-stack-autostart -f"
echo "  Edit config: $CONFIG_FILE"
echo "  Re-run:      sudo systemctl restart docker-stack-autostart"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo
