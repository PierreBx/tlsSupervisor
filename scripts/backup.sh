#!/bin/bash
#==============================================================================
# TLS Supervisor - Backup Script
# Creates and manages WordPress backups (database + files)
#==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

#==============================================================================
# BACKUP CONFIGURATION
#==============================================================================

get_backup_dir() {
    local backup_path=$(get_config "backup_local_path" "$PROJECT_ROOT/backups")
    # Ensure absolute path
    if [[ "$backup_path" != /* ]]; then
        backup_path="$PROJECT_ROOT/$backup_path"
    fi
    mkdir -p "$backup_path"
    echo "$backup_path"
}

get_backup_id() {
    echo "backup_$(date '+%Y%m%d_%H%M%S')"
}

#==============================================================================
# DATABASE BACKUP
#==============================================================================

backup_database() {
    local backup_id="$1"
    local backup_dir="$2"

    print_section "Database Backup"

    local db_container=$(get_config "wordpress_db_container" "wordpress_db")
    local db_name=$(get_config "wordpress_db_name" "wordpress")
    local db_user=$(get_config "wordpress_db_user" "wordpress")
    local compression=$(get_config "backup_compression_level" "6")

    local dump_file="${backup_dir}/${backup_id}_database.sql"
    local compressed_file="${dump_file}.gz"

    print_info "Dumping database: $db_name"

    # Create dump on remote
    local remote_dump="/tmp/${backup_id}_database.sql"

    # Use mysqldump with appropriate options
    local dump_cmd="docker exec $db_container mysqldump \
        --user=$db_user \
        --single-transaction \
        --routines \
        --triggers \
        --add-drop-table \
        --complete-insert \
        $db_name"

    if ssh_exec "$dump_cmd > $remote_dump 2>/dev/null"; then
        print_success "Database dump created on remote"

        # Compress on remote
        print_info "Compressing dump..."
        ssh_exec "gzip -$compression -f $remote_dump"

        # Transfer to local
        print_info "Transferring to local..."
        ssh_get "${remote_dump}.gz" "$compressed_file"

        # Cleanup remote
        ssh_exec "rm -f ${remote_dump}.gz"

        # Verify
        local size=$(stat -f%z "$compressed_file" 2>/dev/null || stat -c%s "$compressed_file" 2>/dev/null)
        print_success "Database backup complete: $(human_size $size)"

        echo "$compressed_file"
        return 0
    else
        print_error "Failed to create database dump"
        log_error "Database backup failed for $backup_id"
        return 1
    fi
}

#==============================================================================
# FILES BACKUP
#==============================================================================

backup_uploads() {
    local backup_id="$1"
    local backup_dir="$2"

    if [[ $(get_config "backup_include_uploads" "true") != "true" ]]; then
        print_info "Uploads backup disabled, skipping"
        return 0
    fi

    print_section "Uploads Backup"

    local wp_container=$(get_config "wordpress_wp_container" "wordpress_app")
    local archive_file="${backup_dir}/${backup_id}_uploads.tar.gz"
    local compression=$(get_config "backup_compression_level" "6")

    print_info "Creating uploads archive..."

    # Create tarball on remote inside the container
    local remote_archive="/tmp/${backup_id}_uploads.tar.gz"

    local tar_cmd="docker exec $wp_container tar -czf - -C /var/www/html/wp-content uploads 2>/dev/null"

    if ssh_exec "$tar_cmd" > "$archive_file"; then
        local size=$(stat -f%z "$archive_file" 2>/dev/null || stat -c%s "$archive_file" 2>/dev/null)
        if [[ $size -gt 0 ]]; then
            print_success "Uploads backup complete: $(human_size $size)"
            echo "$archive_file"
            return 0
        fi
    fi

    print_error "Failed to backup uploads"
    rm -f "$archive_file"
    return 1
}

backup_themes() {
    local backup_id="$1"
    local backup_dir="$2"

    if [[ $(get_config "backup_include_themes" "true") != "true" ]]; then
        print_info "Themes backup disabled, skipping"
        return 0
    fi

    print_section "Themes Backup"

    local wp_container=$(get_config "wordpress_wp_container" "wordpress_app")
    local archive_file="${backup_dir}/${backup_id}_themes.tar.gz"

    print_info "Creating themes archive..."

    local tar_cmd="docker exec $wp_container tar -czf - -C /var/www/html/wp-content themes 2>/dev/null"

    if ssh_exec "$tar_cmd" > "$archive_file"; then
        local size=$(stat -f%z "$archive_file" 2>/dev/null || stat -c%s "$archive_file" 2>/dev/null)
        if [[ $size -gt 0 ]]; then
            print_success "Themes backup complete: $(human_size $size)"
            echo "$archive_file"
            return 0
        fi
    fi

    print_error "Failed to backup themes"
    rm -f "$archive_file"
    return 1
}

backup_plugins() {
    local backup_id="$1"
    local backup_dir="$2"

    if [[ $(get_config "backup_include_plugins" "true") != "true" ]]; then
        print_info "Plugins backup disabled, skipping"
        return 0
    fi

    print_section "Plugins Backup"

    local wp_container=$(get_config "wordpress_wp_container" "wordpress_app")
    local archive_file="${backup_dir}/${backup_id}_plugins.tar.gz"

    print_info "Creating plugins archive..."

    local tar_cmd="docker exec $wp_container tar -czf - -C /var/www/html/wp-content plugins 2>/dev/null"

    if ssh_exec "$tar_cmd" > "$archive_file"; then
        local size=$(stat -f%z "$archive_file" 2>/dev/null || stat -c%s "$archive_file" 2>/dev/null)
        if [[ $size -gt 0 ]]; then
            print_success "Plugins backup complete: $(human_size $size)"
            echo "$archive_file"
            return 0
        fi
    fi

    print_error "Failed to backup plugins"
    rm -f "$archive_file"
    return 1
}

backup_wp_config() {
    local backup_id="$1"
    local backup_dir="$2"

    print_section "Configuration Backup"

    local wp_container=$(get_config "wordpress_wp_container" "wordpress_app")
    local config_file="${backup_dir}/${backup_id}_wp-config.php"

    print_info "Backing up wp-config.php..."

    if docker_exec "$wp_container" "cat /var/www/html/wp-config.php" > "$config_file" 2>/dev/null; then
        print_success "Configuration backup complete"
        echo "$config_file"
        return 0
    else
        print_error "Failed to backup wp-config.php"
        return 1
    fi
}

#==============================================================================
# BACKUP MANIFEST
#==============================================================================

create_manifest() {
    local backup_id="$1"
    local backup_dir="$2"
    shift 2
    local files=("$@")

    local manifest_file="${backup_dir}/${backup_id}_manifest.json"

    local total_size=0
    local files_json=""

    for file in "${files[@]}"; do
        if [[ -f "$file" ]]; then
            local size=$(stat -f%z "$file" 2>/dev/null || stat -c%s "$file" 2>/dev/null)
            local checksum=$(sha256sum "$file" 2>/dev/null | cut -d' ' -f1 || shasum -a 256 "$file" | cut -d' ' -f1)
            local basename=$(basename "$file")
            total_size=$((total_size + size))

            if [[ -n "$files_json" ]]; then
                files_json+=","
            fi
            files_json+="
    {
      \"name\": \"$basename\",
      \"size\": $size,
      \"checksum\": \"$checksum\"
    }"
        fi
    done

    cat > "$manifest_file" <<EOF
{
  "backup_id": "$backup_id",
  "created_at": "$(date -Iseconds)",
  "host": "$(get_config "raspberry_host")",
  "wordpress": {
    "db_name": "$(get_config "wordpress_db_name")",
    "compose_path": "$(get_config "wordpress_compose_path")"
  },
  "total_size": $total_size,
  "files": [$files_json
  ]
}
EOF

    print_success "Manifest created: $manifest_file"
    echo "$manifest_file"
}

#==============================================================================
# BACKUP TYPES
#==============================================================================

backup_full() {
    print_header "TLS Supervisor - Full Backup"

    local backup_id=$(get_backup_id)
    local backup_dir=$(get_backup_dir)
    local backup_subdir="${backup_dir}/${backup_id}"

    mkdir -p "$backup_subdir"

    print_info "Backup ID: $backup_id"
    print_info "Backup location: $backup_subdir"

    # Check connection first
    if ! ssh_check; then
        print_error "Cannot connect to Raspberry Pi"
        return 1
    fi

    local files=()

    # Database backup
    local db_file=$(backup_database "$backup_id" "$backup_subdir")
    if [[ -n "$db_file" ]]; then
        files+=("$db_file")
    fi

    # Config backup
    local config_file=$(backup_wp_config "$backup_id" "$backup_subdir")
    if [[ -n "$config_file" ]]; then
        files+=("$config_file")
    fi

    # Uploads backup
    local uploads_file=$(backup_uploads "$backup_id" "$backup_subdir")
    if [[ -n "$uploads_file" ]]; then
        files+=("$uploads_file")
    fi

    # Themes backup
    local themes_file=$(backup_themes "$backup_id" "$backup_subdir")
    if [[ -n "$themes_file" ]]; then
        files+=("$themes_file")
    fi

    # Plugins backup
    local plugins_file=$(backup_plugins "$backup_id" "$backup_subdir")
    if [[ -n "$plugins_file" ]]; then
        files+=("$plugins_file")
    fi

    # Create manifest
    create_manifest "$backup_id" "$backup_subdir" "${files[@]}"

    # Summary
    print_section "Backup Summary"
    local total_size=$(du -sh "$backup_subdir" 2>/dev/null | cut -f1)
    print_success "Full backup complete!"
    echo "  Backup ID: $backup_id"
    echo "  Location:  $backup_subdir"
    echo "  Total size: $total_size"
    echo "  Files: ${#files[@]}"

    log_info "Full backup completed: $backup_id (${#files[@]} files, $total_size)"

    # Cleanup old backups
    cleanup_old_backups

    echo "$backup_id"
}

backup_database_only() {
    print_header "TLS Supervisor - Database Backup"

    local backup_id=$(get_backup_id)
    local backup_dir=$(get_backup_dir)
    local backup_subdir="${backup_dir}/${backup_id}"

    mkdir -p "$backup_subdir"

    print_info "Backup ID: $backup_id"

    if ! ssh_check; then
        print_error "Cannot connect to Raspberry Pi"
        return 1
    fi

    local db_file=$(backup_database "$backup_id" "$backup_subdir")

    if [[ -n "$db_file" ]]; then
        create_manifest "$backup_id" "$backup_subdir" "$db_file"

        print_section "Backup Summary"
        print_success "Database backup complete!"
        echo "  Backup ID: $backup_id"
        echo "  Location:  $backup_subdir"

        log_info "Database backup completed: $backup_id"
        cleanup_old_backups

        echo "$backup_id"
    else
        rm -rf "$backup_subdir"
        return 1
    fi
}

backup_files_only() {
    print_header "TLS Supervisor - Files Backup"

    local backup_id=$(get_backup_id)
    local backup_dir=$(get_backup_dir)
    local backup_subdir="${backup_dir}/${backup_id}"

    mkdir -p "$backup_subdir"

    print_info "Backup ID: $backup_id"

    if ! ssh_check; then
        print_error "Cannot connect to Raspberry Pi"
        return 1
    fi

    local files=()

    local uploads_file=$(backup_uploads "$backup_id" "$backup_subdir")
    [[ -n "$uploads_file" ]] && files+=("$uploads_file")

    local themes_file=$(backup_themes "$backup_id" "$backup_subdir")
    [[ -n "$themes_file" ]] && files+=("$themes_file")

    local plugins_file=$(backup_plugins "$backup_id" "$backup_subdir")
    [[ -n "$plugins_file" ]] && files+=("$plugins_file")

    local config_file=$(backup_wp_config "$backup_id" "$backup_subdir")
    [[ -n "$config_file" ]] && files+=("$config_file")

    if [[ ${#files[@]} -gt 0 ]]; then
        create_manifest "$backup_id" "$backup_subdir" "${files[@]}"

        print_section "Backup Summary"
        local total_size=$(du -sh "$backup_subdir" 2>/dev/null | cut -f1)
        print_success "Files backup complete!"
        echo "  Backup ID: $backup_id"
        echo "  Location:  $backup_subdir"
        echo "  Total size: $total_size"

        log_info "Files backup completed: $backup_id"
        cleanup_old_backups

        echo "$backup_id"
    else
        print_error "No files were backed up"
        rm -rf "$backup_subdir"
        return 1
    fi
}

#==============================================================================
# BACKUP MANAGEMENT
#==============================================================================

list_backups() {
    print_header "TLS Supervisor - Available Backups"

    local backup_dir=$(get_backup_dir)

    if [[ ! -d "$backup_dir" ]]; then
        print_info "No backups found"
        return 0
    fi

    local backups=$(find "$backup_dir" -maxdepth 1 -type d -name "backup_*" | sort -r)

    if [[ -z "$backups" ]]; then
        print_info "No backups found"
        return 0
    fi

    printf "%-25s %-12s %-20s %s\n" "BACKUP ID" "SIZE" "DATE" "FILES"
    echo "────────────────────────────────────────────────────────────────────────"

    while read -r backup_path; do
        local backup_id=$(basename "$backup_path")
        local size=$(du -sh "$backup_path" 2>/dev/null | cut -f1)
        local date=$(echo "$backup_id" | grep -oP '\d{8}_\d{6}' | sed 's/_/ /' | sed 's/\(....\)\(..\)\(..\) \(..\)\(..\)\(..\)/\1-\2-\3 \4:\5:\6/')

        # Count files
        local file_count=$(find "$backup_path" -type f ! -name "*manifest*" | wc -l)

        # Check what's included
        local includes=""
        [[ -f "$backup_path"/*_database.sql.gz ]] && includes+="db "
        [[ -f "$backup_path"/*_uploads.tar.gz ]] && includes+="uploads "
        [[ -f "$backup_path"/*_themes.tar.gz ]] && includes+="themes "
        [[ -f "$backup_path"/*_plugins.tar.gz ]] && includes+="plugins "

        printf "%-25s %-12s %-20s %s\n" "$backup_id" "$size" "$date" "${includes:-none}"
    done <<< "$backups"

    echo ""
    local total_size=$(du -sh "$backup_dir" 2>/dev/null | cut -f1)
    print_info "Total backup size: $total_size"
}

cleanup_old_backups() {
    local backup_dir=$(get_backup_dir)
    local retention_days=$(get_config "backup_retention_days" "30")
    local max_backups=$(get_config "backup_max_backups" "50")

    print_section "Backup Cleanup"

    # Remove backups older than retention period
    local old_backups=$(find "$backup_dir" -maxdepth 1 -type d -name "backup_*" -mtime "+$retention_days" 2>/dev/null)
    local deleted=0

    if [[ -n "$old_backups" ]]; then
        while read -r old_backup; do
            local backup_id=$(basename "$old_backup")
            print_info "Removing old backup: $backup_id"
            rm -rf "$old_backup"
            ((deleted++))
        done <<< "$old_backups"
    fi

    # Remove excess backups if max_backups is set
    if [[ $max_backups -gt 0 ]]; then
        local backup_count=$(find "$backup_dir" -maxdepth 1 -type d -name "backup_*" | wc -l)
        if [[ $backup_count -gt $max_backups ]]; then
            local excess=$((backup_count - max_backups))
            local old_excess=$(find "$backup_dir" -maxdepth 1 -type d -name "backup_*" -printf '%T+ %p\n' | sort | head -n "$excess" | cut -d' ' -f2-)

            while read -r old_backup; do
                local backup_id=$(basename "$old_backup")
                print_info "Removing excess backup: $backup_id"
                rm -rf "$old_backup"
                ((deleted++))
            done <<< "$old_excess"
        fi
    fi

    if [[ $deleted -gt 0 ]]; then
        print_success "Removed $deleted old backup(s)"
        log_info "Backup cleanup: removed $deleted old backups"
    else
        print_info "No old backups to clean up"
    fi
}

verify_backup() {
    local backup_id="$1"
    local backup_dir=$(get_backup_dir)
    local backup_path="${backup_dir}/${backup_id}"

    print_header "TLS Supervisor - Verify Backup"

    if [[ ! -d "$backup_path" ]]; then
        print_error "Backup not found: $backup_id"
        return 1
    fi

    local manifest="${backup_path}/${backup_id}_manifest.json"

    if [[ ! -f "$manifest" ]]; then
        print_warning "Manifest not found, performing basic verification"

        # Basic file check
        local files=$(find "$backup_path" -type f)
        local valid=0
        local invalid=0

        while read -r file; do
            local size=$(stat -f%z "$file" 2>/dev/null || stat -c%s "$file" 2>/dev/null)
            if [[ $size -gt 0 ]]; then
                ((valid++))
                print_status "ok" "$(basename "$file"): $(human_size $size)"
            else
                ((invalid++))
                print_status "error" "$(basename "$file"): Empty or corrupt"
            fi
        done <<< "$files"

        if [[ $invalid -eq 0 ]]; then
            print_success "Basic verification passed ($valid files)"
        else
            print_error "Verification failed ($invalid invalid files)"
            return 1
        fi
    else
        print_info "Verifying against manifest..."

        # Parse manifest and verify checksums
        # This is a simplified check - full implementation would parse JSON properly
        if command -v jq &>/dev/null; then
            local files=$(jq -r '.files[] | "\(.name) \(.checksum)"' "$manifest")
            local valid=0
            local invalid=0

            while read -r filename expected_checksum; do
                local filepath="${backup_path}/${filename}"
                if [[ -f "$filepath" ]]; then
                    local actual_checksum=$(sha256sum "$filepath" 2>/dev/null | cut -d' ' -f1 || shasum -a 256 "$filepath" | cut -d' ' -f1)
                    if [[ "$actual_checksum" == "$expected_checksum" ]]; then
                        ((valid++))
                        print_status "ok" "$filename: Checksum valid"
                    else
                        ((invalid++))
                        print_status "error" "$filename: Checksum mismatch"
                    fi
                else
                    ((invalid++))
                    print_status "error" "$filename: File missing"
                fi
            done <<< "$files"

            if [[ $invalid -eq 0 ]]; then
                print_success "Verification passed ($valid files)"
            else
                print_error "Verification failed ($invalid invalid files)"
                return 1
            fi
        else
            print_warning "jq not installed, skipping checksum verification"
        fi
    fi
}

delete_backup() {
    local backup_id="$1"
    local backup_dir=$(get_backup_dir)
    local backup_path="${backup_dir}/${backup_id}"

    if [[ ! -d "$backup_path" ]]; then
        print_error "Backup not found: $backup_id"
        return 1
    fi

    if confirm "Delete backup $backup_id?"; then
        rm -rf "$backup_path"
        print_success "Backup deleted: $backup_id"
        log_info "Backup deleted: $backup_id"
    else
        print_info "Deletion cancelled"
    fi
}

#==============================================================================
# ENTRY POINT
#==============================================================================

main() {
    init_supervisor

    local command="${1:-full}"
    shift || true

    case "$command" in
        full)
            backup_full
            ;;
        db|database)
            backup_database_only
            ;;
        files)
            backup_files_only
            ;;
        list)
            list_backups
            ;;
        verify)
            local backup_id="${1:-}"
            if [[ -z "$backup_id" ]]; then
                print_error "Usage: $0 verify <backup_id>"
                exit 1
            fi
            verify_backup "$backup_id"
            ;;
        delete)
            local backup_id="${1:-}"
            if [[ -z "$backup_id" ]]; then
                print_error "Usage: $0 delete <backup_id>"
                exit 1
            fi
            delete_backup "$backup_id"
            ;;
        cleanup)
            cleanup_old_backups
            ;;
        *)
            print_error "Unknown command: $command"
            echo "Usage: $0 [full|db|files|list|verify|delete|cleanup]"
            exit 1
            ;;
    esac
}

# Run if executed directly
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
