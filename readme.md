# Linux Web Server & PHP 8.5 Hardened Setup

Script instalasi otomatis untuk **Ubuntu 22.04 / 24.04 LTS** (mendukung **Production VPS/Server** maupun **WSL2 Development**) dengan fokus pada **PHP 8.5 versi terbaru (CVE-patched)** dan **security hardening** sejak instalasi awal.

## Stack yang Terpasang

- **PHP 8.5** (`php8.5-fpm`, `cli`, `mysql`, `xml`, `curl`, `zip`, `mbstring`, `bcmath`, `intl`, `gd`, `opcache`) melalui PPA `ppa:ondrej/php`, disertai pengecekan versi minimal `>= 8.5.14` (menutup CVE kritikal 2026 seperti CVE-2026-151113, CVE-2026-128988, dan CVE-2026-129289).
- **Nginx** dengan `server_tokens off`, security headers, rate limiting, pemblokiran akses file sensitif (`.env`, `.git`, `composer.*`, dll.), pemblokiran eksekusi PHP di folder upload/storage, dan `fastcgi_keep_conn off`.
- **MySQL Server** yang terikat hanya ke `127.0.0.1`, password acak kuat, user database aplikasi terpisah (`app_user`), serta pembersihan user anonim & database `test`.
- **Composer** dengan verifikasi checksum **SHA-384** resmi.
- **NVM (`v0.42.0`) & Node.js LTS** (opsional dengan `--no-nvm`).
- **phpMyAdmin `5.2.3`** (opsional; nonaktif secara default di mode `server`, aktif di mode `wsl`, terverifikasi **SHA-256**, dan diproteksi HTTP Basic Auth + Rate Limit di `/pma-admin` pada mode `server`).
- **Hardening Server (Mode `server`)**: UFW Firewall, Fail2Ban (`sshd`, `nginx-http-auth`, `nginx-botsearch`, `nginx-limit-req`), `unattended-upgrades` (termasuk origin `LP-PPA-ondrej-php`), SSH hardening aman, Kernel `sysctl`, dan Certbot HTTPS.

## Cara Penggunaan

```bash
chmod +x setup.sh

# 1. Mode otomatis (mendeteksi Server vs WSL2)
./setup.sh

# 2. Mode Production Server + Domain + HTTPS Certbot
./setup.sh --mode server --domain example.com --email admin@example.com

# 3. Mode Production Server dengan phpMyAdmin (terproteksi Basic Auth di /pma-admin)
./setup.sh --mode server --with-phpmyadmin

# 4. Mode WSL2 / Development Lokal
./setup.sh --mode wsl
```

### Opsi CLI

| Opsi | Keterangan |
| --- | --- |
| `--mode <server\|wsl>` | Pilih mode target (`auto` mendeteksi otomatis via `/proc/version`) |
| `--with-phpmyadmin` | Pasang phpMyAdmin `5.2.3` (SHA-256 verified) |
| `--no-phpmyadmin` | Lewati instalasi phpMyAdmin |
| `--no-nvm` | Lewati instalasi NVM & Node.js |
| `--domain <domain>` | Set `server_name` Nginx & jalankan Certbot jika `--email` diisi |
| `--email <email>` | Email untuk SSL Let's Encrypt Certbot |
| `--ssh-port <port>` | Port SSH yang dibuka di UFW (default: `22`) |
| `-h, --help` | Tampilkan bantuan |

## Lokasi File Penting

- Kredensial hasil generate: `~/.server_credentials` (`chmod 600`)
- Konfigurasi keamanan PHP-FPM: `/etc/php/8.5/fpm/conf.d/99-security.ini`
- Konfigurasi keamanan Nginx: `/etc/nginx/conf.d/99-security.conf` & `/etc/nginx/snippets/security-headers.conf`
- Konfigurasi keamanan MySQL: `/etc/mysql/mysql.conf.d/99-security.cnf`
- Jail Fail2Ban: `/etc/fail2ban/jail.d/server-hardening.local`

## Script Keamanan Tambahan (`scripts/`)

| Script | Fungsi | Contoh Penggunaan |
| --- | --- | --- |
| `scripts/add-site.sh` | Isolasi aplikasi per domain (deploy user terpisah, PHP 8.5 FPM pool + `open_basedir`, Nginx vhost + Certbot) | `sudo ./scripts/add-site.sh --domain app.example.com --email admin@example.com` |
| `scripts/waf-cloudflare.sh` | Kunci UFW port 80/443 hanya ke IP Cloudflare (`--cloudflare-lockdown`) & pasang ModSecurity + OWASP CRS (`--modsecurity`) | `sudo ./scripts/waf-cloudflare.sh --cloudflare-lockdown --install-cron` |
| `scripts/setup-crowdsec.sh` | Pasang CrowdSec IDS/IPS + `crowdsec-nginx-bouncer` + alert Telegram | `sudo ./scripts/setup-crowdsec.sh --telegram-token "<TOKEN>" --telegram-chat "<CHAT_ID>"` |
| `scripts/backup-encrypted.sh` | Backup otomatis terenkripsi AES-256 via Restic (MySQL dump + `/var/www` + `/etc/nginx` + `/etc/php`) | `sudo ./scripts/backup-encrypted.sh --init --install-cron` |
| `scripts/security-audit.sh` | Audit berkala: cek PHP 8.5 CVE, port terbuka, firewall/IDS, masa aktif SSL, `composer audit`, `npm audit`, dan Lynis | `sudo ./scripts/security-audit.sh` |

> **Catatan Laravel / Process:** Di mode `server`, fungsi `exec`, `shell_exec`, `system`, `proc_open`, dll. dinonaktifkan di PHP-FPM demi mencegah webshell RCE. Jika aplikasi Anda membutuhkan `proc_open` (misalnya beberapa package queue/backup), sesuaikan `disable_functions` di `/etc/php/8.5/fpm/conf.d/99-security.ini` lalu restart `php8.5-fpm`.
