# TLS Supervisor - WordPress Raspberry Pi Management

A comprehensive supervision, backup, and disaster recovery solution for WordPress sites running on Raspberry Pi.

## Features

- **Remote Supervision**: Monitor your Raspberry Pi and WordPress services via SSH
- **WordPress Stats**: Get real-time statistics from your WordPress site
- **Automated Backups**: Scheduled database and file backups with retention policies
- **Disaster Recovery**: Full restoration capabilities from backup to complete server rebuild
- **Hardware Independence**: Dockerized supervisor for portability
- **Infrastructure as Code**: Ansible playbooks for automated server provisioning

## Architecture

```
┌─────────────────────────────────────────────────────────────────────┐
│                         YOUR LAPTOP                                  │
│  ┌───────────────────────────────────────────────────────────────┐  │
│  │                    TLS Supervisor (Docker)                     │  │
│  │  ┌─────────┐ ┌─────────┐ ┌─────────┐ ┌─────────┐ ┌─────────┐  │  │
│  │  │ Monitor │ │  Stats  │ │ Backup  │ │ Restore │ │ Ansible │  │  │
│  │  └────┬────┘ └────┬────┘ └────┬────┘ └────┬────┘ └────┬────┘  │  │
│  └───────┼──────────┼──────────┼──────────┼──────────┼──────────┘  │
│          └──────────┴──────────┴──────────┴──────────┘              │
│                                 │ SSH                                │
└─────────────────────────────────┼────────────────────────────────────┘
                                  │
                                  ▼
┌─────────────────────────────────────────────────────────────────────┐
│                       RASPBERRY PI                                   │
│  ┌───────────────────────────────────────────────────────────────┐  │
│  │                        Docker                                  │  │
│  │  ┌─────────────────┐  ┌─────────────────┐  ┌───────────────┐  │  │
│  │  │    WordPress    │  │     MySQL/      │  │    Nginx      │  │  │
│  │  │   (PHP-FPM)     │  │    MariaDB      │  │   (reverse    │  │  │
│  │  │                 │  │                 │  │    proxy)     │  │  │
│  │  └─────────────────┘  └─────────────────┘  └───────────────┘  │  │
│  └───────────────────────────────────────────────────────────────┘  │
│                                                                      │
│  Volumes: /var/wordpress/data, /var/wordpress/db                    │
└─────────────────────────────────────────────────────────────────────┘
```

## Quick Start

### 1. Configure your environment

```bash
cp config/supervisor.conf.example config/supervisor.conf
# Edit config/supervisor.conf with your Raspberry Pi details
```

### 2. Run with Docker (recommended)

```bash
docker-compose up -d
./tls-supervisor.sh status
```

### 3. Or run directly

```bash
./tls-supervisor.sh setup    # First time setup
./tls-supervisor.sh status   # Check system status
./tls-supervisor.sh backup   # Create backup
```

## Commands

| Command | Description |
|---------|-------------|
| `./tls-supervisor.sh status` | Full system health check |
| `./tls-supervisor.sh stats` | WordPress statistics |
| `./tls-supervisor.sh backup [full\|db\|files]` | Create backup |
| `./tls-supervisor.sh restore <backup-id>` | Restore from backup |
| `./tls-supervisor.sh list-backups` | List available backups |
| `./tls-supervisor.sh provision` | Run Ansible provisioning |
| `./tls-supervisor.sh watch` | Continuous monitoring mode |

## Configuration

See [docs/configuration.md](docs/configuration.md) for detailed configuration options.

### Required Configuration

```ini
# config/supervisor.conf
[raspberry]
host=192.168.1.x
user=pi
ssh_key=~/.ssh/id_rsa
wordpress_path=/opt/wordpress

[wordpress]
db_container=wordpress_db
wp_container=wordpress_app
db_name=wordpress
db_user=wordpress

[backup]
local_path=./backups
retention_days=30
```

## Backup Strategy

### What gets backed up:
- **Full backup**: Database + WordPress files (uploads, themes, plugins)
- **Database only**: MySQL/MariaDB dump (posts, comments, users, settings)
- **Incremental**: Only changed files since last backup

### Backup storage:
- Local storage on your laptop
- Optional: Remote storage (S3, SFTP, etc.)

## Disaster Recovery

### Scenario 1: Database corruption
```bash
./tls-supervisor.sh list-backups
./tls-supervisor.sh restore <backup-id> --db-only
```

### Scenario 2: Full WordPress restore
```bash
./tls-supervisor.sh restore <backup-id> --full
```

### Scenario 3: Complete server rebuild (new Raspberry Pi)
```bash
# 1. Flash Raspberry Pi OS to SD card
# 2. Enable SSH and configure network
# 3. Run provisioning
./tls-supervisor.sh provision --fresh-install
# This will:
# - Install Docker
# - Configure firewall
# - Deploy WordPress stack
# - Restore latest backup
```

## Directory Structure

```
tlsSupervisor/
├── tls-supervisor.sh        # Main entry point
├── config/
│   ├── supervisor.conf      # Main configuration
│   └── supervisor.conf.example
├── scripts/
│   ├── lib/                 # Shared functions
│   ├── monitor.sh           # Health monitoring
│   ├── stats.sh             # WordPress statistics
│   ├── backup.sh            # Backup operations
│   └── restore.sh           # Restore operations
├── ansible/
│   ├── playbooks/           # Ansible playbooks
│   ├── roles/               # Reusable roles
│   ├── inventory/           # Host inventory
│   └── templates/           # Configuration templates
├── docker/
│   ├── Dockerfile           # Supervisor container
│   └── docker-compose.yml   # Local development
├── backups/                 # Local backup storage
└── docs/                    # Documentation
```

## Requirements

### On your laptop:
- Docker and Docker Compose (recommended)
- OR: Bash 4+, SSH client, rsync, Ansible

### On Raspberry Pi:
- Raspberry Pi OS (or similar Debian-based)
- Docker and Docker Compose
- SSH access enabled

## License

MIT
