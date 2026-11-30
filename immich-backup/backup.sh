#!/usr/bin/env bash
set -Eeuo pipefail

export TZ="${TZ:-Asia/Tokyo}"
export PATH="${PATH:-/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin}"

RCLONE_BIN="${RCLONE_BIN:-/usr/bin/rclone}"

BACKUP_NAME="${BACKUP_NAME:-Immich backup}"
BACKUP_TARGETS="${BACKUP_TARGETS:-}"
BACKUP_TEST_SOURCE="${BACKUP_TEST_SOURCE:-}"
BACKUP_TEST_DEST="${BACKUP_TEST_DEST:-}"
BACKUP_PROD_SOURCE="${BACKUP_PROD_SOURCE:-}"
BACKUP_PROD_DEST="${BACKUP_PROD_DEST:-}"
BACKUP_BACKUPS_SOURCE="${BACKUP_BACKUPS_SOURCE:-}"
BACKUP_BACKUPS_DEST="${BACKUP_BACKUPS_DEST:-}"
BACKUP_UPLOAD_SOURCE="${BACKUP_UPLOAD_SOURCE:-}"
BACKUP_UPLOAD_DEST="${BACKUP_UPLOAD_DEST:-}"
BACKUP_PROFILE_SOURCE="${BACKUP_PROFILE_SOURCE:-}"
BACKUP_PROFILE_DEST="${BACKUP_PROFILE_DEST:-}"
BACKUP_DELETED_RETENTION_DAYS="${BACKUP_DELETED_RETENTION_DAYS:-14}"
BACKUP_RUN_DATE="$(date '+%Y-%m-%d')"

# macOS が作る .DS_Store と ._*（AppleDouble）は送らない。
# 同期先にすでにあるものは消さない（--delete-excluded は付けない）。
RCLONE_FLAGS=(
  --verbose
  --delete-after
  --exclude .DS_Store
  --exclude '._*'
)

log() {
  printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S %Z')" "$*"
}

# 同期で消える・上書きされるファイルを、削除せずに <deleted_dir>/<実行日> へ移す。
# deleted_dir が空なら、従来どおり同期先から削除する。
sync_path() {
  local source_path="$1"
  local dest_path="$2"
  local deleted_dir="${3:-}"
  local flags=("${RCLONE_FLAGS[@]}")

  if [[ ! -d "${source_path}" ]]; then
    log "ERROR: source directory does not exist: ${source_path}"
    return 1
  fi

  if [[ -n "${deleted_dir}" ]]; then
    flags+=(--backup-dir "${deleted_dir}/${BACKUP_RUN_DATE}")
    log "Deleted or replaced files go to: ${deleted_dir}/${BACKUP_RUN_DATE}"
  fi

  log "Sync start: ${source_path} -> ${dest_path}"
  "${RCLONE_BIN}" sync "${source_path}" "${dest_path}" "${flags[@]}"
  log "Sync done: ${source_path} -> ${dest_path}"
}

# <deleted_dir> 直下の YYYY-MM-DD フォルダのうち、保持日数より古いものを消す。
purge_old_deleted_dirs() {
  local deleted_dir="$1"
  local cutoff name

  cutoff="$(date -d "@$(( $(date +%s) - BACKUP_DELETED_RETENTION_DAYS * 86400 ))" '+%Y-%m-%d')"

  while IFS= read -r name; do
    name="${name%/}"
    [[ "${name}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || continue
    if [[ "${name}" < "${cutoff}" ]]; then
      log "Purge old deleted files: ${deleted_dir}/${name}"
      "${RCLONE_BIN}" purge "${deleted_dir}/${name}"
    fi
  done < <("${RCLONE_BIN}" lsf --dirs-only "${deleted_dir}" 2>/dev/null || true)
}

finish() {
  local status="${1:-$?}"

  if [[ ${status} -eq 0 ]]; then
    log "${BACKUP_NAME} backup finished successfully"
  else
    log "${BACKUP_NAME} backup failed with exit code ${status}"
  fi
}
trap finish EXIT

# 同期先（と *_DELETED_DIR）のリモートが環境変数で設定されているかを確かめる。
validate_rclone_env() {
  local missing=0
  local remotes target key var path remote

  remotes="$("${RCLONE_BIN}" listremotes 2>/dev/null || true)"

  IFS=',' read -ra targets <<< "${BACKUP_TARGETS}"
  for target in "${targets[@]}"; do
    key="$(target_key "${target}")"
    for var in "BACKUP_${key}_DEST" "BACKUP_${key}_DELETED_DIR"; do
      path="${!var:-}"
      [[ -n "${path}" ]] || continue
      if [[ "${path}" != *:* ]]; then
        log "ERROR: ${var} must be a rclone remote path (remote:path): ${path}"
        missing=1
        continue
      fi
      remote="${path%%:*}:"
      if ! grep -qxF "${remote}" <<< "${remotes}"; then
        log "ERROR: rclone remote is not configured: ${remote} (${var})"
        missing=1
      fi
    done
  done

  return "${missing}"
}

validate_required_env() {
  local label="$1"
  local missing=0
  shift

  for name in "$@"; do
    if [[ -z "${!name:-}" ]]; then
      log "ERROR: required ${label} environment variable is not set: ${name}"
      missing=1
    fi
  done

  return "${missing}"
}

target_key() {
  local target="$1"

  printf '%s' "${target}" | tr '[:lower:]-' '[:upper:]_'
}

validate_target_name() {
  local target="$1"

  case "${target}" in
    "" | *[!A-Za-z0-9_-]*)
      log "ERROR: invalid backup target name: ${target}"
      return 1
      ;;
  esac
}

validate_target_env() {
  local target="$1"
  local key

  validate_target_name "${target}" || return 1
  key="$(target_key "${target}")"
  validate_required_env "${target} backup" "BACKUP_${key}_SOURCE" "BACKUP_${key}_DEST"
}

validate_backup_env() {
  local missing=0
  local target

  if [[ ! "${BACKUP_DELETED_RETENTION_DAYS}" =~ ^[1-9][0-9]*$ ]]; then
    log "ERROR: BACKUP_DELETED_RETENTION_DAYS must be a positive integer: ${BACKUP_DELETED_RETENTION_DAYS}"
    missing=1
  fi

  if [[ -z "${BACKUP_TARGETS//[[:space:],]/}" ]]; then
    log "ERROR: BACKUP_TARGETS must include at least one target"
    return 1
  fi

  IFS=',' read -ra targets <<< "${BACKUP_TARGETS}"
  for target in "${targets[@]}"; do
    validate_target_env "${target}" || missing=1
  done

  return "${missing}"
}

sync_target_path() {
  local target="$1"
  local key source_var dest_var deleted_var

  key="$(target_key "${target}")"
  source_var="BACKUP_${key}_SOURCE"
  dest_var="BACKUP_${key}_DEST"
  deleted_var="BACKUP_${key}_DELETED_DIR"

  sync_path "${!source_var}" "${!dest_var}" "${!deleted_var:-}"

  if [[ -n "${!deleted_var:-}" ]]; then
    purge_old_deleted_dirs "${!deleted_var}"
  fi
}

sync_targets() {
  local target

  IFS=',' read -ra targets <<< "${BACKUP_TARGETS}"
  for target in "${targets[@]}"; do
    sync_target_path "${target}"
  done
}

# 前の回がまだ動いているとき（初回の大量アップロードが翌晩まで続いたときなど）は、
# 同じ同期先へ二重に送らないよう、この回を実行しない。
# 前の回が異常終了してロックが残ったときは、記録された PID が生きていなければ引き継ぐ。
BACKUP_LOCK_FILE="${BACKUP_LOCK_FILE:-/tmp/immich-backup.pid}"
if ! ( set -o noclobber; echo "$$" > "${BACKUP_LOCK_FILE}" ) 2>/dev/null; then
  lock_pid="$(cat "${BACKUP_LOCK_FILE}" 2>/dev/null || true)"
  if [[ -n "${lock_pid}" ]] && kill -0 "${lock_pid}" 2>/dev/null; then
    trap - EXIT
    log "${BACKUP_NAME} backup skipped: previous run (PID ${lock_pid}) is still in progress"
    exit 0
  fi
  echo "$$" > "${BACKUP_LOCK_FILE}"
fi
trap 'rc=$?; rm -f "${BACKUP_LOCK_FILE}"; finish "${rc}"' EXIT

log "${BACKUP_NAME} backup started"
validate_backup_env
validate_rclone_env

sync_targets
