#!/bin/bash
#==============================================================================
# TLS Supervisor - WordPress Statistics Script
# Retrieves and displays WordPress site statistics
#==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

#==============================================================================
# DATABASE QUERY HELPERS
#==============================================================================

# Execute MySQL query in the database container
mysql_query() {
    local query="$1"
    local db_container=$(get_config "wordpress_db_container" "wordpress_db")
    local db_name=$(get_config "wordpress_db_name" "wordpress")
    local db_user=$(get_config "wordpress_db_user" "wordpress")

    docker_exec "$db_container" "mysql -u$db_user -N -e \"$query\" $db_name" 2>/dev/null
}

# Get WordPress table prefix
get_table_prefix() {
    local wp_container=$(get_config "wordpress_wp_container" "wordpress_app")
    local compose_path=$(get_config "wordpress_compose_path" "/opt/wordpress")

    # Try to get from wp-config.php
    local prefix=$(ssh_exec "docker exec $wp_container grep '\$table_prefix' /var/www/html/wp-config.php 2>/dev/null | grep -oP \"'[^']+\" | tr -d \"'\"" 2>/dev/null)

    echo "${prefix:-wp_}"
}

#==============================================================================
# CONTENT STATISTICS
#==============================================================================

get_content_stats() {
    print_section "Content Statistics"

    local prefix=$(get_table_prefix)

    # Posts count by status
    local posts_published=$(mysql_query "SELECT COUNT(*) FROM ${prefix}posts WHERE post_type='post' AND post_status='publish'")
    local posts_draft=$(mysql_query "SELECT COUNT(*) FROM ${prefix}posts WHERE post_type='post' AND post_status='draft'")
    local posts_pending=$(mysql_query "SELECT COUNT(*) FROM ${prefix}posts WHERE post_type='post' AND post_status='pending'")
    local posts_private=$(mysql_query "SELECT COUNT(*) FROM ${prefix}posts WHERE post_type='post' AND post_status='private'")

    echo "  Posts:"
    echo "    Published:  ${posts_published:-0}"
    echo "    Draft:      ${posts_draft:-0}"
    echo "    Pending:    ${posts_pending:-0}"
    echo "    Private:    ${posts_private:-0}"

    # Pages
    local pages_published=$(mysql_query "SELECT COUNT(*) FROM ${prefix}posts WHERE post_type='page' AND post_status='publish'")
    local pages_draft=$(mysql_query "SELECT COUNT(*) FROM ${prefix}posts WHERE post_type='page' AND post_status='draft'")

    echo ""
    echo "  Pages:"
    echo "    Published:  ${pages_published:-0}"
    echo "    Draft:      ${pages_draft:-0}"

    # Media
    local media_count=$(mysql_query "SELECT COUNT(*) FROM ${prefix}posts WHERE post_type='attachment'")
    echo ""
    echo "  Media files: ${media_count:-0}"

    # Custom post types
    local custom_types=$(mysql_query "SELECT DISTINCT post_type, COUNT(*) as count FROM ${prefix}posts WHERE post_type NOT IN ('post', 'page', 'attachment', 'revision', 'nav_menu_item', 'custom_css', 'customize_changeset', 'oembed_cache', 'wp_global_styles', 'wp_navigation', 'wp_template', 'wp_template_part') GROUP BY post_type")

    if [[ -n "$custom_types" ]]; then
        echo ""
        echo "  Custom post types:"
        echo "$custom_types" | while read -r type count; do
            echo "    $type: $count"
        done
    fi
}

get_comments_stats() {
    print_section "Comments Statistics"

    local prefix=$(get_table_prefix)

    local comments_approved=$(mysql_query "SELECT COUNT(*) FROM ${prefix}comments WHERE comment_approved='1'")
    local comments_pending=$(mysql_query "SELECT COUNT(*) FROM ${prefix}comments WHERE comment_approved='0'")
    local comments_spam=$(mysql_query "SELECT COUNT(*) FROM ${prefix}comments WHERE comment_approved='spam'")
    local comments_trash=$(mysql_query "SELECT COUNT(*) FROM ${prefix}comments WHERE comment_approved='trash'")

    echo "  Approved:  ${comments_approved:-0}"
    echo "  Pending:   ${comments_pending:-0}"
    echo "  Spam:      ${comments_spam:-0}"
    echo "  Trash:     ${comments_trash:-0}"

    # Recent comments
    local recent_comments=$(mysql_query "SELECT comment_author, LEFT(comment_content, 50), comment_date FROM ${prefix}comments WHERE comment_approved='1' ORDER BY comment_date DESC LIMIT 5")

    if [[ -n "$recent_comments" ]]; then
        echo ""
        echo "  Recent comments:"
        echo "$recent_comments" | while IFS=$'\t' read -r author content date; do
            echo "    [$date] $author: ${content:0:40}..."
        done
    fi
}

get_users_stats() {
    print_section "Users Statistics"

    local prefix=$(get_table_prefix)

    local total_users=$(mysql_query "SELECT COUNT(*) FROM ${prefix}users")
    echo "  Total users: ${total_users:-0}"

    # Users by role (approximate - roles are serialized in usermeta)
    local admins=$(mysql_query "SELECT COUNT(*) FROM ${prefix}usermeta WHERE meta_key='${prefix}capabilities' AND meta_value LIKE '%administrator%'")
    local editors=$(mysql_query "SELECT COUNT(*) FROM ${prefix}usermeta WHERE meta_key='${prefix}capabilities' AND meta_value LIKE '%editor%'")
    local authors=$(mysql_query "SELECT COUNT(*) FROM ${prefix}usermeta WHERE meta_key='${prefix}capabilities' AND meta_value LIKE '%author%'")
    local subscribers=$(mysql_query "SELECT COUNT(*) FROM ${prefix}usermeta WHERE meta_key='${prefix}capabilities' AND meta_value LIKE '%subscriber%'")

    echo ""
    echo "  By role:"
    echo "    Administrators: ${admins:-0}"
    echo "    Editors:        ${editors:-0}"
    echo "    Authors:        ${authors:-0}"
    echo "    Subscribers:    ${subscribers:-0}"

    # Recent registrations
    local recent_users=$(mysql_query "SELECT user_login, user_email, user_registered FROM ${prefix}users ORDER BY user_registered DESC LIMIT 5")

    if [[ -n "$recent_users" ]]; then
        echo ""
        echo "  Recent registrations:"
        echo "$recent_users" | while IFS=$'\t' read -r login email date; do
            echo "    [$date] $login ($email)"
        done
    fi
}

get_taxonomy_stats() {
    print_section "Categories & Tags"

    local prefix=$(get_table_prefix)

    # Categories
    local categories=$(mysql_query "SELECT COUNT(*) FROM ${prefix}term_taxonomy WHERE taxonomy='category'")
    echo "  Categories: ${categories:-0}"

    # Tags
    local tags=$(mysql_query "SELECT COUNT(*) FROM ${prefix}term_taxonomy WHERE taxonomy='post_tag'")
    echo "  Tags: ${tags:-0}"

    # Top categories by post count
    local top_categories=$(mysql_query "
        SELECT t.name, tt.count
        FROM ${prefix}terms t
        JOIN ${prefix}term_taxonomy tt ON t.term_id = tt.term_id
        WHERE tt.taxonomy = 'category' AND tt.count > 0
        ORDER BY tt.count DESC
        LIMIT 5
    ")

    if [[ -n "$top_categories" ]]; then
        echo ""
        echo "  Top categories:"
        echo "$top_categories" | while IFS=$'\t' read -r name count; do
            echo "    $name: $count posts"
        done
    fi

    # Top tags
    local top_tags=$(mysql_query "
        SELECT t.name, tt.count
        FROM ${prefix}terms t
        JOIN ${prefix}term_taxonomy tt ON t.term_id = tt.term_id
        WHERE tt.taxonomy = 'post_tag' AND tt.count > 0
        ORDER BY tt.count DESC
        LIMIT 5
    ")

    if [[ -n "$top_tags" ]]; then
        echo ""
        echo "  Top tags:"
        echo "$top_tags" | while IFS=$'\t' read -r name count; do
            echo "    $name: $count posts"
        done
    fi
}

#==============================================================================
# DATABASE STATISTICS
#==============================================================================

get_database_stats() {
    print_section "Database Statistics"

    local db_container=$(get_config "wordpress_db_container" "wordpress_db")
    local db_name=$(get_config "wordpress_db_name" "wordpress")
    local prefix=$(get_table_prefix)

    # Database size
    local db_size=$(mysql_query "
        SELECT ROUND(SUM(data_length + index_length) / 1024 / 1024, 2)
        FROM information_schema.tables
        WHERE table_schema = '$db_name'
    ")
    echo "  Database size: ${db_size:-0} MB"

    # Table count
    local table_count=$(mysql_query "
        SELECT COUNT(*)
        FROM information_schema.tables
        WHERE table_schema = '$db_name'
    ")
    echo "  Tables: ${table_count:-0}"

    # Largest tables
    local largest_tables=$(mysql_query "
        SELECT table_name, ROUND((data_length + index_length) / 1024 / 1024, 2) as size_mb
        FROM information_schema.tables
        WHERE table_schema = '$db_name'
        ORDER BY (data_length + index_length) DESC
        LIMIT 5
    ")

    if [[ -n "$largest_tables" ]]; then
        echo ""
        echo "  Largest tables:"
        echo "$largest_tables" | while IFS=$'\t' read -r table size; do
            echo "    $table: ${size} MB"
        done
    fi

    # Post revisions (can bloat database)
    local revisions=$(mysql_query "SELECT COUNT(*) FROM ${prefix}posts WHERE post_type='revision'")
    if [[ "${revisions:-0}" -gt 1000 ]]; then
        print_warning "  Post revisions: ${revisions} (consider cleaning up)"
    else
        echo "  Post revisions: ${revisions:-0}"
    fi

    # Transients (temporary cached data)
    local transients=$(mysql_query "SELECT COUNT(*) FROM ${prefix}options WHERE option_name LIKE '_transient%'")
    echo "  Transients: ${transients:-0}"
}

#==============================================================================
# WORDPRESS CONFIGURATION
#==============================================================================

get_wordpress_info() {
    print_section "WordPress Information"

    local wp_container=$(get_config "wordpress_wp_container" "wordpress_app")
    local prefix=$(get_table_prefix)

    # WordPress version (from database)
    local wp_version=$(mysql_query "SELECT option_value FROM ${prefix}options WHERE option_name='db_version'")
    echo "  Database version: ${wp_version:-unknown}"

    # Site info from options
    local site_name=$(mysql_query "SELECT option_value FROM ${prefix}options WHERE option_name='blogname'")
    local site_url=$(mysql_query "SELECT option_value FROM ${prefix}options WHERE option_name='siteurl'")
    local home_url=$(mysql_query "SELECT option_value FROM ${prefix}options WHERE option_name='home'")

    echo "  Site name: ${site_name:-unknown}"
    echo "  Site URL: ${site_url:-unknown}"
    echo "  Home URL: ${home_url:-unknown}"

    # Active theme
    local active_theme=$(mysql_query "SELECT option_value FROM ${prefix}options WHERE option_name='template'")
    echo "  Active theme: ${active_theme:-unknown}"

    # Active plugins (serialized, so just count)
    local active_plugins=$(mysql_query "SELECT option_value FROM ${prefix}options WHERE option_name='active_plugins'" | grep -o '"[^"]*"' | wc -l)
    echo "  Active plugins: ${active_plugins:-0}"

    # Timezone
    local timezone=$(mysql_query "SELECT option_value FROM ${prefix}options WHERE option_name='timezone_string'")
    echo "  Timezone: ${timezone:-default}"
}

get_disk_usage() {
    print_section "Disk Usage (WordPress)"

    local compose_path=$(get_config "wordpress_compose_path" "/opt/wordpress")

    # WordPress files size
    local wp_size=$(ssh_exec "du -sh $compose_path 2>/dev/null | cut -f1")
    echo "  WordPress directory: ${wp_size:-unknown}"

    # Uploads size
    local uploads_size=$(ssh_exec "docker exec $(get_config "wordpress_wp_container") du -sh /var/www/html/wp-content/uploads 2>/dev/null | cut -f1")
    echo "  Uploads: ${uploads_size:-unknown}"

    # Plugins size
    local plugins_size=$(ssh_exec "docker exec $(get_config "wordpress_wp_container") du -sh /var/www/html/wp-content/plugins 2>/dev/null | cut -f1")
    echo "  Plugins: ${plugins_size:-unknown}"

    # Themes size
    local themes_size=$(ssh_exec "docker exec $(get_config "wordpress_wp_container") du -sh /var/www/html/wp-content/themes 2>/dev/null | cut -f1")
    echo "  Themes: ${themes_size:-unknown}"

    # Docker volumes
    local volumes_info=$(ssh_exec "docker system df -v 2>/dev/null | grep -A50 'VOLUME NAME' | head -10")
    if [[ -n "$volumes_info" ]]; then
        echo ""
        echo "  Docker volumes:"
        echo "$volumes_info" | tail -n +2 | while read -r line; do
            echo "    $line"
        done
    fi
}

#==============================================================================
# ACTIVITY STATISTICS
#==============================================================================

get_activity_stats() {
    print_section "Recent Activity"

    local prefix=$(get_table_prefix)

    # Posts published in last 30 days
    local recent_posts=$(mysql_query "
        SELECT COUNT(*) FROM ${prefix}posts
        WHERE post_type='post' AND post_status='publish'
        AND post_date > DATE_SUB(NOW(), INTERVAL 30 DAY)
    ")
    echo "  Posts (last 30 days): ${recent_posts:-0}"

    # Comments in last 30 days
    local recent_comments=$(mysql_query "
        SELECT COUNT(*) FROM ${prefix}comments
        WHERE comment_approved='1'
        AND comment_date > DATE_SUB(NOW(), INTERVAL 30 DAY)
    ")
    echo "  Comments (last 30 days): ${recent_comments:-0}"

    # Last post date
    local last_post=$(mysql_query "
        SELECT post_date FROM ${prefix}posts
        WHERE post_type='post' AND post_status='publish'
        ORDER BY post_date DESC LIMIT 1
    ")
    echo "  Last post: ${last_post:-never}"

    # Last comment date
    local last_comment=$(mysql_query "
        SELECT comment_date FROM ${prefix}comments
        WHERE comment_approved='1'
        ORDER BY comment_date DESC LIMIT 1
    ")
    echo "  Last comment: ${last_comment:-never}"

    # Most active authors (last 30 days)
    local active_authors=$(mysql_query "
        SELECT u.user_login, COUNT(*) as post_count
        FROM ${prefix}posts p
        JOIN ${prefix}users u ON p.post_author = u.ID
        WHERE p.post_type='post' AND p.post_status='publish'
        AND p.post_date > DATE_SUB(NOW(), INTERVAL 30 DAY)
        GROUP BY p.post_author
        ORDER BY post_count DESC
        LIMIT 5
    ")

    if [[ -n "$active_authors" ]]; then
        echo ""
        echo "  Most active authors (30 days):"
        echo "$active_authors" | while IFS=$'\t' read -r author count; do
            echo "    $author: $count posts"
        done
    fi
}

#==============================================================================
# OUTPUT FORMATS
#==============================================================================

output_json() {
    local prefix=$(get_table_prefix)

    # Collect all stats into JSON
    cat <<EOF
{
  "timestamp": "$(date -Iseconds)",
  "content": {
    "posts_published": $(mysql_query "SELECT COUNT(*) FROM ${prefix}posts WHERE post_type='post' AND post_status='publish'" || echo 0),
    "posts_draft": $(mysql_query "SELECT COUNT(*) FROM ${prefix}posts WHERE post_type='post' AND post_status='draft'" || echo 0),
    "pages_published": $(mysql_query "SELECT COUNT(*) FROM ${prefix}posts WHERE post_type='page' AND post_status='publish'" || echo 0),
    "media": $(mysql_query "SELECT COUNT(*) FROM ${prefix}posts WHERE post_type='attachment'" || echo 0)
  },
  "comments": {
    "approved": $(mysql_query "SELECT COUNT(*) FROM ${prefix}comments WHERE comment_approved='1'" || echo 0),
    "pending": $(mysql_query "SELECT COUNT(*) FROM ${prefix}comments WHERE comment_approved='0'" || echo 0),
    "spam": $(mysql_query "SELECT COUNT(*) FROM ${prefix}comments WHERE comment_approved='spam'" || echo 0)
  },
  "users": {
    "total": $(mysql_query "SELECT COUNT(*) FROM ${prefix}users" || echo 0)
  },
  "taxonomy": {
    "categories": $(mysql_query "SELECT COUNT(*) FROM ${prefix}term_taxonomy WHERE taxonomy='category'" || echo 0),
    "tags": $(mysql_query "SELECT COUNT(*) FROM ${prefix}term_taxonomy WHERE taxonomy='post_tag'" || echo 0)
  }
}
EOF
}

#==============================================================================
# MAIN FUNCTIONS
#==============================================================================

show_all_stats() {
    print_header "TLS Supervisor - WordPress Statistics"

    if ! ssh_check; then
        print_error "Cannot connect to Raspberry Pi"
        return 1
    fi

    get_wordpress_info
    get_content_stats
    get_comments_stats
    get_users_stats
    get_taxonomy_stats
    get_activity_stats
    get_database_stats
    get_disk_usage

    echo ""
    print_info "Statistics retrieved at $(date '+%Y-%m-%d %H:%M:%S')"
}

show_summary() {
    print_header "TLS Supervisor - Quick Summary"

    if ! ssh_check; then
        print_error "Cannot connect to Raspberry Pi"
        return 1
    fi

    local prefix=$(get_table_prefix)

    local posts=$(mysql_query "SELECT COUNT(*) FROM ${prefix}posts WHERE post_type='post' AND post_status='publish'")
    local pages=$(mysql_query "SELECT COUNT(*) FROM ${prefix}posts WHERE post_type='page' AND post_status='publish'")
    local comments=$(mysql_query "SELECT COUNT(*) FROM ${prefix}comments WHERE comment_approved='1'")
    local users=$(mysql_query "SELECT COUNT(*) FROM ${prefix}users")

    echo "  Published posts:    ${posts:-0}"
    echo "  Published pages:    ${pages:-0}"
    echo "  Approved comments:  ${comments:-0}"
    echo "  Users:              ${users:-0}"
}

#==============================================================================
# ENTRY POINT
#==============================================================================

main() {
    init_supervisor

    local mode="${1:-all}"

    case "$mode" in
        all)
            show_all_stats
            ;;
        summary|quick)
            show_summary
            ;;
        content)
            print_header "Content Statistics"
            ssh_check && get_content_stats
            ;;
        comments)
            print_header "Comments Statistics"
            ssh_check && get_comments_stats
            ;;
        users)
            print_header "Users Statistics"
            ssh_check && get_users_stats
            ;;
        database|db)
            print_header "Database Statistics"
            ssh_check && get_database_stats
            ;;
        json)
            ssh_check && output_json
            ;;
        *)
            print_error "Unknown mode: $mode"
            echo "Usage: $0 [all|summary|content|comments|users|database|json]"
            exit 1
            ;;
    esac
}

# Run if executed directly
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
