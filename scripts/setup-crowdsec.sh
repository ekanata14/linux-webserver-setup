#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# CrowdSec IDS/IPS + Nginx Bouncer + Optional Telegram Alerting
# Memblokir IP penyerang secara otomatis berbasis threat intelligence komunitas.
# ==============================================================================

export DEBIAN_FRONTEND=noninteractive

TG_TOKEN=""
TG_CHAT_ID=""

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
Usage: ./scripts/setup-crowdsec.sh [OPTIONS]

Options:
  --telegram-token <token>    Bot token Telegram untuk notifikasi alert ban
  --telegram-chat <chat_id>   Chat ID Telegram tujuan notifikasi
  -h, --help                  Tampilkan bantuan

Example:
  sudo ./scripts/setup-crowdsec.sh --telegram-token "123:ABC" --telegram-chat "-100123456"
EOF
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --telegram-token)   TG_TOKEN="${2:-}"; shift 2 ;;
      --telegram-chat)    TG_CHAT_ID="${2:-}"; shift 2 ;;
      -h|--help)          usage; exit 0 ;;
      *)                  log_err "Opsi tidak dikenal: $1"; usage; exit 1 ;;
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

install_crowdsec() {
  log_info "Menambahkan repository resmi CrowdSec..."
  $SUDO apt-get update
  $SUDO apt-get install -y curl gnupg lsb-release
  curl -fsSL https://install.crowdsec.net | $SUDO bash

  log_info "Memasang CrowdSec engine & koleksi Nginx/Linux/SSHD..."
  $SUDO apt-get install -y crowdsec
  $SUDO cscli collections install crowdsecurity/linux || true
  $SUDO cscli collections install crowdsecurity/sshd || true
  $SUDO cscli collections install crowdsecurity/nginx || true

  log_info "Memasang crowdsec-nginx-bouncer..."
  $SUDO apt-get install -y crowdsec-nginx-bouncer

  local bouncer_conf="/etc/crowdsec/bouncers/crowdsec-nginx-bouncer.conf"
  if [[ -f "$bouncer_conf" ]] && grep -qE "^API_KEY=\s*$" "$bouncer_conf"; then
    local api_key
    api_key="$($SUDO cscli bouncers add nginx-bouncer -o raw)"
    $SUDO sed -i "s|^API_KEY=.*|API_KEY=${api_key}|" "$bouncer_conf"
  fi

  $SUDO systemctl enable crowdsec crowdsec-nginx-bouncer >/dev/null 2>&1 || true
  $SUDO systemctl restart crowdsec
  $SUDO systemctl restart crowdsec-nginx-bouncer
  $SUDO nginx -t && $SUDO systemctl reload nginx
}

configure_telegram_alerts() {
  if [[ -z "$TG_TOKEN" || -z "$TG_CHAT_ID" ]]; then
    log_info "Melewati konfigurasi Telegram alert (token/chat_id tidak diberikan)."
    return
  fi

  log_info "Mengonfigurasi notifikasi Telegram untuk CrowdSec ban alerts..."
  $SUDO tee /etc/crowdsec/notifications/http.yaml > /dev/null << EOF
type: http
name: telegram_alert
log_level: info
format: |
  {
    "chat_id": "${TG_CHAT_ID}",
    "text": "🛡️ [CrowdSec Alert] {{range . -}}{{.Type}} | IP: {{.Value}} | Reason: {{.Scenario}} | Duration: {{.Duration}}{{end}}"
  }
url: https://api.telegram.org/bot${TG_TOKEN}/sendMessage
method: POST
headers:
  Content-Type: application/json
EOF
  $SUDO chmod 600 /etc/crowdsec/notifications/http.yaml

  if [[ -f /etc/crowdsec/profiles.yaml ]] && ! grep -q "telegram_alert" /etc/crowdsec/profiles.yaml; then
    $SUDO tee -a /etc/crowdsec/profiles.yaml > /dev/null << 'EOF'

---
name: telegram_ban_alerts
filters:
  - Alert.Remediation == true && Alert.GetScope() == "Ip"
notifications:
  - telegram_alert
on_success: break
EOF
  fi

  $SUDO systemctl restart crowdsec
  log_ok "Notifikasi Telegram CrowdSec aktif."
}

main() {
  parse_args "$@"
  require_root
  install_crowdsec
  configure_telegram_alerts
  log_ok "CrowdSec & Nginx bouncer aktif! Cek status: 'sudo cscli metrics' & 'sudo cscli bouncers list'."
}

main "$@"
