#!/bin/bash
#==============================================================================
# TLS Supervisor - WordPress Raspberry Pi Management Tool
#
# A comprehensive supervision, backup, and disaster recovery solution
# for WordPress sites running on Raspberry Pi.
#
# Usage: ./tls-supervisor.sh <command> [options]
#
# Commands:
#   status      - Full system health check
#   watch       - Continuous monitoring mode
#   stats       - WordPress statistics
#   backup      - Create backup (full|db|files)
#   restore     - Restore from backup
#   list        - List available backups
#   provision   - Run Ansible provisioning
#   setup       - Initial setup wizard
#   help        - Show this help message
#
#==============================================================================

set -euo pipefail

# Script location
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Source common functions
source "$SCRIPT_DIR/scripts/lib/common.sh"

#==============================================================================
# VERSION AND INFO
#==============================================================================
VERSION="1.0.0"

show_banner() {
    echo -e "${BOLD}${BLUE}"
    cat << 'EOF'
  _____ _     ____    ____                             _
 |_   _| |   / ___|  / ___| _   _ _ __   ___ _ ____   _(_)___  ___  _ __
   | | | |   \___ \  \___ \| | | | '_ \ / _ \ '__\ \ / / / __|/ _ \| '__|
   | | | |___ ___) |  ___) | |_| | |_) |  __/ |   \ V /| \__ \ (_) | |
   |_| |_____|____/  |____/ \__,_| .__/ \___|_|    \_/ |_|___/\___/|_|
                                 |_|
EOF
    echo -e "${NC}"
    echo -e "  ${CYAN}WordPress Raspberry Pi Management Tool${NC} v${VERSION}"
    echo ""
}

show_help() {
    show_banner

    cat << EOF
${BOLD}USAGE${NC}
    ./tls-supervisor.sh <command> [options]

${BOLD}COMMANDS${NC}

  ${BOLD}Monitoring${NC}
    status              Full system health check
    watch               Continuous monitoring mode (Ctrl+C to stop)
    ping                Quick connectivity check

  ${BOLD}Statistics${NC}
    stats [type]        WordPress statistics
                        Types: all, summary, content, comments, users, database, json

  ${BOLD}Backup${NC}
    backup [type]       Create backup
                        Types: full (default), db, files
    list                List available backups
    verify <id>         Verify backup integrity
    cleanup             Remove old backups

  ${BOLD}Restore${NC}
    restore [type] [id] Restore from backup
                        Types: full (default), db, files
                        If id is omitted, uses latest backup
    rollback [id]       Rollback to safety backup

  ${BOLD}Provisioning${NC}
    provision           Run Ansible playbook (full server setup)
    provision --check   Dry-run mode (no changes)

  ${BOLD}Setup${NC}
    setup               Interactive setup wizard
    test-connection     Test SSH connection to Raspberry Pi

  ${BOLD}Other${NC}
    version             Show version information
    help                Show this help message

${BOLD}EXAMPLES${NC}
    # Check system status
    ./tls-supervisor.sh status

    # Create a full backup
    ./tls-supervisor.sh backup full

    # Restore database from specific backup
    ./tls-supervisor.sh restore db backup_20240115_120000

    # Get WordPress statistics in JSON format
    ./tls-supervisor.sh stats json

    # Start continuous monitoring
    ./tls-supervisor.sh watch

    # Provision a new Raspberry Pi
    ./tls-supervisor.sh provision

${BOLD}CONFIGURATION${NC}
    Configuration file: config/supervisor.conf
    Copy config/supervisor.conf.example and edit with your settings.

${BOLD}DOCKER USAGE${NC}
    # Build and run with Docker Compose
    cd docker && docker compose build
    docker compose run supervisor status

    # Start continuous monitoring
    docker compose --profile monitoring up -d

${BOLD}MORE INFORMATION${NC}
    Documentation: docs/
    GitHub: https://github.com/yourusername/tlsSupervisor

EOF
}

#==============================================================================
# SETUP WIZARD
#==============================================================================

run_setup() {
    show_banner
    print_header "Initial Setup Wizard"

    local config_file="$SCRIPT_DIR/config/supervisor.conf"
    local example_file="$SCRIPT_DIR/config/supervisor.conf.example"

    # Check if config exists
    if [[ -f "$config_file" ]]; then
        print_warning "Configuration file already exists: $config_file"
        if ! confirm "Overwrite existing configuration?"; then
            print_info "Setup cancelled"
            exit 0
        fi
    fi

    echo ""
    print_section "Raspberry Pi Connection"

    read -p "Raspberry Pi IP address or hostname: " rpi_host
    read -p "SSH username [pi]: " rpi_user
    rpi_user="${rpi_user:-pi}"
    read -p "SSH key path [~/.ssh/id_rsa]: " ssh_key
    ssh_key="${ssh_key:-~/.ssh/id_rsa}"

    echo ""
    print_section "WordPress Configuration"

    read -p "WordPress docker-compose path [/opt/wordpress]: " wp_path
    wp_path="${wp_path:-/opt/wordpress}"
    read -p "WordPress container name [wordpress_app]: " wp_container
    wp_container="${wp_container:-wordpress_app}"
    read -p "Database container name [wordpress_db]: " db_container
    db_container="${db_container:-wordpress_db}"
    read -p "Database name [wordpress]: " db_name
    db_name="${db_name:-wordpress}"
    read -p "Database user [wordpress]: " db_user
    db_user="${db_user:-wordpress}"

    # Create configuration
    cat > "$config_file" << EOF
# TLS Supervisor Configuration
# Generated by setup wizard on $(date)

[raspberry]
host=$rpi_host
user=$rpi_user
ssh_key=$ssh_key
ssh_port=22
timeout=10

[wordpress]
compose_path=$wp_path
db_container=$db_container
wp_container=$wp_container
db_name=$db_name
db_user=$db_user
site_url=http://$rpi_host

[backup]
local_path=./backups
retention_days=30
max_backups=50
compression_level=6
include_uploads=true
include_themes=true
include_plugins=true

[monitoring]
check_interval=60
notifications=true
disk_warning_threshold=80
disk_critical_threshold=90
memory_warning_threshold=80
cpu_warning_threshold=2.0

[healthcheck]
http_check=true
expected_status=200
http_timeout=10
EOF

    print_success "Configuration saved to: $config_file"

    echo ""
    print_section "Testing Connection"

    # Test SSH connection
    init_supervisor
    if ssh_check; then
        print_success "SSH connection successful!"

        # Test Docker
        if ssh_exec "docker ps" &>/dev/null; then
            print_success "Docker is running"

            # Check WordPress containers
            if docker_container_running "$wp_container"; then
                print_success "WordPress container is running"
            else
                print_warning "WordPress container not found: $wp_container"
            fi

            if docker_container_running "$db_container"; then
                print_success "Database container is running"
            else
                print_warning "Database container not found: $db_container"
            fi
        else
            print_warning "Docker is not running or not accessible"
        fi
    else
        print_error "SSH connection failed!"
        print_info "Please check your settings and try again"
    fi

    echo ""
    print_success "Setup complete!"
    echo ""
    echo "Next steps:"
    echo "  1. Review and edit config/supervisor.conf if needed"
    echo "  2. Run './tls-supervisor.sh status' to check your system"
    echo "  3. Run './tls-supervisor.sh backup full' to create your first backup"
}

test_connection() {
    init_supervisor

    print_header "Connection Test"

    local host=$(get_config "raspberry_host")
    local user=$(get_config "raspberry_user" "pi")

    print_info "Testing connection to ${user}@${host}..."

    if ssh_check; then
        print_success "SSH connection successful!"

        # Get some basic info
        local hostname=$(ssh_exec "hostname")
        local os=$(ssh_exec "cat /etc/os-release | grep PRETTY_NAME | cut -d'\"' -f2")
        local uptime=$(ssh_exec "uptime -p")
        local docker_version=$(ssh_exec "docker --version 2>/dev/null" || echo "Not installed")

        echo ""
        print_section "System Information"
        echo "  Hostname: $hostname"
        echo "  OS: $os"
        echo "  Uptime: $uptime"
        echo "  Docker: $docker_version"
    else
        print_error "Connection failed!"
        echo ""
        echo "Troubleshooting:"
        echo "  1. Check that the Raspberry Pi is powered on and connected"
        echo "  2. Verify the IP address in config/supervisor.conf"
        echo "  3. Ensure SSH is enabled on the Raspberry Pi"
        echo "  4. Check that your SSH key is correctly configured"
        exit 1
    fi
}

#==============================================================================
# ANSIBLE PROVISIONING
#==============================================================================

run_provision() {
    local check_mode=""
    if [[ "${1:-}" == "--check" ]]; then
        check_mode="--check"
        print_info "Running in check mode (dry-run)"
    fi

    print_header "Ansible Provisioning"

    # Check if Ansible is installed
    if ! command -v ansible-playbook &>/dev/null; then
        print_error "Ansible is not installed"
        print_info "Install with: pip install ansible"
        exit 1
    fi

    local inventory="$SCRIPT_DIR/ansible/inventory/hosts.yml"
    local playbook="$SCRIPT_DIR/ansible/playbooks/provision-raspberry.yml"

    if [[ ! -f "$inventory" ]]; then
        print_error "Inventory file not found: $inventory"
        print_info "Edit ansible/inventory/hosts.yml with your server details"
        exit 1
    fi

    if [[ ! -f "$playbook" ]]; then
        print_error "Playbook not found: $playbook"
        exit 1
    fi

    print_info "Using inventory: $inventory"
    print_info "Running playbook: $playbook"
    echo ""

    # Run Ansible
    ansible-playbook \
        -i "$inventory" \
        $check_mode \
        "$playbook"
}

#==============================================================================
# MAIN ENTRY POINT
#==============================================================================

main() {
    local command="${1:-help}"
    shift || true

    case "$command" in
        # Monitoring
        status)
            init_supervisor
            source "$SCRIPT_DIR/scripts/monitor.sh"
            run_full_check
            ;;
        watch)
            init_supervisor
            source "$SCRIPT_DIR/scripts/monitor.sh"
            run_watch_mode
            ;;
        ping|quick)
            init_supervisor
            source "$SCRIPT_DIR/scripts/monitor.sh"
            run_quick_check
            ;;

        # Statistics
        stats)
            init_supervisor
            source "$SCRIPT_DIR/scripts/stats.sh"
            main "${1:-all}"
            ;;

        # Backup
        backup)
            init_supervisor
            source "$SCRIPT_DIR/scripts/backup.sh"
            main "${1:-full}"
            ;;
        list|list-backups)
            init_supervisor
            source "$SCRIPT_DIR/scripts/backup.sh"
            list_backups
            ;;
        verify)
            init_supervisor
            source "$SCRIPT_DIR/scripts/backup.sh"
            verify_backup "$1"
            ;;
        cleanup)
            init_supervisor
            source "$SCRIPT_DIR/scripts/backup.sh"
            cleanup_old_backups
            ;;

        # Restore
        restore)
            init_supervisor
            source "$SCRIPT_DIR/scripts/restore.sh"
            main "${1:-full}" "${2:-}"
            ;;
        rollback)
            init_supervisor
            source "$SCRIPT_DIR/scripts/restore.sh"
            rollback_to_safety "${1:-}"
            ;;

        # Provisioning
        provision)
            run_provision "$@"
            ;;

        # Setup
        setup)
            run_setup
            ;;
        test-connection|test)
            test_connection
            ;;

        # Info
        version|-v|--version)
            echo "TLS Supervisor v$VERSION"
            ;;
        help|-h|--help)
            show_help
            ;;

        *)
            print_error "Unknown command: $command"
            echo ""
            echo "Run './tls-supervisor.sh help' for usage information"
            exit 1
            ;;
    esac
}

# Run main function
main "$@"
