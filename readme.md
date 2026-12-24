# Linux Web Server Setup

Installer otomatis berbasis Bash untuk menyiapkan **Web Server Ubuntu 22.04 / 24.04 LTS** (Production VPS maupun WSL2) yang sudah dilengkapi *security hardening* sejak instalasi pertama.

---

## Latar Belakang

Menyiapkan server web dari nol secara manual sering memakan waktu dan rawan celah keamanan—seperti versi PHP yang tertinggal patch CVE, password database standar yang lemah, panel phpMyAdmin yang terbuka bebas untuk bot, atau port container Docker yang tanpa sadar membypass firewall UFW.

Repositori ini dibuat untuk menyatukan proses instalasi tersebut menjadi **satu script yang rapi, konsisten, dan aman secara default**:
- Menggunakan **PHP 8.5 terbaru (`>= 8.5.14`)** beserta mitigasi FastCGI/Nginx untuk menutup CVE kritikal, serta update keamanan otomatis lewat `unattended-upgrades`.
- Memverifikasi integritas package (*SHA-384* untuk Composer, *SHA-256* untuk phpMyAdmin) dan men-generate kredensial acak secara otomatis.
- Menyediakan pilihan arsitektur **Native PHP 8.5**, **Hybrid Ringan (Nginx Host + Docker)**, maupun **Full Stack**—ditambah script modular untuk isolasi website, WAF/Cloudflare, CrowdSec IDS, backup terenkripsi, dan audit keamanan berkala.

---

## Pilih Arsitektur Anda (`--stack`)

| Komponen | `native` *(Default)* | `docker-proxy` *(Hybrid Ringan)* | `full` |
| --- | :---: | :---: | :---: |
| **Nginx** *(Hardened + Security Headers + Rate Limit)* | ✅ | ✅ *(Reverse Proxy)* | ✅ |
| **PHP 8.5-FPM** *(`>= 8.5.14`, CVE-patched)* | ✅ | *(di container)* | ✅ |
| **MySQL Server** *(Bind `127.0.0.1`, password acak)* | ✅ | *(di container)* | ✅ |
| **Composer** & **NVM `v0.42.0` + Node.js LTS** | ✅ | *(di container)* | ✅ |
| **phpMyAdmin `5.2.3`** *(Opsional)* | Opsional | ❌ | Opsional |
| **Docker Engine & Compose** + **UFW `DOCKER-USER`** | ❌ | ✅ | ✅ |
| **Hardening OS** *(UFW, Fail2Ban, Auto-Patch, SSH, Sysctl, Certbot)* | ✅ *(mode `server`)* | ✅ *(mode `server`)* | ✅ *(mode `server`)* |

> **Kapan pilih mana?**
> - **`native`**: Cocok untuk aplikasi PHP/Laravel langsung di host tanpa container.
> - **`docker-proxy` (Hybrid Ringan)**: Cocok jika aplikasi & database berjalan di Docker—host tetap bersih karena hanya menjalankan Nginx (reverse proxy + SSL) dan Docker.
> - **`full`**: Jika butuh keduanya sekaligus.

---

## Mulai Cepat (Quick Start)

### 1. Download & Siapkan Script
```bash
git clone https://github.com/ekanata14/linux-webserver-setup.git
cd linux-webserver-setup
chmod +x setup.sh scripts/*.sh
```

### 2. Jalankan Sesuai Kebutuhan

- **Server Production — Native PHP 8.5 + Domain & SSL:**
  ```bash
  ./setup.sh --mode server --domain example.com --email admin@example.com
  ```
- **Server Production — Hybrid Ringan (Nginx Proxy + Docker) + Domain & SSL:**
  ```bash
  ./setup.sh --mode server --stack docker-proxy --domain example.com --email admin@example.com
  ```
- **Server Production — Tanpa Domain Dulu (dengan phpMyAdmin di `/pma-admin`):**
  ```bash
  ./setup.sh --mode server --with-phpmyadmin
  ```
- **Development Lokal (WSL2):**
  ```bash
  ./setup.sh --mode wsl
  ```

### 3. Cek Hasil Instalasi
```bash
source ~/.bashrc            # Mengaktifkan nvm, node, & npm (mode native/full)
cat ~/.server_credentials   # Melihat password MySQL & Basic Auth phpMyAdmin (chmod 600)
```

---

## Opsi Lengkap [`setup.sh`](setup.sh)

| Opsi | Nilai / Default | Fungsi |
| --- | --- | --- |
| `--mode` | `auto` \| `server` \| `wsl` | `auto` mendeteksi otomatis apakah berjalan di server atau WSL2 |
| `--stack` | `native` \| `docker-proxy` \| `full` | Memilih paket stack yang dipasang di host |
| `--domain` | `<domain>` | Mengatur `server_name` Nginx dan domain SSL Certbot |
| `--email` | `<email>` | Email untuk SSL Let's Encrypt otomatis *(memerlukan `--domain`)* |
| `--with-phpmyadmin` | *(flag)* | Memasang phpMyAdmin `5.2.3` *(default: aktif di `wsl`, nonaktif di `server` & `docker-proxy`)* |
| `--no-phpmyadmin` | *(flag)* | Melewati instalasi phpMyAdmin |
| `--no-nvm` | *(flag)* | Melewati instalasi NVM & Node.js LTS |
| `--ssh-port` | `22` | Port SSH yang diizinkan pada firewall UFW |
| `-h`, `--help` | *(flag)* | Menampilkan panduan singkat di terminal |

---

## Panduan Mode Hybrid Ringan (Docker + Nginx)

Jika Anda memilih `--stack docker-proxy` (atau `--stack full`), script akan memasang **Docker Engine (`docker-ce`)** dan **Docker Compose Plugin** dari repository resmi Docker, lengkap dengan:
- Hardening daemon di `/etc/docker/daemon.json` (`no-new-privileges`, `live-restore`, rotasi log `10m` x `3`).
- Aturan `DOCKER-USER` di `/etc/ufw/after.rules` agar port container tidak membypass firewall UFW.

### Langkah Deploy Aplikasi Docker
1. **Verifikasi Docker terpasang:**
   ```bash
   sudo docker --version
   sudo docker compose version
   ```
   *(Demi keamanan, user tidak otomatis dimasukkan ke grup `docker` karena setara akses `root`. Jika tetap diperlukan: `sudo usermod -aG docker $USER && newgrp docker`.)*

2. **Bind port container hanya ke `127.0.0.1`** di `compose.yml`:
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

3. **Sambungkan Domain & SSL lewat Nginx Host:**
   ```bash
   sudo ./scripts/add-site.sh --domain app.example.com --proxy-port 8081 --email admin@example.com
   ```

---

## Script Keamanan & Operasional (`scripts/`)

Gunakan script modular berikut setelah instalasi awal sesuai kebutuhan server Anda:

### 1. Tambah Website / Domain — [`scripts/add-site.sh`](scripts/add-site.sh)
- **Mode Native PHP 8.5** *(user OS terpisah, pool PHP-FPM terisolasi, `open_basedir`, & SSL)*:
  ```bash
  sudo ./scripts/add-site.sh --domain api.example.com --email admin@example.com
  # Jika root website tanpa subfolder public/:
  sudo ./scripts/add-site.sh --domain web.example.com --doc-root . --email admin@example.com
  ```
- **Mode Hybrid Docker** *(Nginx reverse proxy ke container localhost + WebSocket + SSL)*:
  ```bash
  sudo ./scripts/add-site.sh --domain app.example.com --proxy-port 8081 --email admin@example.com
  ```

### 2. WAF & Cloudflare Lockdown — [`scripts/waf-cloudflare.sh`](scripts/waf-cloudflare.sh)
- **Kunci Origin Server ke IP Cloudflare** *(port 80/443 hanya menerima trafik Cloudflare + real IP visitor + cron sinkronisasi mingguan)*:
  ```bash
  sudo ./scripts/waf-cloudflare.sh --cloudflare-lockdown --install-cron
  ```
- **Pasang ModSecurity WAF + OWASP Core Rule Set**:
  ```bash
  sudo ./scripts/waf-cloudflare.sh --modsecurity            # Mode pantau (DetectionOnly)
  sudo ./scripts/waf-cloudflare.sh --modsecurity --enforce  # Mode blokir penuh (On)
  ```

### 3. Deteksi & Blokir Intrusi (CrowdSec) — [`scripts/setup-crowdsec.sh`](scripts/setup-crowdsec.sh)
Memasang CrowdSec Engine + Nginx Bouncer untuk memblokir IP penyerang secara otomatis:
```bash
# Tanpa Telegram (cek log/ban lewat: sudo cscli decisions list)
sudo ./scripts/setup-crowdsec.sh

# Dengan notifikasi Telegram real-time
sudo ./scripts/setup-crowdsec.sh --telegram-token "<BOT_TOKEN>" --telegram-chat "<CHAT_ID>"
```

### 4. Backup Terenkripsi Otomatis (Restic AES-256) — [`scripts/backup-encrypted.sh`](scripts/backup-encrypted.sh)
Mem-backup MySQL (`mysqldump`), `/var/www`, `/etc/nginx`, `/etc/php`, dan `/etc/letsencrypt` dengan retensi **7 harian, 4 mingguan, 6 bulanan**:
```bash
# Backup lokal ke /var/backups/restic-repo + jadwal harian jam 02:00
sudo ./scripts/backup-encrypted.sh --init --install-cron

# Backup ke server lain via SFTP
sudo ./scripts/backup-encrypted.sh --repo "sftp:user@backup-host:/home/user/restic-repo" --init --install-cron

# Backup ke S3 / Cloudflare R2
sudo ./scripts/backup-encrypted.sh --repo "s3:https://s3.ap-southeast-1.amazonaws.com/bucket/srv" --init --install-cron
```
> **Penting:** Simpan salinan password enkripsi dari `/root/.restic_env` di tempat aman di luar server agar backup selalu bisa di-restore.

### 5. Audit Keamanan & CVE — [`scripts/security-audit.sh`](scripts/security-audit.sh)
Mengecek versi PHP 8.5 (`>= 8.5.14`), status firewall/DOCKER-USER, Fail2Ban, CrowdSec, port terbuka, masa aktif SSL, `composer audit`, `npm audit`, serta audit sistem Lynis:
```bash
sudo ./scripts/security-audit.sh
sudo ./scripts/security-audit.sh --no-lynis   # Audit cepat tanpa Lynis
```

---

## Lokasi File Penting

| Komponen | Lokasi File |
| --- | --- |
| Kredensial instalasi | `~/.server_credentials` (`chmod 600`) |
| Hardening PHP 8.5-FPM | `/etc/php/8.5/fpm/conf.d/99-security.ini` |
| Hardening Nginx | `/etc/nginx/conf.d/99-security.conf` & `/etc/nginx/snippets/security-headers.conf` |
| Hardening MySQL | `/etc/mysql/mysql.conf.d/99-security.cnf` |
| Hardening Docker & UFW | `/etc/docker/daemon.json` & `/etc/ufw/after.rules` |
| Jail Fail2Ban | `/etc/fail2ban/jail.d/server-hardening.local` |
| Password Enkripsi Restic | `/root/.restic_env` (`chmod 600`) |

> **Catatan Laravel / `proc_open`:** Pada mode `server` (`native`/`full`), fungsi berbahaya (`exec`, `shell_exec`, `system`, `proc_open`, dll.) dinonaktifkan di PHP-FPM. Jika aplikasi membutuhkannya, sesuaikan `disable_functions` di `/etc/php/8.5/fpm/conf.d/99-security.ini` lalu jalankan `sudo systemctl reload php8.5-fpm`.
