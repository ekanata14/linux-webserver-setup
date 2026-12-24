# Linux Web Server Setup

Automated Bash provisioning and security-hardening scripts for **Ubuntu 22.04 / 24.04 LTS** (Production VPS and WSL2), built around two clean deployment paths: a **Standard Native Stack** and a **Lightweight Docker Hybrid Stack**.

---

## Background

Setting up a Linux web server manually is repetitive and prone to security misconfigurations—such as outdated PHP builds vulnerable to known CVEs, weak default database passwords, publicly exposed phpMyAdmin panels, or Docker containers silently bypassing UFW firewall rules.

This repository consolidates server provisioning into a single, repeatable, security-first workflow:
- Installs **CVE-patched PHP 8.5 (`>= 8.5.14`)** with FastCGI request-smuggling defenses (`fastcgi_keep_conn off`) and automatic security patching via `unattended-upgrades`.
- Verifies third-party downloads (**SHA-384** for Composer, **SHA-256** for phpMyAdmin `5.2.3`) and generates strong random credentials stored with `chmod 600`.
- Separates provisioning cleanly into **two universes**—**Native** vs. **Docker Hybrid**—alongside modular scripts for site isolation, WAF/Cloudflare lockdown, CrowdSec IDS/IPS, encrypted backups, and regular security audits.

---

## Choose Your Universe

| Feature / Component | Universe 1: Standard (`native`) | Universe 2: Docker Hybrid (`docker-proxy`) |
| --- | :---: | :---: |
| **Host Role** | Full application & database host | Lightweight Nginx reverse proxy + Docker host |
| **PHP 8.5-FPM** (`>= 8.5.14` + `99-security.ini`) | ✅ Installed on host | Runs inside containers |
| **MySQL Server** (`127.0.0.1`, hardened) | ✅ Installed on host | Runs inside containers |
| **Composer & NVM (`v0.42.0`) + Node.js LTS** | ✅ Installed on host | Runs inside containers |
| **phpMyAdmin `5.2.3`** (optional) | ✅ Optional | ❌ |
| **Nginx** (hardened + security headers + rate limits) | ✅ | ✅ *(Reverse Proxy)* |
| **Docker Engine & Compose** + **UFW `DOCKER-USER` guard** | ❌ *(use `--stack full` for both)* | ✅ |
| **OS Hardening** (UFW, Fail2Ban, Auto-Patch, SSH, Sysctl) | ✅ *(in `server` mode)* | ✅ *(in `server` mode)* |

---

## Prerequisites & Initial Download

```bash
git clone https://github.com/ekanata14/linux-webserver-setup.git
cd linux-webserver-setup
chmod +x setup.sh scripts/*.sh
```

---

## Universe 1: Standard Native Stack (`--stack native`)

Use this path when running **PHP 8.5 / Laravel / Node.js / MySQL directly on the Ubuntu host** without containers.

### 1. Run Installation

- **Production Server (Default IP / No Domain Yet):**
  ```bash
  ./setup.sh --mode server
  ```
- **Production Server with phpMyAdmin** *(protected behind HTTP Basic Auth & rate limiting at `/pma-admin`)*:
  ```bash
  ./setup.sh --mode server --with-phpmyadmin
  ```
- **Local Development (WSL2):**
  ```bash
  ./setup.sh --mode wsl
  ```
  *(Enables phpMyAdmin at `/phpmyadmin` and skips UFW, Fail2Ban, SSH, and Sysctl hardening.)*

### 2. Post-Install Steps
```bash
source ~/.bashrc            # Enable nvm, node, and npm in your shell
cat ~/.server_credentials   # View generated MySQL & phpMyAdmin passwords (chmod 600)
```

### 3. Optional Later: Adding a Site, Domain, & SSL
When you are ready to attach a domain and enable HTTPS, provision an isolated site (dedicated OS deploy user, isolated PHP 8.5-FPM pool with `open_basedir`, Nginx vhost, and optional Certbot SSL):
```bash
# HTTP only (no SSL yet)
sudo ./scripts/add-site.sh --domain app.example.com

# With automatic Let's Encrypt HTTPS
sudo ./scripts/add-site.sh --domain app.example.com --email admin@example.com

# If your web root has no public/ subdirectory
sudo ./scripts/add-site.sh --domain web.example.com --doc-root .
```

---

## Universe 2: Docker Hybrid Stack (`--stack docker-proxy`)

Use this path when running **apps and databases inside Docker containers**. The host stays minimal and clean: only **Nginx (reverse proxy)**, **Docker Engine & Compose**, and **OS security hardening** are installed on the host—no PHP, MySQL, Composer, or NVM on the host OS.

> Want both native host tools and Docker? Pass `--stack full` instead of `--stack docker-proxy`.

### 1. Run Installation
```bash
./setup.sh --mode server --stack docker-proxy
```

What this configures for Docker security:
- **Hardened Docker Daemon (`/etc/docker/daemon.json`)**: Enables `no-new-privileges: true`, `live-restore: true`, and `json-file` log rotation (`10m` max size, `3` files).
- **UFW Anti-Bypass Guard (`DOCKER-USER`)**: Appends `DOCKER-USER` rules to `/etc/ufw/after.rules` so published container ports do not bypass UFW.
- **Least-Privilege Access**: Your user is not added to the `docker` group automatically (since `docker` group access is root-equivalent). Use `sudo docker ...`, or opt in explicitly:
  ```bash
  sudo usermod -aG docker $USER
  newgrp docker
  ```

### 2. Run Your Containerized App
Verify Docker & Compose, then bind container ports to **`127.0.0.1` only** in `compose.yml` so they are never directly exposed to the public internet:
```bash
sudo docker --version
sudo docker compose version
```

Example `compose.yml`:
```yaml
services:
  app:
    image: nginx:alpine
    ports:
      - "127.0.0.1:8081:80"
    restart: unless-stopped
```
```bash
sudo docker compose up -d
```

### 3. Optional Later: Adding a Domain & SSL Reverse Proxy
When you are ready to map a domain (and optionally SSL) to your container:
```bash
# Reverse proxy over HTTP (no SSL yet)
sudo ./scripts/add-site.sh --domain app.example.com --proxy-port 8081

# Reverse proxy + automatic Let's Encrypt HTTPS
sudo ./scripts/add-site.sh --domain app.example.com --proxy-port 8081 --email admin@example.com
```

---

## CLI Reference: [`setup.sh`](setup.sh)

| Option | Values / Default | Description |
| --- | --- | --- |
| `--mode` | `auto` \| `server` \| `wsl` | Target environment (`auto` detects Server vs. WSL2 via `/proc/version`) |
| `--stack` | `native` \| `docker-proxy` \| `full` | Host stack profile (`native` by default) |
| `--with-phpmyadmin` | *(flag)* | Install phpMyAdmin `5.2.3` *(default: off in `server`/`docker-proxy`, on in `wsl`)* |
| `--no-phpmyadmin` | *(flag)* | Skip phpMyAdmin installation |
| `--no-nvm` | *(flag)* | Skip NVM & Node.js LTS installation |
| `--ssh-port` | `22` | SSH port allowed through UFW |
| `--domain` | `<domain>` | *(Optional)* Set initial Nginx `server_name` |
| `--email` | `<email>` | *(Optional)* Issue Let's Encrypt SSL via Certbot during setup (requires `--domain`) |
| `-h`, `--help` | *(flag)* | Show CLI help |

---

## Additional Security & Operations Scripts (`scripts/`)

These modular scripts work across both universes and can be added whenever needed:

### 1. WAF & Cloudflare Origin Lockdown — [`scripts/waf-cloudflare.sh`](scripts/waf-cloudflare.sh)
```bash
# Restrict UFW ports 80/443 to Cloudflare IPs only + enable CF-Connecting-IP + weekly sync cron
sudo ./scripts/waf-cloudflare.sh --cloudflare-lockdown --install-cron

# Install ModSecurity v3 + OWASP Core Rule Set (starts in DetectionOnly mode)
sudo ./scripts/waf-cloudflare.sh --modsecurity

# Switch ModSecurity to full blocking mode (SecRuleEngine On)
sudo ./scripts/waf-cloudflare.sh --modsecurity --enforce
```

### 2. CrowdSec IDS/IPS — [`scripts/setup-crowdsec.sh`](scripts/setup-crowdsec.sh)
Automatically detects and blocks SSH/HTTP attackers using CrowdSec + Nginx bouncer:
```bash
# Without Telegram alerts (inspect bans anytime via: sudo cscli decisions list)
sudo ./scripts/setup-crowdsec.sh

# With real-time Telegram ban alerts
sudo ./scripts/setup-crowdsec.sh --telegram-token "<BOT_TOKEN>" --telegram-chat "<CHAT_ID>"
```

### 3. Encrypted Backups (Restic AES-256) — [`scripts/backup-encrypted.sh`](scripts/backup-encrypted.sh)
Backs up MySQL dumps (`--single-transaction`), `/var/www`, `/etc/nginx`, `/etc/php`, and `/etc/letsencrypt` with **7 daily, 4 weekly, 6 monthly** retention:
```bash
# Local encrypted repository (/var/backups/restic-repo) + daily 02:00 cron
sudo ./scripts/backup-encrypted.sh --init --install-cron

# Remote backup server via SFTP
sudo ./scripts/backup-encrypted.sh --repo "sftp:user@backup-host:/home/user/restic-repo" --init --install-cron

# S3 or Cloudflare R2
sudo ./scripts/backup-encrypted.sh --repo "s3:https://s3.ap-southeast-1.amazonaws.com/bucket/srv" --init --install-cron
```
> **Important:** Store a copy of `/root/.restic_env` (`RESTIC_PASSWORD`) off-server (e.g., in a password manager). Without it, encrypted backups cannot be restored.

### 4. Security & CVE Audit — [`scripts/security-audit.sh`](scripts/security-audit.sh)
Checks PHP 8.5 CVE patch level (`>= 8.5.14`), UFW / `DOCKER-USER`, Fail2Ban, CrowdSec, listening ports, SSL certificate expiration, `composer audit`, `npm audit`, and Lynis system hardening score:
```bash
sudo ./scripts/security-audit.sh
sudo ./scripts/security-audit.sh --no-lynis   # Quick audit without Lynis
```

---

## Key Configuration Paths

| Component | Path |
| --- | --- |
| Generated credentials | `~/.server_credentials` (`chmod 600`) |
| PHP 8.5-FPM hardening | `/etc/php/8.5/fpm/conf.d/99-security.ini` |
| Nginx security & headers | `/etc/nginx/conf.d/99-security.conf` & `/etc/nginx/snippets/security-headers.conf` |
| MySQL hardening | `/etc/mysql/mysql.conf.d/99-security.cnf` |
| Docker daemon & UFW guard | `/etc/docker/daemon.json` & `/etc/ufw/after.rules` |
| Fail2Ban jails | `/etc/fail2ban/jail.d/server-hardening.local` |
| Restic encryption env | `/root/.restic_env` (`chmod 600`) |

> **Laravel / `proc_open` Note (Universe 1 in `server` mode):** Dangerous functions (`exec`, `shell_exec`, `system`, `proc_open`, etc.) are disabled in PHP-FPM to mitigate webshell RCE. If your application requires `proc_open`, edit `disable_functions` in `/etc/php/8.5/fpm/conf.d/99-security.ini` and run `sudo systemctl reload php8.5-fpm`.
