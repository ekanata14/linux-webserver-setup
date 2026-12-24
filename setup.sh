#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Hardened Linux Web Server & PHP 8.5 Stack Installer
# Target OS : Ubuntu 22.04 / 24.04 LTS (Server & WSL2)
# Stack     : PHP 8.5 (CVE-patched via ondrej/php), Nginx, MySQL, Composer,
#             NVM + Node.js LTS, optional phpMyAdmin, UFW, Fail2Ban,
#             Unattended-Upgrades, SSH & Kernel Hardening.
# ==============================================================================

export DEBIAN_FRONTEND=noninteractive

# --- Versions & Checksums -----------------------------------------------------
PHP_SERIES="8.5"
MIN_SAFE_PHP_VERSION="8.5.14" # Fixes 2026 critical CVEs (incl. CVE-2026-151113, 128988, 129289)
NVM_VERSION="v0.42.0"
PMA_VERSION="5.2.3"
PMA_SHA256="57881348297c4412f86c410547cf76b4d8a236574dd2c6b7d6a2beebe7fc44e3"

# --- Default Options ----------------------------------------------------------
MODE="auto"            # auto | server | wsl
INSTALL_PMA="auto"     # auto (false on server, true on wsl) | true | false
INSTALL_NVM="true"
DOMAIN=""
EMAIL=""
SSH_PORT="22"
WEB_ROOT="/var/www/html"

# --- Colors & Logging ---------------------------------------------------------
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log_info() { echo -e "${BLUE}[INFO]${NC} $*"; }
log_ok()   { echo -e "${GREEN}[OK]${NC} $*"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $*"; }
log_err()  { echo -e "${RED}[ERROR]${NC} $*" >&2; }

usage() {
  cat << EOF
Usage: ./setup.sh [OPTIONS]

Options:
  --mode <server|wsl>       Target environment (default: auto-detect)
  --with-phpmyadmin         Install phpMyAdmin ${PMA_VERSION} (protected with Basic Auth in server mode)
  --no-phpmyadmin           Skip phpMyAdmin installation
  --no-nvm                  Skip NVM & Node.js installation
  --domain <domain>         Domain name for Nginx server_name & optional Certbot HTTPS
  --email <email>           Email for Let's Encrypt Certbot (requires --domain)
  --ssh-port <port>         SSH port to allow in UFW firewall (default: 22)
  -h, --help                Show this help message

Examples:
  ./setup.sh --mode server --domain example.com --email admin@example.com
  ./setup.sh --mode wsl --with-phpmyadmin
EOF
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --mode)
        [[ -n "${2:-}" ]] || { log_err "--mode requires a value (server|wsl)"; exit 1; }
        MODE="$2"
        shift 2
        ;;
      --with-phpmyadmin)
        INSTALL_PMA="true"
        shift
        ;;
      --no-phpmyadmin)
        INSTALL_PMA="false"
        shift
        ;;
      --no-nvm)
        INSTALL_NVM="false"
        shift
        ;;
      --domain)
        [[ -n "${2:-}" ]] || { log_err "--domain requires a value"; exit 1; }
        DOMAIN="$2"
        shift 2
        ;;
      --email)
        [[ -n "${2:-}" ]] || { log_err "--email requires a value"; exit 1; }
        EMAIL="$2"
        shift 2
        ;;
      --ssh-port)
        [[ -n "${2:-}" ]] || { log_err "--ssh-port requires a value"; exit 1; }
        SSH_PORT="$2"
        shift 2
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        log_err "Unknown option: $1"
        usage
        exit 1
        ;;
    esac
  done

  if [[ "$MODE" == "auto" ]]; then
    if grep -qiE "(microsoft|wsl)" /proc/version 2>/dev/null; then
      MODE="wsl"
    else
      MODE="server"
    fi
  fi

  if [[ "$MODE" != "server" && "$MODE" != "wsl" ]]; then
    log_err "Invalid mode '$MODE'. Choose 'server' or 'wsl'."
    exit 1
  fi

  if [[ "$INSTALL_PMA" == "auto" ]]; then
    if [[ "$MODE" == "wsl" ]]; then
      INSTALL_PMA="true"
    else
      INSTALL_PMA="false"
    fi
  fi

  if ! [[ "$SSH_PORT" =~ ^[0-9]+$ ]] || (( SSH_PORT < 1 || SSH_PORT > 65535 )); then
    log_err "Invalid SSH port: $SSH_PORT"
    exit 1
  fi
}

# --- Privilege & User Detection -----------------------------------------------
setup_privileges() {
  if [[ "$EUID" -eq 0 ]]; then
    SUDO=""
    TARGET_USER="${SUDO_USER:-root}"
  else
    SUDO="sudo"
    TARGET_USER="$USER"
    sudo -v
  fi

  TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
  if [[ -z "$TARGET_HOME" || ! -d "$TARGET_HOME" ]]; then
    TARGET_HOME="$HOME"
  fi
}

gen_password() {
  # Alphanumeric 24-char secret (~142 bits entropy), safe for SQL & .env files
  openssl rand -base64 32 | tr -dc 'A-Za-z0-9' | head -c 24
}

service_restart() {
  local svc="$1"
  if command -v systemctl >/dev/null 2>&1 && systemctl is-system-running >/dev/null 2>&1; then
    $SUDO systemctl enable "$svc" >/dev/null 2>&1 || true
    $SUDO systemctl restart "$svc"
  else
    $SUDO service "$svc" restart
  fi
}

# --- 1. System Update & Prerequisites -----------------------------------------
install_prerequisites() {
  log_info "[1/9] Memperbarui sistem dan memasang paket dasar..."
  $SUDO apt-get update
  $SUDO apt-get upgrade -y
  $SUDO apt-get install -y \
    software-properties-common ca-certificates lsb-release \
    apt-transport-https gnupg curl wget unzip xz-utils git openssl apache2-utils
}

# --- 2. PHP 8.5 (CVE-Patched) & Hardening -------------------------------------
install_php() {
  log_info "[2/9] Memasang PHP ${PHP_SERIES} (PPA ondrej/php) & konfigurasi keamanan..."
  if ! grep -Rq "ondrej/php" /etc/apt/sources.list /etc/apt/sources.list.d/ 2>/dev/null; then
    $SUDO LC_ALL=C.UTF-8 add-apt-repository -y ppa:ondrej/php
  fi
  $SUDO apt-get update

  $SUDO apt-get install -y \
    "php${PHP_SERIES}-fpm" "php${PHP_SERIES}-cli" "php${PHP_SERIES}-common" \
    "php${PHP_SERIES}-mysql" "php${PHP_SERIES}-xml" "php${PHP_SERIES}-curl" \
    "php${PHP_SERIES}-zip" "php${PHP_SERIES}-mbstring" "php${PHP_SERIES}-bcmath" \
    "php${PHP_SERIES}-intl" "php${PHP_SERIES}-gd" "php${PHP_SERIES}-opcache"

  if command -v update-alternatives >/dev/null 2>&1 && [[ -x "/usr/bin/php${PHP_SERIES}" ]]; then
    $SUDO update-alternatives --set php "/usr/bin/php${PHP_SERIES}" >/dev/null 2>&1 || true
  fi

  local installed_php
  installed_php="$(php -r 'echo PHP_VERSION;')"
  if dpkg --compare-versions "$installed_php" ge "$MIN_SAFE_PHP_VERSION"; then
    log_ok "PHP ${installed_php} terpasang (>= ${MIN_SAFE_PHP_VERSION}, mencakup patch CVE kritikal terbaru)."
  else
    log_warn "PHP ${installed_php} terdeteksi (< ${MIN_SAFE_PHP_VERSION}). Jalankan 'sudo apt-get update && sudo apt-get upgrade' untuk memastikan patch CVE terbaru terpasang."
  fi

  # Hardening khusus PHP-FPM (tidak membatasi CLI agar Composer & Artisan berjalan normal)
  local fpm_sec_ini="/etc/php/${PHP_SERIES}/fpm/conf.d/99-security.ini"
  local cookie_secure="0"
  local disabled_funcs="exec,passthru,shell_exec,system,proc_open,popen,show_source,pcntl_exec"

  if [[ "$MODE" == "server" && -n "$DOMAIN" ]]; then
    cookie_secure="1"
  fi
  if [[ "$MODE" == "wsl" ]]; then
    disabled_funcs=""
  fi

  $SUDO tee "$fpm_sec_ini" > /dev/null << EOF
; Hardening PHP-FPM untuk mitigasi CVE, RCE, dan kebocoran informasi
expose_php = Off
cgi.fix_pathinfo = 0
allow_url_include = Off
enable_dl = Off

; Session Hardening
session.use_strict_mode = 1
session.cookie_httponly = 1
session.cookie_samesite = Lax
session.cookie_secure = ${cookie_secure}

; Batas Resource (Mitigasi DoS / Out-of-Memory parser CVE)
max_execution_time = 30
max_input_time = 30
memory_limit = 256M
post_max_size = 12M
upload_max_filesize = 10M
max_file_uploads = 20

; Nonaktifkan fungsi berbahaya pada web request (hapus proc_open jika app membutuhkannya)
disable_functions = ${disabled_funcs}
EOF

  service_restart "php${PHP_SERIES}-fpm"
}

# --- 3. Nginx & Hardening -----------------------------------------------------
install_nginx() {
  log_info "[3/9] Memasang dan melakukan hardening Nginx..."
  $SUDO apt-get install -y nginx

  local server_name_val="${DOMAIN:-localhost}"
  if [[ "$MODE" == "server" && -z "$DOMAIN" ]]; then
    server_name_val="_"
  fi

  # Konfigurasi global keamanan & rate limiting
  $SUDO tee /etc/nginx/conf.d/99-security.conf > /dev/null << 'EOF'
server_tokens off;

# Rate limiting untuk mencegah brute-force & L7 flood
limit_req_zone $binary_remote_addr zone=general_limit:10m rate=15r/s;
limit_req_zone $binary_remote_addr zone=auth_limit:10m rate=5r/m;

# Batas ukuran body & timeout (Mitigasi Slowloris & payload DoS)
client_max_body_size 16M;
client_body_timeout 12s;
client_header_timeout 12s;
send_timeout 10s;
EOF

  # Snippet security headers
  $SUDO tee /etc/nginx/snippets/security-headers.conf > /dev/null << 'EOF'
add_header X-Frame-Options "SAMEORIGIN" always;
add_header X-Content-Type-Options "nosniff" always;
add_header Referrer-Policy "strict-origin-when-cross-origin" always;
add_header Permissions-Policy "geolocation=(), microphone=(), camera=()" always;
# Aktifkan CSP setelah disesuaikan dengan aset/CDN aplikasi Anda:
# add_header Content-Security-Policy "default-src 'self';" always;
EOF

  local pma_block=""
  if [[ "$INSTALL_PMA" == "true" ]]; then
    if [[ "$MODE" == "server" ]]; then
      pma_block=$(cat << 'PMA_SERVER'
    # phpMyAdmin diproteksi Basic Auth + Rate Limit di mode server
    location /pma-admin {
        alias /var/www/phpmyadmin;
        index index.php;
        auth_basic "Restricted Database Admin";
        auth_basic_user_file /etc/nginx/.pma_htpasswd;
        limit_req zone=auth_limit burst=5 nodelay;

        location ~ ^/pma-admin/(.+\.php)$ {
            alias /var/www/phpmyadmin/$1;
            if (!-f $request_filename) { return 404; }
            include fastcgi_params;
            fastcgi_param SCRIPT_FILENAME $request_filename;
            fastcgi_pass unix:/run/php/php8.5-fpm.sock;
            fastcgi_keep_conn off;
        }
    }
PMA_SERVER
)
    else
      pma_block=$(cat << 'PMA_WSL'
    location /phpmyadmin {
        alias /var/www/phpmyadmin;
        index index.php;

        location ~ ^/phpmyadmin/(.+\.php)$ {
            alias /var/www/phpmyadmin/$1;
            if (!-f $request_filename) { return 404; }
            include fastcgi_params;
            fastcgi_param SCRIPT_FILENAME $request_filename;
            fastcgi_pass unix:/run/php/php8.5-fpm.sock;
            fastcgi_keep_conn off;
        }
    }
PMA_WSL
)
    fi
  fi

  $SUDO tee /etc/nginx/sites-available/default > /dev/null << EOF
server {
    listen 80 default_server;
    listen [::]:80 default_server;
    server_name ${server_name_val};

    root ${WEB_ROOT};
    index index.php index.html index.htm;

    include snippets/security-headers.conf;

    location / {
        limit_req zone=general_limit burst=60 nodelay;
        try_files \$uri \$uri/ /index.php?\$query_string;
    }

    # Blokir akses file tersembunyi (.env, .git, .htaccess) kecuali ACME challenge
    location ~ /\.(?!well-known).* {
        deny all;
        access_log off;
        log_not_found off;
    }

    # Blokir akses file konfigurasi, backup, dan dependency manifest
    location ~* (\.(env|git|sql|bak|log|ini|sh|yml|yaml)|composer\.(json|lock)|package(-lock)?\.json)$ {
        deny all;
        access_log off;
        log_not_found off;
    }

    # Cegah eksekusi PHP di direktori upload/storage
    location ~* /(?:uploads|files|storage)/.*\.php$ {
        deny all;
    }

${pma_block}

    location ~ \.php$ {
        try_files \$uri =404;
        include snippets/fastcgi-php.conf;
        fastcgi_pass unix:/run/php/php${PHP_SERIES}-fpm.sock;
        # Defense-in-depth terhadap request smuggling FastCGI (CVE-2026-129289)
        fastcgi_keep_conn off;
    }
}
EOF

  $SUDO nginx -t
  service_restart nginx
}

# --- 4. MySQL & Database Hardening --------------------------------------------
install_mysql() {
  log_info "[4/9] Memasang dan mengamankan MySQL Server..."
  $SUDO apt-get install -y mysql-server

  # Bind hanya ke localhost & matikan local_infile
  $SUDO tee /etc/mysql/mysql.conf.d/99-security.cnf > /dev/null << 'EOF'
[mysqld]
bind-address = 127.0.0.1
local_infile = 0
symbolic-links = 0
EOF

  service_restart mysql

  DB_ROOT_PASS="$(gen_password)"
  DB_APP_USER="app_user"
  DB_APP_PASS="$(gen_password)"
  DB_APP_NAME="app_db"

  # Set password root jika belum diset (aman untuk re-run)
  if $SUDO mysql -u root -e "SELECT 1;" >/dev/null 2>&1; then
    $SUDO mysql -u root << MYSQL_HARDEN
ALTER USER 'root'@'localhost' IDENTIFIED WITH caching_sha2_password BY '${DB_ROOT_PASS}';
DELETE FROM mysql.user WHERE User='';
DELETE FROM mysql.user WHERE User='root' AND Host NOT IN ('localhost', '127.0.0.1', '::1');
DROP DATABASE IF EXISTS test;
DELETE FROM mysql.db WHERE Db='test' OR Db='test\\_%';
CREATE DATABASE IF NOT EXISTS \`${DB_APP_NAME}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS '${DB_APP_USER}'@'localhost' IDENTIFIED WITH caching_sha2_password BY '${DB_APP_PASS}';
GRANT ALL PRIVILEGES ON \`${DB_APP_NAME}\`.* TO '${DB_APP_USER}'@'localhost';
FLUSH PRIVILEGES;
MYSQL_HARDEN
    MYSQL_CONFIGURED="true"
  else
    log_warn "MySQL root sudah memiliki password sebelumnya. Melewati perubahan password & pembuatan user otomatis."
    MYSQL_CONFIGURED="false"
    DB_ROOT_PASS="(sudah diset sebelumnya)"
    DB_APP_PASS="(tidak diubah)"
  fi
}

# --- 5. Composer (SHA-384 Verified) -------------------------------------------
install_composer() {
  log_info "[5/9] Memasang Composer dengan verifikasi SHA-384..."
  local expected_sig actual_sig
  expected_sig="$(curl -fsSL https://composer.github.io/installer.sig)"
  curl -fsSL https://getcomposer.org/installer -o /tmp/composer-setup.php
  actual_sig="$(php -r "echo hash_file('sha384', '/tmp/composer-setup.php');")"

  if [[ "$expected_sig" != "$actual_sig" ]]; then
    rm -f /tmp/composer-setup.php
    log_err "Verifikasi checksum Composer gagal! Instalasi dibatalkan demi keamanan."
    exit 1
  fi

  $SUDO php /tmp/composer-setup.php --install-dir=/usr/local/bin --filename=composer --quiet
  rm -f /tmp/composer-setup.php
  log_ok "Composer $(composer --version --no-ansi | awk '{print $3}') terpasang."
}

# --- 6. NVM & Node.js LTS -----------------------------------------------------
install_nvm_node() {
  if [[ "$INSTALL_NVM" != "true" ]]; then
    log_info "[6/9] Melewati instalasi NVM (--no-nvm)."
    return
  fi

  log_info "[6/9] Memasang NVM (${NVM_VERSION}) & Node.js LTS untuk user '${TARGET_USER}'..."
  local nvm_cmd
  nvm_cmd=$(cat << EOF
set -e
curl -fsSL "https://raw.githubusercontent.com/nvm-sh/nvm/${NVM_VERSION}/install.sh" | bash
export NVM_DIR="${TARGET_HOME}/.nvm"
[ -s "\$NVM_DIR/nvm.sh" ] && . "\$NVM_DIR/nvm.sh"
nvm install --lts
nvm alias default 'lts/*'
EOF
)

  if [[ "$TARGET_USER" != "$USER" && "$EUID" -eq 0 ]]; then
    su - "$TARGET_USER" -c "$nvm_cmd"
  else
    bash -c "$nvm_cmd"
  fi
}

# --- 7. phpMyAdmin (Optional, SHA-256 Verified) -------------------------------
install_phpmyadmin() {
  if [[ "$INSTALL_PMA" != "true" ]]; then
    log_info "[7/9] Melewati phpMyAdmin (disarankan nonaktif di server produksi)."
    return
  fi

  log_info "[7/9] Memasang phpMyAdmin ${PMA_VERSION} dengan verifikasi SHA-256..."
  local pma_dir="/var/www/phpmyadmin"
  local tmp_tar="/tmp/phpMyAdmin-${PMA_VERSION}-all-languages.tar.xz"

  curl -fsSL "https://files.phpmyadmin.net/phpMyAdmin/${PMA_VERSION}/phpMyAdmin-${PMA_VERSION}-all-languages.tar.xz" -o "$tmp_tar"
  echo "${PMA_SHA256}  ${tmp_tar}" | sha256sum -c -

  $SUDO rm -rf "$pma_dir"
  $SUDO mkdir -p "$pma_dir"
  $SUDO tar -xJf "$tmp_tar" --strip-components=1 -C "$pma_dir"
  rm -f "$tmp_tar"

  # Hapus folder setup bawaan agar tidak bisa disalahgunakan
  $SUDO rm -rf "${pma_dir}/setup" "${pma_dir}/examples"

  local blowfish_secret
  blowfish_secret="$(openssl rand -hex 16)" # 32 karakter hex
  $SUDO cp "${pma_dir}/config.sample.inc.php" "${pma_dir}/config.inc.php"
  $SUDO sed -i "s|\['blowfish_secret'\] = '';|\['blowfish_secret'\] = '${blowfish_secret}';|" "${pma_dir}/config.inc.php"
  echo "\$cfg['TempDir'] = '/var/lib/phpmyadmin/tmp';" | $SUDO tee -a "${pma_dir}/config.inc.php" >/dev/null

  $SUDO mkdir -p /var/lib/phpmyadmin/tmp
  $SUDO chown -R www-data:www-data /var/lib/phpmyadmin "$pma_dir"
  $SUDO chmod 750 /var/lib/phpmyadmin /var/lib/phpmyadmin/tmp

  if [[ "$MODE" == "server" ]]; then
    PMA_AUTH_USER="pmaadmin"
    PMA_AUTH_PASS="$(gen_password)"
    $SUDO htpasswd -bc /etc/nginx/.pma_htpasswd "$PMA_AUTH_USER" "$PMA_AUTH_PASS" >/dev/null 2>&1
    $SUDO chmod 640 /etc/nginx/.pma_htpasswd
    $SUDO chown root:www-data /etc/nginx/.pma_htpasswd
  fi
}

# --- 8. Permissions & Web Root ------------------------------------------------
configure_permissions() {
  log_info "[8/9] Mengatur hak akses direktori web..."
  $SUDO mkdir -p "$WEB_ROOT"

  if [[ "$MODE" == "wsl" ]]; then
    $SUDO chown -R "${TARGET_USER}:www-data" "$WEB_ROOT"
    $SUDO find "$WEB_ROOT" -type d -exec chmod 775 {} +
    $SUDO find "$WEB_ROOT" -type f -exec chmod 664 {} +
  else
    # Mode server: prinsip least privilege (hanya owner yang bisa write, bukan group/other)
    $SUDO chown -R "${TARGET_USER}:www-data" "$WEB_ROOT"
    $SUDO find "$WEB_ROOT" -type d -exec chmod 750 {} +
    $SUDO find "$WEB_ROOT" -type f -exec chmod 640 {} +
  fi

  # Pastikan TIDAK ada info.php di server produksi
  $SUDO rm -f "${WEB_ROOT}/info.php"
}

# --- 9. OS & Network Security Hardening (Server Mode) -------------------------
harden_server_os() {
  if [[ "$MODE" != "server" ]]; then
    log_info "[9/9] Mode WSL terdeteksi: melewati konfigurasi UFW, Fail2Ban, SSH & Sysctl."
    return
  fi

  log_info "[9/9] Menerapkan hardening OS, Firewall (UFW), Fail2Ban, Auto-Patch, & SSH..."

  # A. UFW Firewall
  $SUDO apt-get install -y ufw
  $SUDO ufw default deny incoming
  $SUDO ufw default allow outgoing
  $SUDO ufw allow "${SSH_PORT}/tcp" comment 'SSH'
  $SUDO ufw allow 'Nginx Full' comment 'HTTP/HTTPS'
  $SUDO ufw --force enable

  # B. Fail2Ban
  $SUDO apt-get install -y fail2ban
  $SUDO tee /etc/fail2ban/jail.d/server-hardening.local > /dev/null << EOF
[DEFAULT]
bantime = 1h
findtime = 10m
maxretry = 5

[sshd]
enabled = true
port = ${SSH_PORT}

[nginx-http-auth]
enabled = true

[nginx-botsearch]
enabled = true

[nginx-limit-req]
enabled = true
EOF
  service_restart fail2ban

  # C. Unattended-Upgrades (termasuk PPA ondrej/php agar patch CVE PHP 8.5 otomatis)
  $SUDO apt-get install -y unattended-upgrades needrestart
  echo 'unattended-upgrades unattended-upgrades/enable_auto_updates boolean true' | $SUDO debconf-set-selections
  $SUDO dpkg-reconfigure -f noninteractive unattended-upgrades

  if [[ -f /etc/apt/apt.conf.d/50unattended-upgrades ]] && ! grep -q "LP-PPA-ondrej-php" /etc/apt/apt.conf.d/50unattended-upgrades; then
    $SUDO sed -i '/Unattended-Upgrade::Allowed-Origins {/a \        "LP-PPA-ondrej-php:${distro_codename}";' /etc/apt/apt.conf.d/50unattended-upgrades
  fi

  # D. SSH Hardening (aman: cek authorized_keys sebelum matikan PasswordAuthentication)
  if [[ -d /etc/ssh/sshd_config.d ]]; then
    local disable_pw="no"
    if [[ -s "${TARGET_HOME}/.ssh/authorized_keys" || -s /root/.ssh/authorized_keys ]]; then
      disable_pw="yes"
    else
      log_warn "SSH authorized_keys belum ditemukan; PasswordAuthentication tetap diizinkan agar Anda tidak terkunci."
    fi

    $SUDO tee /etc/ssh/sshd_config.d/99-hardening.conf > /dev/null << EOF
PermitRootLogin prohibit-password
PasswordAuthentication $( [[ "$disable_pw" == "yes" ]] && echo "no" || echo "yes" )
MaxAuthTries 3
LoginGraceTime 30
X11Forwarding no
AllowAgentForwarding no
ClientAliveInterval 300
ClientAliveCountMax 2
EOF
    if $SUDO sshd -t 2>/dev/null; then
      service_restart ssh || service_restart sshd || true
    fi
  fi

  # E. Kernel Sysctl Hardening
  $SUDO tee /etc/sysctl.d/99-server-security.conf > /dev/null << 'EOF'
net.ipv4.tcp_syncookies = 1
net.ipv4.conf.all.rp_filter = 1
net.ipv4.conf.default.rp_filter = 1
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.default.accept_redirects = 0
net.ipv6.conf.all.accept_redirects = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.all.accept_source_route = 0
EOF
  $SUDO sysctl --system >/dev/null 2>&1 || true

  # F. Certbot (Let's Encrypt)
  $SUDO apt-get install -y certbot python3-certbot-nginx
  if [[ -n "$DOMAIN" && -n "$EMAIL" ]]; then
    log_info "Menjalankan Certbot HTTPS untuk ${DOMAIN}..."
    $SUDO certbot --nginx --non-interactive --agree-tos -m "$EMAIL" -d "$DOMAIN" --redirect || \
      log_warn "Certbot gagal dijalankan otomatis (pastikan DNS domain sudah mengarah ke IP server ini)."
  fi
}

# --- Save Credentials & Print Summary -----------------------------------------
save_credentials() {
  local cred_file="${TARGET_HOME}/.server_credentials"
  cat << EOF > "$cred_file"
============================================================
  SERVER & DATABASE CREDENTIALS (RAHASIA - CHMOD 600)
============================================================
Generated : $(date)
Mode      : ${MODE}
PHP       : $(php -v | head -n 1)

[ MYSQL (Bind: 127.0.0.1) ]
Root User     : root
Root Password : ${DB_ROOT_PASS}
App Database  : ${DB_APP_NAME}
App User      : ${DB_APP_USER}
App Password  : ${DB_APP_PASS}
EOF

  if [[ "$INSTALL_PMA" == "true" ]]; then
    cat << EOF >> "$cred_file"

[ PHPMYADMIN ]
URL           : http://${DOMAIN:-localhost}/$( [[ "$MODE" == "server" ]] && echo "pma-admin" || echo "phpmyadmin" )
EOF
    if [[ "$MODE" == "server" ]]; then
      cat << EOF >> "$cred_file"
Basic Auth    : ${PMA_AUTH_USER:-N/A} / ${PMA_AUTH_PASS:-N/A}
EOF
    fi
  fi

  chown "${TARGET_USER}:${TARGET_USER}" "$cred_file"
  chmod 600 "$cred_file"

  echo ""
  echo "============================================================"
  echo -e "${GREEN}Instalasi Selesai!${NC}"
  echo "============================================================"
  echo -e "Mode             : ${YELLOW}${MODE}${NC}"
  echo -e "PHP Version      : ${YELLOW}$(php -r 'echo PHP_VERSION;')${NC}"
  echo -e "Nginx            : ${YELLOW}$(nginx -v 2>&1)${NC}"
  echo -e "Composer         : ${YELLOW}$(composer --version --no-ansi | awk '{print $3}')${NC}"
  echo -e "Credentials File : ${YELLOW}${cred_file}${NC} (permission 600)"
  if [[ "$INSTALL_NVM" == "true" ]]; then
    echo -e "NVM / Node.js    : Jalankan 'source ~/.bashrc' untuk mengaktifkan nvm & node LTS"
  fi
  echo "============================================================"
}

main() {
  parse_args "$@"
  setup_privileges
  install_prerequisites
  install_php
  install_nginx
  install_mysql
  install_composer
  install_nvm_node
  install_phpmyadmin
  configure_permissions
  harden_server_os
  save_credentials
}

main "$@"
