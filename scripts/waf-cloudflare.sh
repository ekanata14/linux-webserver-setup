#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# WAF & Cloudflare Origin Lockdown Script
# 1. --cloudflare-lockdown : Mengunci UFW port 80/443 hanya untuk IP Cloudflare
#                            + memasang realip Nginx (CF-Connecting-IP)
# 2. --modsecurity         : Memasang ModSecurity v3 + OWASP CRS di Nginx
# ==============================================================================

DO_CF="false"
DO_MODSEC="false"
MODSEC_MODE="DetectionOnly" # DetectionOnly | On
INSTALL_CRON="false"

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
Usage: ./scripts/waf-cloudflare.sh [OPTIONS]

Options:
  --cloudflare-lockdown   Batasi UFW port 80/443 hanya dari IP Cloudflare + set real_ip Nginx
  --install-cron          Tambahkan cron mingguan untuk sinkronisasi ulang IP Cloudflare
  --modsecurity           Pasang ModSecurity WAF + OWASP Core Rule Set (Ubuntu stock Nginx)
  --enforce               Aktifkan blocking penuh (SecRuleEngine On); default: DetectionOnly
  -h, --help              Tampilkan bantuan

Examples:
  sudo ./scripts/waf-cloudflare.sh --cloudflare-lockdown --install-cron
  sudo ./scripts/waf-cloudflare.sh --modsecurity --enforce
EOF
}

parse_args() {
  if [[ $# -eq 0 ]]; then
    usage
    exit 1
  fi

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --cloudflare-lockdown) DO_CF="true"; shift ;;
      --install-cron)        INSTALL_CRON="true"; shift ;;
      --modsecurity)         DO_MODSEC="true"; shift ;;
      --enforce)             MODSEC_MODE="On"; shift ;;
      -h|--help)             usage; exit 0 ;;
      *)                     log_err "Opsi tidak dikenal: $1"; usage; exit 1 ;;
    esac
  done
}

require_root() {
  if [[ "$EUID" -ne 0 ]]; then
    SUDO="sudo"
    sudo -v
  else
    SUDO=""
  fi
}

apply_cloudflare_lockdown() {
  log_info "Mengambil daftar IP resmi Cloudflare (IPv4 & IPv6)..."
  local cf_v4 cf_v6
  cf_v4="$(curl -fsSL https://www.cloudflare.com/ips-v4)"
  cf_v6="$(curl -fsSL https://www.cloudflare.com/ips-v6)"

  if [[ -z "$cf_v4" ]]; then
    log_err "Gagal mengunduh daftar IPv4 Cloudflare. Dibatalkan demi mencegah salah konfigurasi firewall."
    exit 1
  fi

  # 1. Konfigurasi Nginx Real IP agar log & Fail2Ban membaca IP asli pengunjung
  local realip_conf="/etc/nginx/conf.d/cloudflare-realip.conf"
  {
    echo "# Auto-generated Cloudflare realip config"
    while IFS= read -r cidr; do
      [[ "$cidr" =~ ^[0-9./]+$ ]] && echo "set_real_ip_from ${cidr};"
    done <<< "$cf_v4"
    while IFS= read -r cidr; do
      [[ "$cidr" =~ ^[0-9a-fA-F:/]+$ ]] && echo "set_real_ip_from ${cidr};"
    done <<< "$cf_v6"
    echo "real_ip_header CF-Connecting-IP;"
  } | $SUDO tee "$realip_conf" > /dev/null

  $SUDO nginx -t
  $SUDO systemctl reload nginx

  # 2. Kunci UFW port 80 & 443 agar bypass langsung ke IP server ditolak
  if ! command -v ufw >/dev/null 2>&1; then
    log_warn "UFW tidak terpasang; melewati update aturan firewall."
    return
  fi

  log_info "Memperbarui aturan UFW agar port 80/443 hanya menerima trafik Cloudflare..."
  $SUDO ufw delete allow 'Nginx Full' >/dev/null 2>&1 || true
  $SUDO ufw delete allow 80/tcp >/dev/null 2>&1 || true
  $SUDO ufw delete allow 443/tcp >/dev/null 2>&1 || true

  # Hapus rule Cloudflare lama agar tidak menumpuk saat refresh cron
  local rule_nums
  rule_nums="$($SUDO ufw status numbered | awk '/# Cloudflare/ {gsub(/\[|\]/,"",$1); print $1}' | sort -rn)"
  for num in $rule_nums; do
    yes | $SUDO ufw delete "$num" >/dev/null 2>&1 || true
  done

  while IFS= read -r cidr; do
    [[ "$cidr" =~ ^[0-9./]+$ ]] || continue
    $SUDO ufw allow from "$cidr" to any port 80,443 proto tcp comment 'Cloudflare' >/dev/null
  done <<< "$cf_v4"

  while IFS= read -r cidr; do
    [[ "$cidr" =~ ^[0-9a-fA-F:/]+$ ]] || continue
    $SUDO ufw allow from "$cidr" to any port 80,443 proto tcp comment 'Cloudflare' >/dev/null
  done <<< "$cf_v6"

  $SUDO ufw reload >/dev/null
  log_ok "Origin lockdown Cloudflare aktif (hanya IP Cloudflare yang dapat mengakses port 80/443)."

  if [[ "$INSTALL_CRON" == "true" ]]; then
    local script_path
    script_path="$(readlink -f "$0")"
    echo "0 4 * * 0 root ${script_path} --cloudflare-lockdown >/var/log/cf-lockdown.log 2>&1" | \
      $SUDO tee /etc/cron.d/cloudflare-ufw-sync > /dev/null
    log_ok "Cron mingguan sinkronisasi IP Cloudflare dipasang di /etc/cron.d/cloudflare-ufw-sync."
  fi
}

install_modsecurity() {
  log_info "Memasang ModSecurity v3 & OWASP Core Rule Set..."
  $SUDO apt-get update
  $SUDO apt-get install -y libnginx-mod-http-modsecurity modsecurity-crs

  $SUDO mkdir -p /etc/nginx/modsec
  if [[ -f /etc/modsecurity/modsecurity.conf-recommended ]]; then
    $SUDO cp /etc/modsecurity/modsecurity.conf-recommended /etc/nginx/modsec/modsecurity.conf
  elif [[ -f /etc/modsecurity/modsecurity.conf ]]; then
    $SUDO cp /etc/modsecurity/modsecurity.conf /etc/nginx/modsec/modsecurity.conf
  else
    log_err "File konfigurasi dasar modsecurity.conf tidak ditemukan."
    exit 1
  fi

  $SUDO sed -i "s/^SecRuleEngine .*/SecRuleEngine ${MODSEC_MODE}/" /etc/nginx/modsec/modsecurity.conf

  $SUDO tee /etc/nginx/modsec/main.conf > /dev/null << 'EOF'
Include /etc/nginx/modsec/modsecurity.conf
Include /usr/share/modsecurity-crs/owasp-crs.load
EOF

  $SUDO tee /etc/nginx/conf.d/modsecurity.conf > /dev/null << 'EOF'
modsecurity on;
modsecurity_rules_file /etc/nginx/modsec/main.conf;
EOF

  $SUDO nginx -t
  $SUDO systemctl reload nginx
  log_ok "ModSecurity WAF + OWASP CRS aktif dengan mode SecRuleEngine=${MODSEC_MODE}."
  if [[ "$MODSEC_MODE" == "DetectionOnly" ]]; then
    log_warn "Saat ini mode masih DetectionOnly. Pantau /var/log/modsec_audit.log lalu jalankan ulang dengan '--modsecurity --enforce' bila siap."
  fi
}

main() {
  parse_args "$@"
  require_root
  [[ "$DO_CF" == "true" ]] && apply_cloudflare_lockdown
  [[ "$DO_MODSEC" == "true" ]] && install_modsecurity
}

main "$@"
