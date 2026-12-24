#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Server Security Audit & Dependency CVE Scanner
# Mengecek versi PHP 8.5 (CVE), port terbuka, status firewall/IDS, SSL expiry,
# Lynis OS hardening score, serta composer audit / npm audit di /var/www.
# ==============================================================================

MIN_SAFE_PHP="8.5.14"
WEB_ROOT="/var/www"
RUN_LYNIS="true"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log_section() { echo -e "\n${BLUE}=== $* ===${NC}"; }
log_ok()      { echo -e "${GREEN}[OK]${NC} $*"; }
log_warn()    { echo -e "${YELLOW}[WARN]${NC} $*"; }
log_err()     { echo -e "${RED}[ALERT]${NC} $*"; }

usage() {
  cat << EOF
Usage: ./scripts/security-audit.sh [OPTIONS]

Options:
  --no-lynis    Lewati audit Lynis OS
  -h, --help    Tampilkan bantuan
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --no-lynis) RUN_LYNIS="false"; shift ;;
    -h|--help)  usage; exit 0 ;;
    *)          echo "Opsi tidak dikenal: $1"; usage; exit 1 ;;
  esac
done

SUDO=""
[[ "$EUID" -ne 0 ]] && SUDO="sudo"

log_section "1. PHP 8.5 CVE Check"
if command -v php >/dev/null 2>&1; then
  PHP_VER="$(php -r 'echo PHP_VERSION;')"
  if dpkg --compare-versions "$PHP_VER" ge "$MIN_SAFE_PHP"; then
    log_ok "PHP ${PHP_VER} >= ${MIN_SAFE_PHP} (terpatch terhadap CVE kritikal 2026)."
  else
    log_err "PHP ${PHP_VER} < ${MIN_SAFE_PHP}! Segera jalankan: sudo apt update && sudo apt upgrade"
  fi
else
  if command -v docker >/dev/null 2>&1; then
    log_info "PHP CLI native tidak terpasang (mode Docker / Hybrid Reverse Proxy)."
  else
    log_warn "PHP CLI tidak ditemukan."
  fi
fi

log_section "2. Firewall & Intrusion Prevention Status"
if command -v ufw >/dev/null 2>&1; then
  $SUDO ufw status | head -n 15
else
  log_warn "UFW tidak terpasang."
fi

if systemctl is-active --quiet fail2ban 2>/dev/null; then
  log_ok "Fail2Ban aktif."
else
  log_warn "Fail2Ban tidak aktif."
fi

if systemctl is-active --quiet crowdsec 2>/dev/null; then
  log_ok "CrowdSec aktif."
else
  log_info "CrowdSec belum terpasang / tidak aktif."
fi

log_section "3. Listening Ports & Docker Firewall Guard"
ss -tulnp 2>/dev/null || netstat -tulnp 2>/dev/null || true

if command -v docker >/dev/null 2>&1; then
  echo ""
  if grep -q "BEGIN UFW AND DOCKER" /etc/ufw/after.rules 2>/dev/null; then
    log_ok "Proteksi UFW DOCKER-USER aktif di /etc/ufw/after.rules."
  else
    log_warn "Docker terpasang tetapi proteksi DOCKER-USER belum ada di /etc/ufw/after.rules!"
  fi
  docker_exposed="$($SUDO docker ps --format '{{.Names}}: {{.Ports}}' 2>/dev/null | grep '0.0.0.0:' || true)"
  if [[ -n "$docker_exposed" ]]; then
    log_warn "Container berikut bind ke 0.0.0.0 (pertimbangkan bind ke 127.0.0.1 di mode hybrid):"
    echo "$docker_exposed"
  else
    log_ok "Tidak ada container Docker yang terekspos langsung ke 0.0.0.0."
  fi
fi

log_section "4. SSL Certificate Expiry (Let's Encrypt)"
if [[ -d /etc/letsencrypt/live ]]; then
  for cert in /etc/letsencrypt/live/*/fullchain.pem; do
    [[ -f "$cert" ]] || continue
    domain="$(basename "$(dirname "$cert")")"
    end_date="$(openssl x509 -enddate -noout -in "$cert" | cut -d= -f2)"
    echo "  - ${domain}: expires ${end_date}"
  done
else
  log_info "Tidak ada sertifikat Let's Encrypt di /etc/letsencrypt/live."
fi

log_section "5. Project Dependency CVE Audit (Composer & NPM)"
if [[ -d "$WEB_ROOT" ]]; then
  while IFS= read -r lockfile; do
    proj_dir="$(dirname "$lockfile")"
    echo "  -> Memeriksa Composer di ${proj_dir}"
    if command -v composer >/dev/null 2>&1; then
      (cd "$proj_dir" && composer audit --no-interaction) || log_warn "Ditemukan advisory Composer di ${proj_dir}"
    fi
  done < <(find "$WEB_ROOT" -maxdepth 3 -name "composer.lock" 2>/dev/null)

  while IFS= read -r pkglock; do
    proj_dir="$(dirname "$pkglock")"
    echo "  -> Memeriksa NPM di ${proj_dir}"
    if command -v npm >/dev/null 2>&1; then
      (cd "$proj_dir" && npm audit --omit=dev) || log_warn "Ditemukan kerentanan NPM di ${proj_dir}"
    fi
  done < <(find "$WEB_ROOT" -maxdepth 3 -name "package-lock.json" 2>/dev/null)
fi

if [[ "$RUN_LYNIS" == "true" ]]; then
  log_section "6. Lynis System Security Audit"
  if ! command -v lynis >/dev/null 2>&1; then
    log_info "Memasang lynis..."
    $SUDO apt-get update && $SUDO apt-get install -y lynis
  fi
  $SUDO lynis audit system --quick --quiet || true
  if [[ -f /var/log/lynis.log ]]; then
    grep -E "Hardening index|Warning:|Suggestion:" /var/log/lynis-report.dat 2>/dev/null | head -n 20 || true
  fi
fi

echo -e "\n${GREEN}Audit keamanan selesai.${NC}"
