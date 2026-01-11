#!/bin/bash
#==============================================================================
# TLS Supervisor - Restore Script
# Restores WordPress from backups (database + files)
#==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

#==============================================================================
# RESTORE HELPERS
#==============================================================================

get_backup_dir() {
    local backup_path=$(get_config "backup_local_path" "$PROJECT_ROOT/backups")
    if [[ "$backup_path" != /* ]]; then
        backup_path="$PROJECT_ROOT/$backup_path"
    fi
    echo "$backup_path"
}

validate_backup() {
    local backup_id="$1"
    local backup_dir=$(get_backup_dir)
    local backup_path="${backup_dir}/${backup_id}"

    if [[ ! -d "$backup_path" ]]; then
        print_error "Backup not found: $backup_id"
        return 1
    fi

    # Check for essential files
    local has_db=false
    local has_files=false

    [[ -f "$backup_path"/*_database.sql.gz ]] && has_db=true
    [[ -f "$backup_path"/*_uploads.tar.gz ]] && has_files=true
    [[ -f "$backup_path"/*_themes.tar.gz ]] && has_files=true
    [[ -f "$backup_path"/*_plugins.tar.gz ]] && has_files=true

    if [[ "$has_db" == "false" && "$has_files" == "false" ]]; then
        print_error "Backup appears to be empty or corrupt"
        return 1
    fi

    echo "$backup_path"
    return 0
}

get_latest_backup() {
    local backup_dir=$(get_backup_dir)
    local latest=$(find "$backup_dir" -maxdepth 1 -type d -name "backup_*" | sort -r | head -1)

    if [[ -z "$latest" ]]; then
        print_error "No backups found"
        return 1
    fi

    basename "$latest"
}

#==============================================================================
# PRE-RESTORE SAFETY
#==============================================================================

create_pre_restore_backup() {
    local restore_id="$1"

    print_section "Pre-Restore Safety Backup"
    print_info "Creating safety backup before restore..."

    # Source the backup script functions
    source "$SCRIPT_DIR/backup.sh"

    local safety_id="pre_restore_${restore_id}_$(date '+%H%M%S')"

    # Quick database backup
    local backup_dir=$(get_backup_dir)
    local safety_dir="${backup_dir}/${safety_id}"
    mkdir -p "$safety_dir"

    local db_container=$(get_config "wordpress_db_container" "wordpress_db")
    local db_name=$(get_config "wordpress_db_name" "wordpress")
    local db_user=$(get_config "wordpress_db_user" "wordpress")

    local dump_file="${safety_dir}/${safety_id}_database.sql.gz"
    local remote_dump="/tmp/${safety_id}_db.sql"

    if ssh_exec "docker exec $db_container mysqldump --user=$db_user --single-transaction $db_name 2>/dev/null | gzip" > "$dump_file"; then
        print_success "Safety backup created: $safety_id"
        log_info "Pre-restore safety backup: $safety_id"
        echo "$safety_id"
        return 0
    else
        print_warning "Could not create safety backup"
        rm -rf "$safety_dir"
        return 1
    fi
}

stop_wordpress_services() {
    print_section "Stopping WordPress Services"

    local compose_path=$(get_config "wordpress_compose_path" "/opt/wordpress")
    local wp_container=$(get_config "wordpress_wp_container" "wordpress_app")

    # Stop WordPress container (keep database running)
    print_info "Stopping WordPress container..."

    if ssh_exec "cd $compose_path && docker compose stop $wp_container" &>/dev/null; then
        print_success "WordPress container stopped"
        return 0
    else
        print_warning "Could not stop WordPress container gracefully"
        # Try to stop anyway
        ssh_exec "docker stop $wp_container" &>/dev/null || true
        return 0
    fi
}

start_wordpress_services() {
    print_section "Starting WordPress Services"

    local compose_path=$(get_config "wordpress_compose_path" "/opt/wordpress")

    print_info "Starting all services..."

    if ssh_exec "cd $compose_path && docker compose up -d" &>/dev/null; then
        print_success "WordPress services started"

        # Wait for services to be ready
        print_info "Waiting for services to be ready..."
        sleep 5

        local wp_container=$(get_config "wordpress_wp_container" "wordpress_app")
        if docker_container_running "$wp_container"; then
            print_success "WordPress is running"
            return 0
        else
            print_warning "WordPress may not be fully started"
            return 1
        fi
    else
        print_error "Failed to start services"
        return 1
    fi
}

#==============================================================================
# DATABASE RESTORE
#==============================================================================

restore_database() {
    local backup_path="$1"
    local backup_id=$(basename "$backup_path")

    print_section "Database Restore"

    local db_file=$(find "$backup_path" -name "*_database.sql.gz" | head -1)

    if [[ ! -f "$db_file" ]]; then
        print_error "No database backup found in $backup_id"
        return 1
    fi

    local db_container=$(get_config "wordpress_db_container" "wordpress_db")
    local db_name=$(get_config "wordpress_db_name" "wordpress")
    local db_user=$(get_config "wordpress_db_user" "wordpress")

    print_info "Database file: $(basename "$db_file")"
    print_info "Size: $(du -h "$db_file" | cut -f1)"

    # Transfer to remote
    print_info "Transferring database dump..."
    local remote_file="/tmp/restore_db.sql.gz"

    if ! ssh_put "$db_file" "$remote_file"; then
        print_error "Failed to transfer database dump"
        return 1
    fi

    # Decompress and restore
    print_info "Restoring database (this may take a while)..."

    # Drop existing tables and restore
    local restore_cmd="gunzip -c $remote_file | docker exec -i $db_container mysql -u$db_user $db_name"

    if ssh_exec "$restore_cmd" 2>/dev/null; then
        print_success "Database restored successfully"

        # Cleanup
        ssh_exec "rm -f $remote_file"

        log_info "Database restored from $backup_id"
        return 0
    else
        print_error "Database restore failed"
        ssh_exec "rm -f $remote_file"
        log_error "Database restore failed from $backup_id"
        return 1
    fi
}

#==============================================================================
# FILES RESTORE
#==============================================================================

restore_uploads() {
    local backup_path="$1"

    print_section "Uploads Restore"

    local archive=$(find "$backup_path" -name "*_uploads.tar.gz" | head -1)

    if [[ ! -f "$archive" ]]; then
        print_info "No uploads backup found, skipping"
        return 0
    fi

    local wp_container=$(get_config "wordpress_wp_container" "wordpress_app")

    print_info "Uploads archive: $(basename "$archive")"
    print_info "Size: $(du -h "$archive" | cut -f1)"

    # Transfer archive
    print_info "Transferring uploads archive..."
    local remote_archive="/tmp/restore_uploads.tar.gz"

    if ! ssh_put "$archive" "$remote_archive"; then
        print_error "Failed to transfer uploads archive"
        return 1
    fi

    # Restore into container
    print_info "Restoring uploads..."

    # Backup existing uploads first (rename)
    ssh_exec "docker exec $wp_container mv /var/www/html/wp-content/uploads /var/www/html/wp-content/uploads.bak 2>/dev/null" || true

    # Extract new uploads
    local restore_cmd="cat $remote_archive | docker exec -i $wp_container tar -xzf - -C /var/www/html/wp-content"

    if ssh_exec "$restore_cmd" 2>/dev/null; then
        print_success "Uploads restored successfully"

        # Fix permissions
        ssh_exec "docker exec $wp_container chown -R www-data:www-data /var/www/html/wp-content/uploads" || true

        # Remove old backup
        ssh_exec "docker exec $wp_container rm -rf /var/www/html/wp-content/uploads.bak" || true

        # Cleanup
        ssh_exec "rm -f $remote_archive"

        return 0
    else
        # Restore old uploads if restore failed
        ssh_exec "docker exec $wp_container rm -rf /var/www/html/wp-content/uploads" || true
        ssh_exec "docker exec $wp_container mv /var/www/html/wp-content/uploads.bak /var/www/html/wp-content/uploads" || true
        ssh_exec "rm -f $remote_archive"

        print_error "Uploads restore failed"
        return 1
    fi
}

restore_themes() {
    local backup_path="$1"

    print_section "Themes Restore"

    local archive=$(find "$backup_path" -name "*_themes.tar.gz" | head -1)

    if [[ ! -f "$archive" ]]; then
        print_info "No themes backup found, skipping"
        return 0
    fi

    local wp_container=$(get_config "wordpress_wp_container" "wordpress_app")

    print_info "Themes archive: $(basename "$archive")"

    # Transfer archive
    local remote_archive="/tmp/restore_themes.tar.gz"
    ssh_put "$archive" "$remote_archive" || return 1

    # Backup and restore
    ssh_exec "docker exec $wp_container mv /var/www/html/wp-content/themes /var/www/html/wp-content/themes.bak 2>/dev/null" || true

    local restore_cmd="cat $remote_archive | docker exec -i $wp_container tar -xzf - -C /var/www/html/wp-content"

    if ssh_exec "$restore_cmd" 2>/dev/null; then
        print_success "Themes restored successfully"
        ssh_exec "docker exec $wp_container chown -R www-data:www-data /var/www/html/wp-content/themes" || true
        ssh_exec "docker exec $wp_container rm -rf /var/www/html/wp-content/themes.bak" || true
        ssh_exec "rm -f $remote_archive"
        return 0
    else
        ssh_exec "docker exec $wp_container rm -rf /var/www/html/wp-content/themes" || true
        ssh_exec "docker exec $wp_container mv /var/www/html/wp-content/themes.bak /var/www/html/wp-content/themes" || true
        ssh_exec "rm -f $remote_archive"
        print_error "Themes restore failed"
        return 1
    fi
}

restore_plugins() {
    local backup_path="$1"

    print_section "Plugins Restore"

    local archive=$(find "$backup_path" -name "*_plugins.tar.gz" | head -1)

    if [[ ! -f "$archive" ]]; then
        print_info "No plugins backup found, skipping"
        return 0
    fi

    local wp_container=$(get_config "wordpress_wp_container" "wordpress_app")

    print_info "Plugins archive: $(basename "$archive")"

    # Transfer archive
    local remote_archive="/tmp/restore_plugins.tar.gz"
    ssh_put "$archive" "$remote_archive" || return 1

    # Backup and restore
    ssh_exec "docker exec $wp_container mv /var/www/html/wp-content/plugins /var/www/html/wp-content/plugins.bak 2>/dev/null" || true

    local restore_cmd="cat $remote_archive | docker exec -i $wp_container tar -xzf - -C /var/www/html/wp-content"

    if ssh_exec "$restore_cmd" 2>/dev/null; then
        print_success "Plugins restored successfully"
        ssh_exec "docker exec $wp_container chown -R www-data:www-data /var/www/html/wp-content/plugins" || true
        ssh_exec "docker exec $wp_container rm -rf /var/www/html/wp-content/plugins.bak" || true
        ssh_exec "rm -f $remote_archive"
        return 0
    else
        ssh_exec "docker exec $wp_container rm -rf /var/www/html/wp-content/plugins" || true
        ssh_exec "docker exec $wp_container mv /var/www/html/wp-content/plugins.bak /var/www/html/wp-content/plugins" || true
        ssh_exec "rm -f $remote_archive"
        print_error "Plugins restore failed"
        return 1
    fi
}

restore_wp_config() {
    local backup_path="$1"

    print_section "Configuration Restore"

    local config_file=$(find "$backup_path" -name "*_wp-config.php" | head -1)

    if [[ ! -f "$config_file" ]]; then
        print_info "No wp-config.php backup found, skipping"
        return 0
    fi

    local wp_container=$(get_config "wordpress_wp_container" "wordpress_app")

    print_warning "Restoring wp-config.php can break your site if settings differ"

    if ! confirm "Restore wp-config.php?"; then
        print_info "Skipping wp-config.php restore"
        return 0
    fi

    # Backup current config
    ssh_exec "docker exec $wp_container cp /var/www/html/wp-config.php /var/www/html/wp-config.php.bak" || true

    # Transfer new config
    local remote_config="/tmp/restore_wp-config.php"
    ssh_put "$config_file" "$remote_config" || return 1

    # Copy into container
    if ssh_exec "docker cp $remote_config $wp_container:/var/www/html/wp-config.php" 2>/dev/null; then
        ssh_exec "docker exec $wp_container chown www-data:www-data /var/www/html/wp-config.php" || true
        ssh_exec "rm -f $remote_config"
        print_success "Configuration restored"
        return 0
    else
        ssh_exec "rm -f $remote_config"
        print_error "Configuration restore failed"
        return 1
    fi
}

#==============================================================================
# RESTORE OPERATIONS
#==============================================================================

restore_full() {
    local backup_id="$1"

    print_header "TLS Supervisor - Full Restore"

    # Use latest if not specified
    if [[ -z "$backup_id" ]]; then
        print_info "No backup specified, using latest..."
        backup_id=$(get_latest_backup) || exit 1
    fi

    print_info "Backup ID: $backup_id"

    # Validate backup
    local backup_path=$(validate_backup "$backup_id") || exit 1

    print_info "Backup path: $backup_path"

    # Check connection
    if ! ssh_check; then
        print_error "Cannot connect to Raspberry Pi"
        exit 1
    fi

    # Confirmation
    echo ""
    print_warning "This will restore your WordPress site from backup."
    print_warning "Current data will be replaced."
    echo ""

    if ! confirm "Continue with full restore?"; then
        print_info "Restore cancelled"
        exit 0
    fi

    # Create safety backup
    local safety_id=$(create_pre_restore_backup "$backup_id")

    # Stop services
    stop_wordpress_services

    # Restore database
    if ! restore_database "$backup_path"; then
        print_error "Database restore failed"
        start_wordpress_services
        exit 1
    fi

    # Restore files
    restore_uploads "$backup_path"
    restore_themes "$backup_path"
    restore_plugins "$backup_path"

    # Start services
    start_wordpress_services

    # Verify
    print_section "Post-Restore Verification"

    local wp_container=$(get_config "wordpress_wp_container" "wordpress_app")
    if docker_container_running "$wp_container"; then
        print_success "WordPress is running"
    else
        print_error "WordPress failed to start"
    fi

    # Summary
    print_section "Restore Summary"
    print_success "Restore completed!"
    echo "  Backup ID: $backup_id"
    [[ -n "$safety_id" ]] && echo "  Safety backup: $safety_id"
    echo ""
    print_info "Test your site to verify the restore was successful"

    log_info "Full restore completed from $backup_id"
}

restore_database_only() {
    local backup_id="$1"

    print_header "TLS Supervisor - Database Restore"

    if [[ -z "$backup_id" ]]; then
        backup_id=$(get_latest_backup) || exit 1
    fi

    local backup_path=$(validate_backup "$backup_id") || exit 1

    if ! ssh_check; then
        print_error "Cannot connect to Raspberry Pi"
        exit 1
    fi

    print_warning "This will replace your current database with the backup."

    if ! confirm "Continue with database restore?"; then
        print_info "Restore cancelled"
        exit 0
    fi

    create_pre_restore_backup "$backup_id"

    if restore_database "$backup_path"; then
        print_success "Database restore completed!"
        log_info "Database restored from $backup_id"
    else
        print_error "Database restore failed"
        exit 1
    fi
}

restore_files_only() {
    local backup_id="$1"

    print_header "TLS Supervisor - Files Restore"

    if [[ -z "$backup_id" ]]; then
        backup_id=$(get_latest_backup) || exit 1
    fi

    local backup_path=$(validate_backup "$backup_id") || exit 1

    if ! ssh_check; then
        print_error "Cannot connect to Raspberry Pi"
        exit 1
    fi

    print_warning "This will replace your current files with the backup."

    if ! confirm "Continue with files restore?"; then
        print_info "Restore cancelled"
        exit 0
    fi

    stop_wordpress_services

    restore_uploads "$backup_path"
    restore_themes "$backup_path"
    restore_plugins "$backup_path"

    start_wordpress_services

    print_success "Files restore completed!"
    log_info "Files restored from $backup_id"
}

#==============================================================================
# ROLLBACK
#==============================================================================

list_restore_points() {
    print_header "TLS Supervisor - Available Restore Points"

    local backup_dir=$(get_backup_dir)

    # List all backups that can be restored
    local backups=$(find "$backup_dir" -maxdepth 1 -type d -name "backup_*" -o -name "pre_restore_*" | sort -r)

    if [[ -z "$backups" ]]; then
        print_info "No restore points found"
        return 0
    fi

    printf "%-35s %-10s %-20s %s\n" "RESTORE POINT" "TYPE" "DATE" "CONTENTS"
    echo "──────────────────────────────────────────────────────────────────────────────"

    while read -r backup_path; do
        local backup_id=$(basename "$backup_path")
        local backup_type="backup"
        [[ "$backup_id" == pre_restore_* ]] && backup_type="safety"

        local date_part=$(echo "$backup_id" | grep -oP '\d{8}_\d{6}' | head -1)
        local date=$(echo "$date_part" | sed 's/_/ /' | sed 's/\(....\)\(..\)\(..\) \(..\)\(..\)\(..\)/\1-\2-\3 \4:\5:\6/')

        local contents=""
        [[ -f "$backup_path"/*_database.sql.gz ]] && contents+="db "
        [[ -f "$backup_path"/*_uploads.tar.gz ]] && contents+="uploads "
        [[ -f "$backup_path"/*_themes.tar.gz ]] && contents+="themes "
        [[ -f "$backup_path"/*_plugins.tar.gz ]] && contents+="plugins "

        printf "%-35s %-10s %-20s %s\n" "$backup_id" "$backup_type" "$date" "${contents:-empty}"
    done <<< "$backups"
}

rollback_to_safety() {
    local safety_id="$1"

    print_header "TLS Supervisor - Rollback to Safety Backup"

    if [[ -z "$safety_id" ]]; then
        # Find the most recent safety backup
        local backup_dir=$(get_backup_dir)
        safety_id=$(find "$backup_dir" -maxdepth 1 -type d -name "pre_restore_*" -printf '%T+ %f\n' | sort -r | head -1 | cut -d' ' -f2)

        if [[ -z "$safety_id" ]]; then
            print_error "No safety backups found"
            exit 1
        fi
    fi

    print_info "Rolling back to: $safety_id"

    local backup_path=$(validate_backup "$safety_id") || exit 1

    if ! confirm "Rollback to safety backup $safety_id?"; then
        print_info "Rollback cancelled"
        exit 0
    fi

    if restore_database "$backup_path"; then
        print_success "Rollback completed!"
        log_info "Rolled back to $safety_id"
    else
        print_error "Rollback failed"
        exit 1
    fi
}

#==============================================================================
# ENTRY POINT
#==============================================================================

main() {
    init_supervisor

    local command="${1:-help}"
    shift || true

    case "$command" in
        full)
            restore_full "$1"
            ;;
        db|database)
            restore_database_only "$1"
            ;;
        files)
            restore_files_only "$1"
            ;;
        list)
            list_restore_points
            ;;
        rollback)
            rollback_to_safety "$1"
            ;;
        help|--help|-h)
            echo "Usage: $0 <command> [backup_id]"
            echo ""
            echo "Commands:"
            echo "  full [backup_id]     Full restore (database + files)"
            echo "  db [backup_id]       Restore database only"
            echo "  files [backup_id]    Restore files only"
            echo "  list                 List available restore points"
            echo "  rollback [safety_id] Rollback to a safety backup"
            echo ""
            echo "If backup_id is not specified, the latest backup will be used."
            ;;
        *)
            print_error "Unknown command: $command"
            echo "Usage: $0 [full|db|files|list|rollback] [backup_id]"
            exit 1
            ;;
    esac
}

# Run if executed directly
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
