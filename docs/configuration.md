# TLS Supervisor Configuration Guide

## Quick Start

1. Copy the example configuration:
   ```bash
   cp config/supervisor.conf.example config/supervisor.conf
   ```

2. Edit the configuration file with your settings:
   ```bash
   nano config/supervisor.conf
   ```

3. Test the connection:
   ```bash
   ./tls-supervisor.sh test-connection
   ```

## Configuration Sections

### [raspberry] - Raspberry Pi Connection

| Setting | Description | Default | Required |
|---------|-------------|---------|----------|
| `host` | IP address or hostname of your Raspberry Pi | - | Yes |
| `user` | SSH username | `pi` | Yes |
| `ssh_key` | Path to your SSH private key | `~/.ssh/id_rsa` | Yes |
| `ssh_port` | SSH port | `22` | No |
| `timeout` | Connection timeout in seconds | `10` | No |

**Example:**
```ini
[raspberry]
host=192.168.1.100
user=pi
ssh_key=~/.ssh/id_rsa
ssh_port=22
timeout=10
```

### [wordpress] - WordPress Docker Configuration

| Setting | Description | Default | Required |
|---------|-------------|---------|----------|
| `compose_path` | Path to docker-compose.yml on the Pi | `/opt/wordpress` | Yes |
| `db_container` | Name of the MySQL/MariaDB container | `wordpress_db` | Yes |
| `wp_container` | Name of the WordPress container | `wordpress_app` | Yes |
| `nginx_container` | Name of the Nginx container (optional) | - | No |
| `db_name` | WordPress database name | `wordpress` | Yes |
| `db_user` | Database username | `wordpress` | Yes |
| `site_url` | WordPress site URL for health checks | `http://localhost` | No |

**Example:**
```ini
[wordpress]
compose_path=/opt/wordpress
db_container=wordpress_db
wp_container=wordpress_app
nginx_container=wordpress_nginx
db_name=wordpress
db_user=wordpress
site_url=http://myblog.local
```

### [backup] - Backup Configuration

| Setting | Description | Default | Required |
|---------|-------------|---------|----------|
| `local_path` | Local directory for storing backups | `./backups` | No |
| `retention_days` | Days to keep old backups | `30` | No |
| `max_backups` | Maximum number of backups (0=unlimited) | `50` | No |
| `compression_level` | Gzip compression (1-9) | `6` | No |
| `include_uploads` | Include wp-content/uploads | `true` | No |
| `include_themes` | Include wp-content/themes | `true` | No |
| `include_plugins` | Include wp-content/plugins | `true` | No |
| `remote_type` | Remote backup type (s3/sftp/none) | `none` | No |

**Example:**
```ini
[backup]
local_path=./backups
retention_days=30
max_backups=50
compression_level=6
include_uploads=true
include_themes=true
include_plugins=true
```

### [monitoring] - Monitoring Configuration

| Setting | Description | Default | Required |
|---------|-------------|---------|----------|
| `check_interval` | Seconds between checks in watch mode | `60` | No |
| `notifications` | Enable desktop notifications | `true` | No |
| `disk_warning_threshold` | Disk usage warning (%) | `80` | No |
| `disk_critical_threshold` | Disk usage critical (%) | `90` | No |
| `memory_warning_threshold` | Memory usage warning (%) | `80` | No |
| `cpu_warning_threshold` | CPU load warning (1-min avg) | `2.0` | No |
| `log_file` | Log file location | `./logs/supervisor.log` | No |

### [healthcheck] - WordPress Health Checks

| Setting | Description | Default | Required |
|---------|-------------|---------|----------|
| `http_check` | Enable HTTP health check | `true` | No |
| `expected_status` | Expected HTTP status code | `200` | No |
| `health_endpoint` | Health check URL path | `/` | No |
| `http_timeout` | HTTP request timeout (seconds) | `10` | No |

### [notifications] - Alert Notifications (Optional)

| Setting | Description | Default |
|---------|-------------|---------|
| `email_enabled` | Enable email alerts | `false` |
| `email_to` | Recipient email address | - |
| `slack_enabled` | Enable Slack notifications | `false` |
| `slack_webhook_url` | Slack webhook URL | - |
| `webhook_enabled` | Enable custom webhook | `false` |
| `webhook_url` | Custom webhook URL | - |

## Environment Variables

You can override configuration with environment variables:

```bash
export CONFIG_FILE=/path/to/custom/config.conf
export LOG_FILE=/path/to/custom/logfile.log
```

## SSH Key Setup

1. Generate an SSH key (if you don't have one):
   ```bash
   ssh-keygen -t ed25519 -C "tls-supervisor"
   ```

2. Copy the key to your Raspberry Pi:
   ```bash
   ssh-copy-id -i ~/.ssh/id_ed25519.pub pi@192.168.1.100
   ```

3. Test the connection:
   ```bash
   ssh pi@192.168.1.100
   ```

## Docker Configuration

If running the supervisor in Docker, mount your config:

```bash
docker compose run -v ./config:/app/config:ro supervisor status
```

## Security Recommendations

1. **Never commit `supervisor.conf`** - It's in `.gitignore` for a reason
2. **Use SSH keys** - Never use password authentication
3. **Restrict SSH access** - Consider using `AllowUsers` in sshd_config
4. **Use Ansible Vault** - For sensitive variables in provisioning

## Troubleshooting

### Connection refused
- Ensure SSH is enabled on the Raspberry Pi
- Check firewall settings (port 22)
- Verify the IP address

### Permission denied
- Check SSH key permissions: `chmod 600 ~/.ssh/id_rsa`
- Ensure key is added: `ssh-add ~/.ssh/id_rsa`
- Verify authorized_keys on the Pi

### Docker errors
- Ensure the user is in the docker group
- Check Docker service is running: `sudo systemctl status docker`
