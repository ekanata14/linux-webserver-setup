#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Isolated Site / Vhost Provisioner (PHP 8.5 FPM Pool + Deploy User + Nginx)
# Memisahkan user OS, PHP-FPM pool, open_basedir, dan vhost untuk tiap aplikasi.
# ==============================================================================

PHP_SERIES="8.5"
DOMAIN=""
EMAIL=""
WEB_BASE="/var/www"
DOC_SUBDIR="public" # Default Laravel/modern framework; gunakan "." jika root langsung
DEPLOY_USER=""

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
Usage: ./scripts/add-site.sh --domain <domain> [OPTIONS]

Options:
  --domain <domain>       Nama domain (wajib), misal: app.example.com
  --user <username>       Nama deploy user (default: otomatis dari domain)
  --doc-root <subdir>     Subdirektori public (default: public; pakai "." untuk root)
  --email <email>         Email untuk aktivasi SSL Let's Encrypt (Certbot)
  -h, --help              Tampilkan bantuan

Example:
  sudo ./scripts/add-site.sh --domain api.example.com --email admin@example.com
EOF
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --domain)   DOMAIN="${2:-}"; shift 2 ;;
      --user)     DEPLOY_USER="${2:-}"; shift 2 ;;
      --doc-root) DOC_SUBDIR="${2:-}"; shift 2 ;;
      --email)    EMAIL="${2:-}"; shift 2 ;;
      -h|--help)  usage; exit 0 ;;
      *)          log_err "Opsi tidak dikenal: $1"; usage; exit 1 ;;
    esac
  done

  if [[ -z "$DOMAIN" ]] || ! [[ "$DOMAIN" =~ ^[a-zA-Z0-9.-]+$ ]]; then
    log_err "Domain wajib diisi dan hanya boleh berisi huruf, angka, titik, atau tanda hubung."
    exit 1
  fi

  SLUG="$(echo "$DOMAIN" | tr '.-' '_' | tr '[:upper:]' '[:lower:]' | cut -c1-24)"
  if [[ -z "$DEPLOY_USER" ]]; then
    DEPLOY_USER="site_${SLUG}"
  fi
}

require_root() {
  if [[ "$EUID" -ne 0 ]]; then
    SUDO="sudo"
    sudo -v
  else
    SUDO=""
  fi
}

create_deploy_user() {
  if id "$DEPLOY_USER" >/dev/null 2>&1; then
    log_info "User '$DEPLOY_USER' sudah ada, melewati pembuatan user."
  else
    log_info "Membuat isolated deploy user '$DEPLOY_USER'..."
    $SUDO useradd -m -s /bin/bash "$DEPLOY_USER"
    $SUDO usermod -aG www-data "$DEPLOY_USER"
  fi
}

setup_directories() {
  SITE_ROOT="${WEB_BASE}/${DOMAIN}"
  if [[ "$DOC_SUBDIR" == "." ]]; then
    PUBLIC_ROOT="${SITE_ROOT}"
  else
    PUBLIC_ROOT="${SITE_ROOT}/${DOC_SUBDIR}"
  fi

  log_info "Menyiapkan direktori ${PUBLIC_ROOT}..."
  $SUDO mkdir -p "$PUBLIC_ROOT"
  if [[ ! -f "${PUBLIC_ROOT}/index.php" && ! -f "${PUBLIC_ROOT}/index.html" ]]; then
    echo "<?php echo 'Isolated PHP ' . PHP_VERSION . ' site ready.';" | $SUDO tee "${PUBLIC_ROOT}/index.php" >/dev/null
  fi

  $SUDO chown -R "${DEPLOY_USER}:www-data" "$SITE_ROOT"
  $SUDO find "$SITE_ROOT" -type d -exec chmod 750 {} +
  $SUDO find "$SITE_ROOT" -type f -exec chmod 640 {} +
}

configure_fpm_pool() {
  local pool_file="/etc/php/${PHP_SERIES}/fpm/pool.d/${SLUG}.conf"
  local sock_path="/run/php/php${PHP_SERIES}-fpm-${SLUG}.sock"

  log_info "Membuat isolated PHP ${PHP_SERIES}-FPM pool di ${pool_file}..."
  $SUDO tee "$pool_file" > /dev/null << EOF
[${SLUG}]
user = ${DEPLOY_USER}
group = www-data
listen = ${sock_path}
listen.owner = www-data
listen.group = www-data
listen.mode = 0660

pm = dynamic
pm.max_children = 10
pm.start_servers = 2
pm.min_spare_servers = 1
pm.max_spare_servers = 3
pm.max_requests = 500

; Isolasi filesystem & fungsi berbahaya per aplikasi
php_admin_value[open_basedir] = ${SITE_ROOT}:/tmp:/usr/share/php
php_admin_value[disable_functions] = exec,passthru,shell_exec,system,proc_open,popen,show_source,pcntl_exec
php_admin_flag[allow_url_include] = off
php_admin_flag[expose_php] = off
EOF

  $SUDO php-fpm${PHP_SERIES} -t
  $SUDO systemctl reload "php${PHP_SERIES}-fpm"
}

configure_nginx_vhost() {
  local vhost="/etc/nginx/sites-available/${DOMAIN}"
  local sock_path="/run/php/php${PHP_SERIES}-fpm-${SLUG}.sock"

  log_info "Membuat Nginx vhost di ${vhost}..."
  $SUDO tee "$vhost" > /dev/null << EOF
server {
    listen 80;
    listen [::]:80;
    server_name ${DOMAIN};

    root ${PUBLIC_ROOT};
    index index.php index.html;

    include snippets/security-headers.conf;

    access_log /var/log/nginx/${DOMAIN}-access.log;
    error_log  /var/log/nginx/${DOMAIN}-error.log;

    location / {
        limit_req zone=general_limit burst=60 nodelay;
        try_files \$uri \$uri/ /index.php?\$query_string;
    }

    location ~ /\.(?!well-known).* {
        deny all;
        access_log off;
        log_not_found off;
    }

    location ~* (\.(env|git|sql|bak|log|ini|sh|yml|yaml)|composer\.(json|lock)|package(-lock)?\.json)$ {
        deny all;
        access_log off;
        log_not_found off;
    }

    location ~* /(?:uploads|files|storage)/.*\.php$ {
        deny all;
    }

    location ~ \.php$ {
        try_files \$uri =404;
        include snippets/fastcgi-php.conf;
        fastcgi_pass unix:${sock_path};
        fastcgi_keep_conn off;
    }
}
EOF

  $SUDO ln -sf "$vhost" "/etc/nginx/sites-enabled/${DOMAIN}"
  $SUDO nginx -t
  $SUDO systemctl reload nginx
}

setup_ssl() {
  if [[ -z "$EMAIL" ]]; then
    return
  fi

  if ! command -v certbot >/dev/null 2>&1; then
    log_warn "Certbot belum terpasang; jalankan 'sudo apt install -y certbot python3-certbot-nginx' untuk SSL."
    return
  fi

  log_info "Mengaktifkan HTTPS Let's Encrypt untuk ${DOMAIN}..."
  $SUDO certbot --nginx --non-interactive --agree-tos -m "$EMAIL" -d "$DOMAIN" --redirect || \
    log_warn "Certbot gagal (pastikan DNS A record ${DOMAIN} sudah mengarah ke IP server ini)."
}

main() {
  parse_args "$@"
  require_root
  create_deploy_user
  setup_directories
  configure_fpm_pool
  configure_nginx_vhost
  setup_ssl

  log_ok "Site '${DOMAIN}' berhasil dibuat dengan user '${DEPLOY_USER}' dan PHP-FPM pool terisolasi."
}

main "$@"
