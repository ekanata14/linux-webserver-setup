# Linux Web Server Setup (PHP 8.5 CVE-Patched & Hybrid Docker)

Script instalasi dan *security hardening* otomatis untuk **Ubuntu 22.04 / 24.04 LTS** (Production Server maupun WSL2) dengan pilihan arsitektur **Native PHP 8.5**, **Hybrid Ringan (Nginx Host + Docker)**, atau **Full Stack**.

---

## Ringkasan Opsi Stack (`--stack`)

| Komponen | `native` *(default)* | `docker-proxy` *(Hybrid Ringan)* | `full` |
| --- | :---: | :---: | :---: |
| **Nginx** (Hardened + Security Headers + Rate Limit) | ✅ | ✅ *(Reverse Proxy)* | ✅ |
| **PHP 8.5-FPM** (`>= 8.5.14`, CVE-patched + `99-security.ini`) | ✅ | ❌ *(di container)* | ✅ |
| **MySQL Server** (`127.0.0.1`, password acak kuat) | ✅ | ❌ *(di container)* | ✅ |
| **Composer** (SHA-384 verified) & **NVM `v0.42.0` + Node LTS** | ✅ | ❌ *(di container)* | ✅ |
| **phpMyAdmin `5.2.3`** (SHA-256 verified, opsional) | Opsional | ❌ | Opsional |
| **Docker Engine & Compose Plugin** (`daemon.json` hardened) | ❌ | ✅ | ✅ |
| **UFW `DOCKER-USER` Anti-Bypass Guard** | ❌ | ✅ | ✅ |
| **OS Hardening** (UFW, Fail2Ban, Unattended-Upgrades, SSH, Sysctl, Certbot) | ✅ *(mode `server`)* | ✅ *(mode `server`)* | ✅ *(mode `server`)* |

---

## 1. Instalasi Awal

```bash
git clone https://github.com/ekanata14/linux-webserver-setup.git
cd linux-webserver-setup
chmod +x setup.sh scripts/*.sh
```

### Contoh Skenario Instalasi

#### A. Hybrid Ringan — Nginx Reverse Proxy + Docker *(Rekomendasi Container)*
Host hanya menjalankan Nginx (reverse proxy + SSL), Docker Engine, dan firewall/hardening OS. PHP, database, dan Node.js dijalankan di dalam container:
```bash
./setup.sh --mode server --stack docker-proxy --domain example.com --email admin@example.com
```

#### B. Native Server Production — PHP 8.5 + Nginx + MySQL + Certbot
```bash
./setup.sh --mode server --stack native --domain example.com --email admin@example.com
```

#### C. Native Server tanpa Domain + phpMyAdmin Terproteksi
phpMyAdmin dipasang di `/pma-admin` dengan HTTP Basic Auth + Rate Limiting:
```bash
./setup.sh --mode server --with-phpmyadmin
```

#### D. Full Stack — Native PHP 8.5 + Docker Engine
```bash
./setup.sh --mode server --stack full --domain example.com --email admin@example.com
```

#### E. WSL2 / Development Lokal
Mengaktifkan phpMyAdmin di `/phpmyadmin` dan melewati UFW/Fail2Ban/SSH hardening:
```bash
./setup.sh --mode wsl
```

---

### Daftar Lengkap Opsi CLI [`setup.sh`](setup.sh)

| Opsi | Nilai / Default | Keterangan |
| --- | --- | --- |
| `--mode` | `auto` \| `server` \| `wsl` | Target lingkungan (`auto` mendeteksi otomatis via `/proc/version`) |
| `--stack` | `native` \| `docker-proxy` \| `full` | Pilih stack host (`native` adalah default) |
| `--domain` | `<domain>` | Mengatur `server_name` Nginx & target SSL Certbot |
| `--email` | `<email>` | Email untuk penerbitan SSL Let's Encrypt otomatis (butuh `--domain`) |
| `--with-phpmyadmin` | *(flag)* | Memasang phpMyAdmin `5.2.3` (nonaktif default di `server`, aktif di `wsl`, otomatis nonaktif di `docker-proxy`) |
| `--no-phpmyadmin` | *(flag)* | Melewati instalasi phpMyAdmin |
| `--no-nvm` | *(flag)* | Melewati instalasi NVM & Node.js LTS |
| `--ssh-port` | `22` | Port SSH yang dibuka di UFW firewall |
| `-h`, `--help` | *(flag)* | Menampilkan ringkasan bantuan |

> Setelah instalasi `native`/`full` selesai, jalankan `source ~/.bashrc` agar perintah `nvm`, `node`, dan `npm` aktif, lalu cek kredensial di `~/.server_credentials` (`chmod 600`).

---

## 2. Script Tambahan (`scripts/`)

### A. Tambah Domain / Website Baru — [`scripts/add-site.sh`](scripts/add-site.sh)

Mendukung dua mode: **Hybrid Docker Reverse Proxy** dan **Native PHP 8.5 Terisolasi**.

```bash
# Mode Hybrid Docker: arahkan domain ke container di 127.0.0.1:8081 + SSL Certbot
sudo ./scripts/add-site.sh --domain app.example.com --proxy-port 8081 --email admin@example.com

# Mode Native PHP 8.5 (Laravel / framework dengan folder public/)
sudo ./scripts/add-site.sh --domain api.example.com --email admin@example.com

# Mode Native PHP 8.5 (tanpa subfolder public/)
sudo ./scripts/add-site.sh --domain web.example.com --doc-root . --email admin@example.com
```

| Opsi | Keterangan |
| --- | --- |
| `--domain <domain>` | Nama domain *(wajib)* |
| `--proxy-port <port>` | Mode Hybrid Docker: buat Nginx reverse proxy ke `http://127.0.0.1:<port>` (mendukung WebSocket) |
| `--user <username>` | Nama deploy user untuk mode PHP native *(default: `site_<domain>`)* |
| `--doc-root <subdir>` | Subdirektori web root untuk mode PHP native *(default: `public`, gunakan `.` untuk root)* |
| `--email <email>` | Aktifkan SSL Let's Encrypt otomatis via Certbot |

---

### B. WAF & Cloudflare Origin Lockdown — [`scripts/waf-cloudflare.sh`](scripts/waf-cloudflare.sh)

```bash
# Kunci UFW port 80/443 hanya ke IP resmi Cloudflare + set real_ip Nginx + cron mingguan
sudo ./scripts/waf-cloudflare.sh --cloudflare-lockdown --install-cron

# Pasang ModSecurity v3 + OWASP CRS (mode uji DetectionOnly terlebih dahulu)
sudo ./scripts/waf-cloudflare.sh --modsecurity

# Aktifkan blocking penuh ModSecurity (setelah memastikan tidak ada false positive)
sudo ./scripts/waf-cloudflare.sh --modsecurity --enforce
```

| Opsi | Keterangan |
| --- | --- |
| `--cloudflare-lockdown` | Membatasi UFW port 80/443 hanya untuk IP Cloudflare & mengaktifkan `CF-Connecting-IP` di Nginx |
| `--install-cron` | Memasang cron mingguan (`/etc/cron.d/cloudflare-ufw-sync`) untuk sinkronisasi IP Cloudflare |
| `--modsecurity` | Memasang `libnginx-mod-http-modsecurity` + `modsecurity-crs` |
| `--enforce` | Mengubah `SecRuleEngine` dari `DetectionOnly` menjadi `On` |

---

### C. CrowdSec IDS/IPS — [`scripts/setup-crowdsec.sh`](scripts/setup-crowdsec.sh)

```bash
# Tanpa Telegram alert (tetap mendeteksi & memblokir IP penyerang otomatis)
sudo ./scripts/setup-crowdsec.sh

# Dengan notifikasi Telegram real-time saat ada IP yang di-ban
sudo ./scripts/setup-crowdsec.sh --telegram-token "<BOT_TOKEN>" --telegram-chat "<CHAT_ID>"
```

| Opsi | Keterangan |
| --- | --- |
| `--telegram-token <token>` | Token bot Telegram *(opsional)* |
| `--telegram-chat <chat_id>` | Chat ID tujuan notifikasi *(opsional)* |

---

### D. Backup Terenkripsi (Restic AES-256) — [`scripts/backup-encrypted.sh`](scripts/backup-encrypted.sh)

Mem-backup MySQL (`mysqldump --single-transaction`), `/var/www`, `/etc/nginx`, `/etc/php`, dan `/etc/letsencrypt` dengan retensi **7 harian, 4 mingguan, 6 bulanan**.

```bash
# Backup lokal terenkripsi (/var/backups/restic-repo) + cron harian jam 02:00
sudo ./scripts/backup-encrypted.sh --init --install-cron

# Backup via SFTP ke server cadangan lain
sudo ./scripts/backup-encrypted.sh --repo "sftp:user@backup-host:/home/user/restic-repo" --init --install-cron

# Backup ke S3 / Cloudflare R2
sudo ./scripts/backup-encrypted.sh --repo "s3:https://s3.ap-southeast-1.amazonaws.com/bucket/srv" --init --install-cron
```

| Opsi | Keterangan |
| --- | --- |
| `--repo <target>` | Lokasi repo Restic: path lokal *(default: `/var/backups/restic-repo`)*, `sftp:...`, atau `s3:...` |
| `--init` | Inisialisasi repo baru & generate `RESTIC_PASSWORD` ke `/root/.restic_env` (`chmod 600`) |
| `--install-cron` | Pasang jadwal backup otomatis harian jam `02:00` |

> **Penting:** Simpan salinan `/root/.restic_env` di luar server (misal password manager). Tanpa `RESTIC_PASSWORD`, backup tidak dapat di-restore.

---

### E. Audit Keamanan & CVE Scanner — [`scripts/security-audit.sh`](scripts/security-audit.sh)

```bash
# Audit lengkap (PHP 8.5 CVE, UFW/DOCKER-USER, Fail2Ban, CrowdSec, SSL, Composer/NPM audit, Lynis)
sudo ./scripts/security-audit.sh

# Audit cepat tanpa Lynis
sudo ./scripts/security-audit.sh --no-lynis
```

---

## 3. Lokasi File Penting & Catatan Keamanan

- **Kredensial hasil instalasi**: `~/.server_credentials` (`chmod 600`)
- **Hardening PHP 8.5-FPM**: `/etc/php/8.5/fpm/conf.d/99-security.ini`
- **Hardening Nginx**: `/etc/nginx/conf.d/99-security.conf` & `/etc/nginx/snippets/security-headers.conf`
- **Hardening MySQL**: `/etc/mysql/mysql.conf.d/99-security.cnf`
- **Hardening Docker Daemon**: `/etc/docker/daemon.json`
- **Proteksi Docker + UFW**: `/etc/ufw/after.rules` (`DOCKER-USER`)
- **Jail Fail2Ban**: `/etc/fail2ban/jail.d/server-hardening.local`

> **Catatan Laravel / Process (Mode `native` / `full`):** Fungsi `exec`, `shell_exec`, `system`, `proc_open`, dll. dinonaktifkan pada PHP-FPM demi mencegah webshell RCE. Jika aplikasi membutuhkan `proc_open`, sesuaikan `disable_functions` di `/etc/php/8.5/fpm/conf.d/99-security.ini` lalu jalankan `sudo systemctl reload php8.5-fpm`.
>
> **Catatan Mode Hybrid (`docker-proxy`):** Selalu bind port container ke `127.0.0.1` (contoh: `127.0.0.1:8081:80` di `compose.yml`) agar hanya bisa diakses melalui Nginx host.
