# TLS Supervisor - Disaster Recovery Guide

This guide covers all disaster recovery scenarios, from simple database restoration to complete server rebuild.

## Table of Contents

1. [Backup Strategy](#backup-strategy)
2. [Recovery Scenarios](#recovery-scenarios)
3. [Complete Server Rebuild](#complete-server-rebuild)
4. [Ansible Provisioning](#ansible-provisioning)

---

## Backup Strategy

### What Gets Backed Up

| Backup Type | Contents | Use Case |
|-------------|----------|----------|
| **Full** | Database + uploads + themes + plugins + config | Complete site restoration |
| **Database** | MySQL dump (posts, comments, users, settings) | Data recovery, migration |
| **Files** | wp-content (uploads, themes, plugins) | Media/theme/plugin recovery |

### Recommended Backup Schedule

```
Daily:   Database backup (small, fast)
Weekly:  Full backup (includes all files)
Monthly: Full backup + off-site copy
```

### Creating Backups

```bash
# Full backup (recommended)
./tls-supervisor.sh backup full

# Database only (faster, smaller)
./tls-supervisor.sh backup db

# Files only
./tls-supervisor.sh backup files

# List all backups
./tls-supervisor.sh list
```

### Backup Verification

Always verify your backups periodically:

```bash
# Verify specific backup
./tls-supervisor.sh verify backup_20240115_120000

# Check backup file sizes and dates
./tls-supervisor.sh list
```

---

## Recovery Scenarios

### Scenario 1: Accidental Post Deletion

**Symptoms:** Posts or pages accidentally deleted

**Solution:** Restore database only

```bash
# List available backups
./tls-supervisor.sh list

# Restore database from specific backup
./tls-supervisor.sh restore db backup_20240115_120000
```

**Notes:**
- A safety backup is created automatically before restore
- Only the database is affected; files remain unchanged

---

### Scenario 2: Plugin Broke the Site

**Symptoms:** White screen, PHP errors after plugin update

**Solution 1:** Restore files only

```bash
./tls-supervisor.sh restore files backup_20240115_120000
```

**Solution 2:** Disable plugin via database

```bash
# SSH to Raspberry Pi and run:
docker exec wordpress_db mysql -uwordpress -p wordpress -e \
  "UPDATE wp_options SET option_value='' WHERE option_name='active_plugins';"
```

---

### Scenario 3: Theme Corruption

**Symptoms:** Broken layout, missing styles

**Solution:** Restore files and switch to default theme

```bash
# Restore files
./tls-supervisor.sh restore files

# Or restore just via SSH
./tls-supervisor.sh restore files backup_20240115_120000
```

---

### Scenario 4: Database Corruption

**Symptoms:** Database errors, incomplete pages, crashes

**Solution:** Full database restore

```bash
# Create current backup first (if possible)
./tls-supervisor.sh backup db

# Restore from last known good backup
./tls-supervisor.sh restore db backup_20240115_120000

# If restore fails, try rollback
./tls-supervisor.sh rollback
```

---

### Scenario 5: Complete Site Failure

**Symptoms:** Nothing works, both database and files affected

**Solution:** Full restore

```bash
# List backups
./tls-supervisor.sh list

# Full restore from backup
./tls-supervisor.sh restore full backup_20240115_120000
```

---

### Scenario 6: Ransomware/Hack

**Symptoms:** Defaced site, malicious content, unauthorized changes

**Solution:**
1. Disconnect from network
2. Assess damage
3. Restore from clean backup
4. Update all passwords
5. Update WordPress, plugins, themes

```bash
# Restore from backup before the incident
./tls-supervisor.sh restore full backup_20240110_030000

# After restore, change database passwords
# Update wp-config.php with new credentials
```

---

## Complete Server Rebuild

This is the nuclear option: your Raspberry Pi is dead, lost, or completely compromised.

### Prerequisites

- New Raspberry Pi (or freshly wiped existing one)
- Raspberry Pi OS installed
- SSH enabled
- Network connected
- Your backup files (local or remote)

### Step 1: Prepare the New Raspberry Pi

#### Option A: Raspberry Pi Imager (Recommended)

1. Download [Raspberry Pi Imager](https://www.raspberrypi.com/software/)
2. Select "Raspberry Pi OS Lite (64-bit)"
3. Click the gear icon for advanced options:
   - Set hostname
   - Enable SSH
   - Set username/password or SSH key
   - Configure WiFi (if needed)
4. Flash to SD card
5. Boot the Raspberry Pi

#### Option B: Manual Setup

1. Flash Raspberry Pi OS to SD card
2. Create empty `ssh` file in boot partition
3. Create `userconf.txt` with encrypted password
4. Boot and connect via SSH

### Step 2: Update Ansible Inventory

Edit `ansible/inventory/hosts.yml`:

```yaml
all:
  children:
    raspberry_pi:
      hosts:
        wordpress_server:
          ansible_host: 192.168.1.NEW_IP
          ansible_user: pi
          # ... other settings
```

### Step 3: Run Provisioning

```bash
# Dry run first
./tls-supervisor.sh provision --check

# If dry run looks good, provision for real
./tls-supervisor.sh provision
```

This will:
- Install Docker
- Configure firewall
- Set up WordPress containers
- Create necessary directories

### Step 4: Restore from Backup

```bash
# Find your latest backup
./tls-supervisor.sh list

# Restore everything
./tls-supervisor.sh restore full backup_20240115_120000
```

### Step 5: Verify

```bash
# Check system status
./tls-supervisor.sh status

# Check WordPress stats
./tls-supervisor.sh stats summary
```

---

## Ansible Provisioning

### Inventory Configuration

Edit `ansible/inventory/hosts.yml`:

```yaml
all:
  children:
    raspberry_pi:
      hosts:
        wordpress_server:
          ansible_host: 192.168.1.100
          ansible_user: pi
          ansible_ssh_private_key_file: ~/.ssh/id_rsa

          # WordPress settings
          wordpress_domain: myblog.local
          wordpress_site_title: "My Blog"

          # Database (use Ansible Vault for production!)
          mysql_root_password: "secure_root_password"
          mysql_database: wordpress
          mysql_user: wordpress
          mysql_password: "secure_wp_password"

          # Paths
          wordpress_compose_path: /opt/wordpress
          wordpress_data_path: /var/wordpress

          # Restore settings
          backup_restore_on_provision: true
          backup_source_path: ./backups
```

### Using Ansible Vault for Secrets

```bash
# Create vault password file
echo "your-vault-password" > .vault_password
chmod 600 .vault_password

# Create encrypted variables
ansible-vault create ansible/vault.yml

# Add to vault:
vault_mysql_root_password: "actual_secure_password"
vault_mysql_password: "actual_wp_password"
```

### Manual Ansible Run

```bash
# Full provisioning
ansible-playbook \
  -i ansible/inventory/hosts.yml \
  ansible/playbooks/provision-raspberry.yml

# With vault
ansible-playbook \
  -i ansible/inventory/hosts.yml \
  --vault-password-file .vault_password \
  ansible/playbooks/provision-raspberry.yml

# Dry run
ansible-playbook \
  -i ansible/inventory/hosts.yml \
  --check \
  ansible/playbooks/provision-raspberry.yml
```

---

## Emergency Contacts & Resources

### Quick Reference

| Action | Command |
|--------|---------|
| Check status | `./tls-supervisor.sh status` |
| Create backup | `./tls-supervisor.sh backup full` |
| List backups | `./tls-supervisor.sh list` |
| Restore database | `./tls-supervisor.sh restore db` |
| Full restore | `./tls-supervisor.sh restore full` |
| Rollback | `./tls-supervisor.sh rollback` |
| Provision server | `./tls-supervisor.sh provision` |

### Useful SSH Commands

```bash
# Connect to Raspberry Pi
ssh pi@192.168.1.100

# Check Docker containers
docker ps -a

# View WordPress logs
docker logs wordpress_app

# View database logs
docker logs wordpress_db

# Restart all containers
cd /opt/wordpress && docker compose restart

# Emergency: stop everything
cd /opt/wordpress && docker compose down
```

### Recovery Priority

1. **Database** - Contains all your content (posts, comments, users)
2. **Uploads** - Media files (images, documents)
3. **Plugins/Themes** - Can usually be reinstalled
4. **WordPress Core** - Automatically rebuilt by Docker

---

## Testing Your Disaster Recovery

**Test regularly!** A backup you've never tested is not a backup.

### Monthly Tests

1. List and verify backups
2. Test SSH connection
3. Verify backup sizes are reasonable

### Quarterly Tests

1. Create a full backup
2. Spin up a test environment (different Pi, VM, or different port)
3. Restore to test environment
4. Verify site works correctly
5. Document any issues

### Yearly Tests

1. Full disaster recovery simulation
2. Time how long recovery takes
3. Update documentation
4. Review and rotate old backups
