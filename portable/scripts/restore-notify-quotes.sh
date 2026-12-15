#!/bin/sh
set -eu

# Idempotent, fail-closed restore script for Notify PDF documents (notify-quotes.tar.gz).
# Runs inside the ms-eventomax-notify image as root solely to match appuser:appgroup UID/GID.
# - Verifies SHA-256 against SHA256SUMS.
# - Validates every tar entry path and file type BEFORE extraction (no traversal, no links).
# - Never prints archive filenames (protects potential PII).
# - Refuses to overwrite a non-empty target directory without a valid marker.

BACKUP_DIR="${BACKUP_MOUNT_DIR:-/backup}"
ARCHIVE_FILE="${BACKUP_DIR}/notify-quotes.tar.gz"
SUMS_FILE="${BACKUP_DIR}/SHA256SUMS"
TARGET_DIR="${NOTIFY_QUOTES_DIR:-/data/quotes}"
MARKER_FILE="${TARGET_DIR}/.eventomax-notify-restore-v1.done"

if [ ! -f "$ARCHIVE_FILE" ] || [ ! -f "$SUMS_FILE" ]; then
  echo "[notify-restore] ERROR: Required backup files not found in ${BACKUP_DIR} (need notify-quotes.tar.gz and SHA256SUMS)." >&2
  exit 1
fi

# 1. Mandatory SHA-256 verification.
EXPECTED_SHA="$(awk '$2 == "notify-quotes.tar.gz" || $2 == "*notify-quotes.tar.gz" { print tolower($1) }' "$SUMS_FILE" | head -n 1)"
if [ -z "$EXPECTED_SHA" ]; then
  echo "[notify-restore] ERROR: notify-quotes.tar.gz entry not found in ${SUMS_FILE}." >&2
  exit 1
fi

ACTUAL_SHA="$(sha256sum "$ARCHIVE_FILE" | awk '{ print tolower($1) }')"
if [ "$ACTUAL_SHA" != "$EXPECTED_SHA" ]; then
  echo "[notify-restore] ERROR: SHA-256 mismatch for notify-quotes.tar.gz (expected=${EXPECTED_SHA}, actual=${ACTUAL_SHA})." >&2
  exit 1
fi
echo "[notify-restore] SHA-256 verified for notify-quotes.tar.gz (${ACTUAL_SHA})."

mkdir -p "$TARGET_DIR"

# 2. Check marker (idempotency).
if [ -f "$MARKER_FILE" ]; then
  RECORDED_SHA="$(tr -d '\r\n' < "$MARKER_FILE")"
  if [ -n "$RECORDED_SHA" ]; then
    echo "[notify-restore] Valid restore marker present (sha256=${RECORDED_SHA}). Skipping restore to preserve local documents."
    exit 0
  else
    echo "[notify-restore] ERROR: Marker file exists but is empty. Aborting." >&2
    exit 1
  fi
fi

# 3. Fail closed if target directory is non-empty without a valid marker.
if [ -n "$(find "$TARGET_DIR" -mindepth 1 -print -quit)" ]; then
  echo "[notify-restore] ERROR: Target directory ${TARGET_DIR} is non-empty without a valid restore marker. Refusing to overwrite." >&2
  exit 1
fi

# 4. Pre-extraction tar path & entry-type safety validation (never echoes filenames).
ENTRY_COUNT=0
PDF_COUNT=0
while IFS= read -r line; do
  mode="$(printf '%s' "$line" | awk '{ print $1 }')"
  type_char="$(printf '%s' "$mode" | cut -c1)"
  case "$type_char" in
    -|d)
      ;;
    *)
      echo "[notify-restore] ERROR: Unsupported tar entry type '${type_char}' (symlinks/hardlinks/devices are forbidden)." >&2
      exit 1
      ;;
  esac
done <<EOF
$(tar -tvzf "$ARCHIVE_FILE")
EOF

while IFS= read -r entry; do
  [ -z "$entry" ] && continue
  ENTRY_COUNT=$((ENTRY_COUNT + 1))
  case "$entry" in
    /*|../*|*/../*|*/..|..)
      echo "[notify-restore] ERROR: Unsafe path detected in archive (absolute or path traversal)." >&2
      exit 1
      ;;
  esac
  case "$entry" in
    *.pdf|*.PDF)
      PDF_COUNT=$((PDF_COUNT + 1))
      ;;
  esac
done <<EOF
$(tar -tzf "$ARCHIVE_FILE")
EOF

if [ "$ENTRY_COUNT" -eq 0 ] || [ "$PDF_COUNT" -eq 0 ]; then
  echo "[notify-restore] ERROR: Archive validation failed (entries=${ENTRY_COUNT}, pdfs=${PDF_COUNT})." >&2
  exit 1
fi
echo "[notify-restore] Archive pre-validation passed (entries=${ENTRY_COUNT}, pdf_files=${PDF_COUNT})."

# 5. Extract safely preserving relative directory layout, without original numeric ownership.
tar -xzf "$ARCHIVE_FILE" -C "$TARGET_DIR" --no-same-owner --no-same-permissions

# 6. Align ownership and permissions to ms-eventomax-notify runtime user (appuser:appgroup).
chown -R appuser:appgroup "$TARGET_DIR"
find "$TARGET_DIR" -type d -exec chmod 750 {} +
find "$TARGET_DIR" -type f -exec chmod 640 {} +

# 7. Verify extracted PDF count matches pre-validation.
EXTRACTED_PDFS="$(find "$TARGET_DIR" -type f \( -iname '*.pdf' \) | wc -l | tr -d ' ')"
if [ "$EXTRACTED_PDFS" != "$PDF_COUNT" ]; then
  echo "[notify-restore] ERROR: Extracted PDF count (${EXTRACTED_PDFS}) does not match expected (${PDF_COUNT})." >&2
  exit 1
fi

# 8. Write marker ONLY after full validation and permission alignment.
printf '%s\n' "$ACTUAL_SHA" > "$MARKER_FILE"
chown appuser:appgroup "$MARKER_FILE"
chmod 640 "$MARKER_FILE"

echo "[notify-restore] Restored ${EXTRACTED_PDFS} PDF document(s) and created restore marker."
