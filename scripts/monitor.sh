#!/bin/bash
#==============================================================================
# TLS Supervisor - Monitoring Script
# Monitors Raspberry Pi system health and WordPress services
#==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

#==============================================================================
# SYSTEM MONITORING
#==============================================================================

check_ssh_connection() {
    print_section "SSH Connection"

    local host=$(get_config "raspberry_host")
    local user=$(get_config "raspberry_user" "pi")

    if ssh_check; then
        print_status "ok" "Connected to ${user}@${host}"
        return 0
    else
        print_status "error" "Cannot connect to ${user}@${host}"
        log_error "SSH connection failed to ${host}"
        return 1
    fi
}

check_system_resources() {
    print_section "System Resources"

    # CPU Load
    local load=$(ssh_exec "cat /proc/loadavg | cut -d' ' -f1-3")
    local load1=$(echo "$load" | cut -d' ' -f1)
    local cpu_threshold=$(get_config "monitoring_cpu_warning_threshold" "2.0")

    if (( $(echo "$load1 > $cpu_threshold" | bc -l) )); then
        print_status "warning" "CPU Load: $load (threshold: $cpu_threshold)"
    else
        print_status "ok" "CPU Load: $load"
    fi

    # Memory
    local mem_info=$(ssh_exec "free -m | grep Mem")
    local mem_total=$(echo "$mem_info" | awk '{print $2}')
    local mem_used=$(echo "$mem_info" | awk '{print $3}')
    local mem_percent=$((mem_used * 100 / mem_total))
    local mem_threshold=$(get_config "monitoring_memory_warning_threshold" "80")

    if [[ $mem_percent -ge $mem_threshold ]]; then
        print_status "warning" "Memory: ${mem_used}MB / ${mem_total}MB (${mem_percent}%)"
    else
        print_status "ok" "Memory: ${mem_used}MB / ${mem_total}MB (${mem_percent}%)"
    fi

    # Disk Usage
    local disk_info=$(ssh_exec "df -h / | tail -1")
    local disk_used=$(echo "$disk_info" | awk '{print $3}')
    local disk_total=$(echo "$disk_info" | awk '{print $2}')
    local disk_percent=$(echo "$disk_info" | awk '{print $5}' | tr -d '%')
    local disk_warning=$(get_config "monitoring_disk_warning_threshold" "80")
    local disk_critical=$(get_config "monitoring_disk_critical_threshold" "90")

    if [[ $disk_percent -ge $disk_critical ]]; then
        print_status "critical" "Disk: ${disk_used} / ${disk_total} (${disk_percent}%) - CRITICAL"
        send_notification "Disk Critical" "Disk usage at ${disk_percent}%" "critical"
    elif [[ $disk_percent -ge $disk_warning ]]; then
        print_status "warning" "Disk: ${disk_used} / ${disk_total} (${disk_percent}%)"
    else
        print_status "ok" "Disk: ${disk_used} / ${disk_total} (${disk_percent}%)"
    fi

    # Temperature (Raspberry Pi specific)
    local temp=$(ssh_exec "cat /sys/class/thermal/thermal_zone0/temp 2>/dev/null" || echo "0")
    if [[ "$temp" != "0" ]]; then
        temp=$((temp / 1000))
        if [[ $temp -ge 80 ]]; then
            print_status "critical" "CPU Temperature: ${temp}°C - THROTTLING LIKELY"
        elif [[ $temp -ge 70 ]]; then
            print_status "warning" "CPU Temperature: ${temp}°C"
        else
            print_status "ok" "CPU Temperature: ${temp}°C"
        fi
    fi

    # Uptime
    local uptime=$(ssh_exec "uptime -p")
    print_status "info" "Uptime: $uptime"
}

check_docker_status() {
    print_section "Docker Status"

    # Check Docker daemon
    if ssh_exec "docker info" &>/dev/null; then
        print_status "ok" "Docker daemon running"
    else
        print_status "error" "Docker daemon not running"
        log_error "Docker daemon not responding"
        return 1
    fi

    # List all containers status
    local containers=$(ssh_exec "docker ps -a --format '{{.Names}}|{{.Status}}|{{.State}}'")

    if [[ -z "$containers" ]]; then
        print_status "warning" "No Docker containers found"
        return 0
    fi

    while IFS='|' read -r name status state; do
        case "$state" in
            running)
                print_status "ok" "$name: $status"
                ;;
            exited|dead)
                print_status "error" "$name: $status"
                ;;
            *)
                print_status "warning" "$name: $status"
                ;;
        esac
    done <<< "$containers"
}

check_wordpress_containers() {
    print_section "WordPress Containers"

    local db_container=$(get_config "wordpress_db_container" "wordpress_db")
    local wp_container=$(get_config "wordpress_wp_container" "wordpress_app")
    local nginx_container=$(get_config "wordpress_nginx_container" "")

    # Check WordPress container
    if docker_container_running "$wp_container"; then
        print_status "ok" "WordPress container ($wp_container): Running"

        # Check WordPress health
        local health=$(docker_container_health "$wp_container")
        if [[ "$health" == "healthy" ]]; then
            print_status "ok" "  Health: $health"
        elif [[ "$health" == "unhealthy" ]]; then
            print_status "error" "  Health: $health"
        else
            print_status "info" "  Health: $health"
        fi
    else
        print_status "error" "WordPress container ($wp_container): Not running"
        log_error "WordPress container not running"
    fi

    # Check Database container
    if docker_container_running "$db_container"; then
        print_status "ok" "Database container ($db_container): Running"

        # Check if MySQL is accepting connections
        local db_check=$(docker_exec "$db_container" "mysqladmin ping -h localhost" 2>/dev/null)
        if [[ "$db_check" == *"alive"* ]]; then
            print_status "ok" "  MySQL: Responding to ping"
        else
            print_status "warning" "  MySQL: Not responding to ping"
        fi
    else
        print_status "error" "Database container ($db_container): Not running"
        log_error "Database container not running"
    fi

    # Check Nginx container if configured
    if [[ -n "$nginx_container" ]]; then
        if docker_container_running "$nginx_container"; then
            print_status "ok" "Nginx container ($nginx_container): Running"
        else
            print_status "error" "Nginx container ($nginx_container): Not running"
        fi
    fi
}

check_wordpress_http() {
    print_section "WordPress HTTP Health"

    local http_check=$(get_config "healthcheck_http_check" "true")
    if [[ "$http_check" != "true" ]]; then
        print_info "HTTP health check disabled"
        return 0
    fi

    local site_url=$(get_config "wordpress_site_url" "http://localhost")
    local timeout=$(get_config "healthcheck_http_timeout" "10")
    local expected_status=$(get_config "healthcheck_expected_status" "200")

    # Check from the Raspberry Pi itself
    local http_status=$(ssh_exec "curl -s -o /dev/null -w '%{http_code}' --max-time $timeout '$site_url'" 2>/dev/null)

    if [[ "$http_status" == "$expected_status" ]]; then
        print_status "ok" "Site responding: $site_url (HTTP $http_status)"
    elif [[ "$http_status" =~ ^[2-3] ]]; then
        print_status "warning" "Site responding: $site_url (HTTP $http_status, expected $expected_status)"
    else
        print_status "error" "Site not responding: $site_url (HTTP $http_status)"
        log_error "WordPress HTTP check failed: $http_status"
    fi

    # Check response time
    local response_time=$(ssh_exec "curl -s -o /dev/null -w '%{time_total}' --max-time $timeout '$site_url'" 2>/dev/null)
    if [[ -n "$response_time" ]]; then
        if (( $(echo "$response_time > 3" | bc -l) )); then
            print_status "warning" "Response time: ${response_time}s (slow)"
        else
            print_status "ok" "Response time: ${response_time}s"
        fi
    fi
}

check_ssl_certificate() {
    print_section "SSL Certificate"

    local site_url=$(get_config "wordpress_site_url" "http://localhost")

    # Only check if HTTPS
    if [[ "$site_url" != https://* ]]; then
        print_info "Site is not using HTTPS, skipping SSL check"
        return 0
    fi

    local domain=$(echo "$site_url" | sed -E 's|https://([^/]+).*|\1|')

    # Check certificate expiry from remote
    local cert_info=$(ssh_exec "echo | openssl s_client -servername $domain -connect $domain:443 2>/dev/null | openssl x509 -noout -dates" 2>/dev/null)

    if [[ -n "$cert_info" ]]; then
        local expiry=$(echo "$cert_info" | grep "notAfter" | cut -d= -f2)
        local expiry_epoch=$(date -d "$expiry" +%s 2>/dev/null || echo "0")
        local now_epoch=$(date +%s)
        local days_left=$(( (expiry_epoch - now_epoch) / 86400 ))

        if [[ $days_left -le 7 ]]; then
            print_status "critical" "Certificate expires in $days_left days"
            send_notification "SSL Critical" "Certificate expires in $days_left days" "critical"
        elif [[ $days_left -le 30 ]]; then
            print_status "warning" "Certificate expires in $days_left days"
        else
            print_status "ok" "Certificate valid for $days_left days"
        fi
    else
        print_status "warning" "Could not check SSL certificate"
    fi
}

check_recent_logs() {
    print_section "Recent Log Activity"

    local wp_container=$(get_config "wordpress_wp_container" "wordpress_app")
    local db_container=$(get_config "wordpress_db_container" "wordpress_db")

    # Check for errors in WordPress logs
    local wp_errors=$(docker_cmd "logs --since 1h $wp_container 2>&1 | grep -i 'error\|fatal\|critical' | tail -5")
    if [[ -n "$wp_errors" ]]; then
        print_status "warning" "WordPress container has recent errors:"
        echo "$wp_errors" | head -3 | while read -r line; do
            echo "    $line"
        done
    else
        print_status "ok" "No recent errors in WordPress logs"
    fi

    # Check for errors in database logs
    local db_errors=$(docker_cmd "logs --since 1h $db_container 2>&1 | grep -i 'error\|fatal\|critical' | tail -5")
    if [[ -n "$db_errors" ]]; then
        print_status "warning" "Database container has recent errors:"
        echo "$db_errors" | head -3 | while read -r line; do
            echo "    $line"
        done
    else
        print_status "ok" "No recent errors in database logs"
    fi
}

#==============================================================================
# MAIN FUNCTIONS
#==============================================================================

run_full_check() {
    print_header "TLS Supervisor - System Status"

    local start_time=$(date +%s)
    local has_errors=0

    check_ssh_connection || has_errors=1

    if [[ $has_errors -eq 0 ]]; then
        check_system_resources
        check_docker_status
        check_wordpress_containers
        check_wordpress_http
        check_ssl_certificate
        check_recent_logs
    fi

    local end_time=$(date +%s)
    local duration=$((end_time - start_time))

    echo ""
    print_info "Check completed in ${duration}s at $(date '+%Y-%m-%d %H:%M:%S')"

    log_info "Status check completed in ${duration}s"

    return $has_errors
}

run_watch_mode() {
    local interval=$(get_config "monitoring_check_interval" "60")

    print_header "TLS Supervisor - Watch Mode"
    print_info "Checking every ${interval}s. Press Ctrl+C to stop."
    echo ""

    while true; do
        clear
        run_full_check
        echo ""
        print_info "Next check in ${interval}s..."
        sleep "$interval"
    done
}

run_quick_check() {
    # Quick connectivity check
    if ssh_check; then
        local wp_container=$(get_config "wordpress_wp_container" "wordpress_app")
        if docker_container_running "$wp_container"; then
            echo "OK"
            return 0
        fi
    fi
    echo "FAIL"
    return 1
}

#==============================================================================
# ENTRY POINT
#==============================================================================

main() {
    init_supervisor

    local mode="${1:-full}"

    case "$mode" in
        full|status)
            run_full_check
            ;;
        watch)
            run_watch_mode
            ;;
        quick|ping)
            run_quick_check
            ;;
        *)
            print_error "Unknown mode: $mode"
            echo "Usage: $0 [full|watch|quick]"
            exit 1
            ;;
    esac
}

# Run if executed directly
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
