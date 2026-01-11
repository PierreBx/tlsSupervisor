#!/bin/bash
#==============================================================================
# TLS Supervisor - Common Functions Library
#==============================================================================

# Strict mode
set -euo pipefail

# Script directory detection
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# Default configuration
CONFIG_FILE="${CONFIG_FILE:-$PROJECT_ROOT/config/supervisor.conf}"

#==============================================================================
# COLORS AND OUTPUT
#==============================================================================
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m' # No Color

# Print functions
print_header() {
    echo -e "\n${BOLD}${BLUE}═══════════════════════════════════════════════════════════════${NC}"
    echo -e "${BOLD}${BLUE}  $1${NC}"
    echo -e "${BOLD}${BLUE}═══════════════════════════════════════════════════════════════${NC}\n"
}

print_section() {
    echo -e "\n${BOLD}${CYAN}▶ $1${NC}"
    echo -e "${CYAN}───────────────────────────────────────────────────────────────${NC}"
}

print_success() {
    echo -e "${GREEN}✓${NC} $1"
}

print_error() {
    echo -e "${RED}✗${NC} $1" >&2
}

print_warning() {
    echo -e "${YELLOW}⚠${NC} $1"
}

print_info() {
    echo -e "${BLUE}ℹ${NC} $1"
}

print_status() {
    local status=$1
    local message=$2
    case "$status" in
        ok|success|running)
            echo -e "  ${GREEN}●${NC} $message"
            ;;
        warning|degraded)
            echo -e "  ${YELLOW}●${NC} $message"
            ;;
        error|failed|critical)
            echo -e "  ${RED}●${NC} $message"
            ;;
        *)
            echo -e "  ${BLUE}●${NC} $message"
            ;;
    esac
}

#==============================================================================
# CONFIGURATION PARSING
#==============================================================================
declare -A CONFIG

load_config() {
    local config_file="${1:-$CONFIG_FILE}"

    if [[ ! -f "$config_file" ]]; then
        print_error "Configuration file not found: $config_file"
        print_info "Copy config/supervisor.conf.example to config/supervisor.conf"
        return 1
    fi

    local current_section=""
    while IFS= read -r line || [[ -n "$line" ]]; do
        # Skip comments and empty lines
        [[ "$line" =~ ^[[:space:]]*# ]] && continue
        [[ -z "${line// }" ]] && continue

        # Section header
        if [[ "$line" =~ ^\[([a-zA-Z_]+)\]$ ]]; then
            current_section="${BASH_REMATCH[1]}"
            continue
        fi

        # Key=Value pair
        if [[ "$line" =~ ^([a-zA-Z_][a-zA-Z0-9_]*)=(.*)$ ]]; then
            local key="${BASH_REMATCH[1]}"
            local value="${BASH_REMATCH[2]}"
            # Remove surrounding quotes if present
            value="${value%\"}"
            value="${value#\"}"
            value="${value%\'}"
            value="${value#\'}"
            # Expand ~ to home directory
            value="${value/#\~/$HOME}"

            if [[ -n "$current_section" ]]; then
                CONFIG["${current_section}_${key}"]="$value"
            else
                CONFIG["$key"]="$value"
            fi
        fi
    done < "$config_file"
}

get_config() {
    local key="$1"
    local default="${2:-}"
    echo "${CONFIG[$key]:-$default}"
}

require_config() {
    local key="$1"
    local value="${CONFIG[$key]:-}"
    if [[ -z "$value" ]]; then
        print_error "Required configuration missing: $key"
        return 1
    fi
    echo "$value"
}

#==============================================================================
# SSH FUNCTIONS
#==============================================================================
ssh_cmd() {
    local host=$(get_config "raspberry_host")
    local user=$(get_config "raspberry_user" "pi")
    local key=$(get_config "raspberry_ssh_key" "$HOME/.ssh/id_rsa")
    local port=$(get_config "raspberry_ssh_port" "22")
    local timeout=$(get_config "raspberry_timeout" "10")

    ssh -i "$key" \
        -p "$port" \
        -o ConnectTimeout="$timeout" \
        -o StrictHostKeyChecking=accept-new \
        -o BatchMode=yes \
        "${user}@${host}" "$@"
}

ssh_check() {
    ssh_cmd "echo 'ok'" &>/dev/null
}

# Execute command on remote and capture output
ssh_exec() {
    local cmd="$1"
    ssh_cmd "$cmd" 2>/dev/null
}

# Copy file from remote
ssh_get() {
    local remote_path="$1"
    local local_path="$2"
    local host=$(get_config "raspberry_host")
    local user=$(get_config "raspberry_user" "pi")
    local key=$(get_config "raspberry_ssh_key" "$HOME/.ssh/id_rsa")
    local port=$(get_config "raspberry_ssh_port" "22")

    scp -i "$key" \
        -P "$port" \
        -o StrictHostKeyChecking=accept-new \
        -o BatchMode=yes \
        "${user}@${host}:${remote_path}" "$local_path"
}

# Copy file to remote
ssh_put() {
    local local_path="$1"
    local remote_path="$2"
    local host=$(get_config "raspberry_host")
    local user=$(get_config "raspberry_user" "pi")
    local key=$(get_config "raspberry_ssh_key" "$HOME/.ssh/id_rsa")
    local port=$(get_config "raspberry_ssh_port" "22")

    scp -i "$key" \
        -P "$port" \
        -o StrictHostKeyChecking=accept-new \
        -o BatchMode=yes \
        "$local_path" "${user}@${host}:${remote_path}"
}

# Rsync from remote
rsync_from_remote() {
    local remote_path="$1"
    local local_path="$2"
    local extra_args="${3:-}"
    local host=$(get_config "raspberry_host")
    local user=$(get_config "raspberry_user" "pi")
    local key=$(get_config "raspberry_ssh_key" "$HOME/.ssh/id_rsa")
    local port=$(get_config "raspberry_ssh_port" "22")

    rsync -avz --progress \
        -e "ssh -i $key -p $port -o StrictHostKeyChecking=accept-new" \
        $extra_args \
        "${user}@${host}:${remote_path}" "$local_path"
}

#==============================================================================
# DOCKER FUNCTIONS (Remote)
#==============================================================================
docker_cmd() {
    ssh_exec "docker $*"
}

docker_compose_cmd() {
    local compose_path=$(get_config "wordpress_compose_path" "/opt/wordpress")
    ssh_exec "cd $compose_path && docker compose $*"
}

docker_container_running() {
    local container="$1"
    local status=$(docker_cmd "inspect -f '{{.State.Running}}' $container" 2>/dev/null)
    [[ "$status" == "true" ]]
}

docker_container_health() {
    local container="$1"
    docker_cmd "inspect -f '{{.State.Health.Status}}' $container" 2>/dev/null || echo "unknown"
}

docker_exec() {
    local container="$1"
    shift
    docker_cmd "exec $container $*"
}

#==============================================================================
# LOGGING
#==============================================================================
LOG_FILE="${LOG_FILE:-$PROJECT_ROOT/logs/supervisor.log}"

log() {
    local level="$1"
    shift
    local message="$*"
    local timestamp=$(date '+%Y-%m-%d %H:%M:%S')

    # Ensure log directory exists
    mkdir -p "$(dirname "$LOG_FILE")"

    echo "[$timestamp] [$level] $message" >> "$LOG_FILE"
}

log_info() {
    log "INFO" "$@"
}

log_warning() {
    log "WARNING" "$@"
}

log_error() {
    log "ERROR" "$@"
}

#==============================================================================
# NOTIFICATIONS
#==============================================================================
send_notification() {
    local title="$1"
    local message="$2"
    local urgency="${3:-normal}"  # low, normal, critical

    # Desktop notification
    if [[ $(get_config "monitoring_notifications" "true") == "true" ]]; then
        if command -v notify-send &>/dev/null; then
            notify-send -u "$urgency" "$title" "$message" 2>/dev/null || true
        elif command -v osascript &>/dev/null; then
            osascript -e "display notification \"$message\" with title \"$title\"" 2>/dev/null || true
        fi
    fi

    # Slack notification
    if [[ $(get_config "notifications_slack_enabled" "false") == "true" ]]; then
        local webhook_url=$(get_config "notifications_slack_webhook_url")
        if [[ -n "$webhook_url" ]]; then
            curl -s -X POST -H 'Content-type: application/json' \
                --data "{\"text\":\"*$title*\n$message\"}" \
                "$webhook_url" &>/dev/null || true
        fi
    fi

    # Webhook notification
    if [[ $(get_config "notifications_webhook_enabled" "false") == "true" ]]; then
        local webhook_url=$(get_config "notifications_webhook_url")
        if [[ -n "$webhook_url" ]]; then
            curl -s -X POST -H 'Content-type: application/json' \
                --data "{\"title\":\"$title\",\"message\":\"$message\",\"urgency\":\"$urgency\"}" \
                "$webhook_url" &>/dev/null || true
        fi
    fi
}

#==============================================================================
# UTILITIES
#==============================================================================
# Human readable file size
human_size() {
    local bytes=$1
    if [[ $bytes -lt 1024 ]]; then
        echo "${bytes}B"
    elif [[ $bytes -lt 1048576 ]]; then
        echo "$(( bytes / 1024 ))KB"
    elif [[ $bytes -lt 1073741824 ]]; then
        echo "$(( bytes / 1048576 ))MB"
    else
        echo "$(( bytes / 1073741824 ))GB"
    fi
}

# Check if command exists
require_command() {
    local cmd="$1"
    if ! command -v "$cmd" &>/dev/null; then
        print_error "Required command not found: $cmd"
        return 1
    fi
}

# Generate unique ID
generate_id() {
    date '+%Y%m%d_%H%M%S'_$(head -c 4 /dev/urandom | xxd -p)
}

# Confirm action
confirm() {
    local message="${1:-Are you sure?}"
    read -p "$message [y/N] " -n 1 -r
    echo
    [[ $REPLY =~ ^[Yy]$ ]]
}

# Spinner for long operations
spinner() {
    local pid=$1
    local message="${2:-Processing...}"
    local spin='⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏'
    local i=0

    while kill -0 "$pid" 2>/dev/null; do
        printf "\r${BLUE}%s${NC} %s" "${spin:i++%${#spin}:1}" "$message"
        sleep 0.1
    done
    printf "\r"
}

# Parse duration (e.g., "30d" -> seconds)
parse_duration() {
    local duration="$1"
    local value="${duration%[a-z]*}"
    local unit="${duration##*[0-9]}"

    case "$unit" in
        s|"") echo "$value" ;;
        m) echo $(( value * 60 )) ;;
        h) echo $(( value * 3600 )) ;;
        d) echo $(( value * 86400 )) ;;
        w) echo $(( value * 604800 )) ;;
        *) echo "$value" ;;
    esac
}

#==============================================================================
# INITIALIZATION
#==============================================================================
init_supervisor() {
    # Load configuration
    if [[ -f "$CONFIG_FILE" ]]; then
        load_config "$CONFIG_FILE"
    fi

    # Ensure required directories exist
    mkdir -p "$PROJECT_ROOT/logs"
    mkdir -p "$PROJECT_ROOT/backups"
}
