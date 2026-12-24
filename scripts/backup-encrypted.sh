#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Encrypted Off-Site/Local Backup Script (Restic AES-256 + MySQL Dump)
# Menyimpan backup terenkripsi untuk /var/www, /etc/nginx, /etc/php, & MySQL.
# ==============================================================================

RESTIC_REPO="/var/backups/restic-repo"
RESTIC_ENV_FILE="/root/.restic_env"
DUMP_DIR="/var/backups/mysql-dumps"
DO_INIT="false"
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
Usage: ./scripts/backup-encrypted.sh [OPTIONS]

Options:
  --repo <target>       Target repository restic (lokal atau s3:https://..., default: ${RESTIC_REPO})
  --init                Inisialisasi repository restic baru & buat password enkripsi otomatis
  --install-cron        Pasang cron job backup harian jam 02:00
  -h, --help            Tampilkan bantuan

Examples:
  sudo ./scripts/backup-encrypted.sh --init --install-cron
  sudo ./scripts/backup-encrypted.sh --repo s3:https://s3.ap-southeast-1.amazonaws.com/my-bucket/srv --init
EOF
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --repo)         RESTIC_REPO="${2:-}"; shift 2 ;;
      --init)         DO_INIT="true"; shift ;;
      --install-cron) INSTALL_CRON="true"; shift ;;
      -h|--help)      usage; exit 0 ;;
      *)              log_err "Opsi tidak dikenal: $1"; usage; exit 1 ;;
    esac
  done
}

require_root() {
  if [[ "$EUID" -ne 0 ]]; then
    log_err "Jalankan script backup ini dengan sudo/root agar dapat membaca database & konfigurasi sistem."
    exit 1
  fi
}

ensure_restic() {
  if ! command -v restic >/dev/null 2>&1; then
    log_info "Memasang restic..."
    apt-get update
    apt-get install -y restic
  fi
}

load_or_init_env() {
  if [[ -f "$RESTIC_ENV_FILE" ]]; then
    # shellcheck disable=SC1090
    source "$RESTIC_ENV_FILE"
  fi

  if [[ "$DO_INIT" == "true" ]]; then
    if [[ ! -f "$RESTIC_ENV_FILE" ]]; then
      local gen_pass
      gen_pass="$(openssl rand -base64 32 | tr -dc 'A-Za-z0-9' | head -c 32)"
      cat << EOF > "$RESTIC_ENV_FILE"
export RESTIC_REPOSITORY="${RESTIC_REPO}"
export RESTIC_PASSWORD="${gen_pass}"
# Untuk S3 / Cloudflare R2, isi kredensial di bawah ini:
# export AWS_ACCESS_KEY_ID=""
# export AWS_SECRET_ACCESS_KEY=""
EOF
      chmod 600 "$RESTIC_ENV_FILE"
      log_ok "Password enkripsi Restic dibuat di ${RESTIC_ENV_FILE} (SIMPAN SALINANNYA DI TEMPAT AMAN!)."
    fi
    # shellcheck disable=SC1090
    source "$RESTIC_ENV_FILE"

    if [[ "$RESTIC_REPOSITORY" == /* ]]; then
      mkdir -p "$RESTIC_REPOSITORY"
      chmod 700 "$RESTIC_REPOSITORY"
    fi

    restic snapshots >/dev/null 2>&1 || restic init
  fi

  if [[ -z "${RESTIC_PASSWORD:-}" || -z "${RESTIC_REPOSITORY:-}" ]]; then
    log_err "RESTIC_REPOSITORY / RESTIC_PASSWORD belum diset. Jalankan dengan '--init' terlebih dahulu."
    exit 1
  fi
}

run_backup() {
  mkdir -p "$DUMP_DIR"
  chmod 700 "$DUMP_DIR"

  if command -v mysqldump >/dev/null 2>&1; then
    log_info "Membuat dump konsisten MySQL..."
    local dump_file="${DUMP_DIR}/all-databases.sql.gz"
    if mysqldump --single-transaction --routines --triggers --all-databases 2>/dev/null | gzip > "$dump_file"; then
      chmod 600 "$dump_file"
    else
      log_warn "mysqldump tanpa password gagal; pastikan /root/.my.cnf disiapkan untuk autentikasi backup MySQL."
      rm -f "$dump_file"
    fi
  fi

  local targets=()
  for dir in /var/www /etc/nginx /etc/php /etc/letsencrypt "$DUMP_DIR"; do
    [[ -d "$dir" ]] && targets+=("$dir")
  done

  log_info "Menjalankan backup terenkripsi ke ${RESTIC_REPOSITORY}..."
  restic backup "${targets[@]}" \
    --exclude="*/node_modules" \
    --exclude="*/vendor" \
    --exclude="*.log"

  log_info "Menerapkan retensi snapshot (7 harian, 4 mingguan, 6 bulanan)..."
  restic forget --prune --keep-daily 7 --keep-weekly 4 --keep-monthly 6
  log_ok "Backup terenkripsi selesai!"
}

install_cron() {
  if [[ "$INSTALL_CRON" != "true" ]]; then
    return
  fi

  local script_path
  script_path="$(readlink -f "$0")"
  echo "0 2 * * * root ${script_path} >/var/log/restic-backup.log 2>&1" > /etc/cron.d/restic-encrypted-backup
  log_ok "Cron backup harian (02:00) dipasang di /etc/cron.d/restic-encrypted-backup."
}

main() {
  parse_args "$@"
  require_root
  ensure_restic
  load_or_init_env
  run_backup
  install_cron
}

main "$@"
