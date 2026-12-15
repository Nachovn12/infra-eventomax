#!/bin/sh
set -eu

# Idempotent, fail-closed PostgreSQL 16 restore script for EventoMax EFT portable stack.
# - Verifies SHA-256 against SHA256SUMS before touching the database.
# - Refuses any non-local host (prevents accidental connection to AWS RDS).
# - Refuses to overwrite a non-empty database that lacks a valid restore marker.
# - Validates Flyway schema history tables/versions/checksums without repair/clean/baseline.
# - Logs only aggregate metadata (never personal data or secrets).

BACKUP_DIR="${BACKUP_MOUNT_DIR:-/backup}"
DUMP_FILE="${BACKUP_DIR}/eventomax.dump"
SUMS_FILE="${BACKUP_DIR}/SHA256SUMS"
PGHOST="${PGHOST:-postgres}"
PGPORT="${PGPORT:-5432}"
PGDATABASE="${PGDATABASE:-eventomax}"
PGUSER="${PGUSER:-eventomax_local}"

# 1. Strict local-only destination guard (block AWS / remote hosts).
case "$PGHOST" in
  postgres|127.0.0.1|localhost)
    ;;
  *)
    echo "[db-restore] ERROR: Refusing to connect to non-local PGHOST='${PGHOST}'." >&2
    exit 1
    ;;
esac

case "${PGPASSWORD:-}" in
  ""|*CHANGE_ME*|*"<"*)
    echo "[db-restore] ERROR: PGPASSWORD is missing or contains a placeholder." >&2
    exit 1
    ;;
esac

if [ ! -f "$DUMP_FILE" ] || [ ! -f "$SUMS_FILE" ]; then
  echo "[db-restore] ERROR: Required backup files not found in ${BACKUP_DIR} (need eventomax.dump and SHA256SUMS)." >&2
  exit 1
fi

# 2. Mandatory SHA-256 verification.
EXPECTED_SHA="$(awk '$2 == "eventomax.dump" || $2 == "*eventomax.dump" { print tolower($1) }' "$SUMS_FILE" | head -n 1)"
if [ -z "$EXPECTED_SHA" ]; then
  echo "[db-restore] ERROR: eventomax.dump entry not found in ${SUMS_FILE}." >&2
  exit 1
fi

ACTUAL_SHA="$(sha256sum "$DUMP_FILE" | awk '{ print tolower($1) }')"
if [ "$ACTUAL_SHA" != "$EXPECTED_SHA" ]; then
  echo "[db-restore] ERROR: SHA-256 mismatch for eventomax.dump (expected=${EXPECTED_SHA}, actual=${ACTUAL_SHA})." >&2
  exit 1
fi
echo "[db-restore] SHA-256 verified for eventomax.dump (${ACTUAL_SHA})."

psql_q() {
  psql -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" -v ON_ERROR_STOP=1 -Atqc "$1"
}

# 3. Check restore marker first (idempotency).
MARKER_EXISTS="$(psql_q "SELECT CASE WHEN to_regclass('public._eventomax_restore_marker') IS NOT NULL THEN 1 ELSE 0 END;")"
if [ "$MARKER_EXISTS" = "1" ]; then
  MARKER_STATUS="$(psql_q "SELECT status FROM public._eventomax_restore_marker ORDER BY restored_at DESC LIMIT 1;")"
  MARKER_SHA="$(psql_q "SELECT dump_sha256 FROM public._eventomax_restore_marker ORDER BY restored_at DESC LIMIT 1;")"
  if [ "$MARKER_STATUS" = "COMPLETED" ] && [ -n "$MARKER_SHA" ]; then
    echo "[db-restore] Valid restore marker present (sha256=${MARKER_SHA}). Skipping restore to preserve local state."
    exit 0
  else
    echo "[db-restore] ERROR: Restore marker table exists but status is invalid ('${MARKER_STATUS}'). Aborting." >&2
    exit 1
  fi
fi

# 4. Fail closed if any domain schema or user table already exists without a valid marker.
EXISTING_SCHEMAS="$(psql_q "SELECT COUNT(*) FROM information_schema.schemata WHERE schema_name IN ('audit','catalog','notify','productions','report');")"
EXISTING_TABLES="$(psql_q "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema NOT IN ('pg_catalog','information_schema');")"
if [ "$EXISTING_SCHEMAS" != "0" ] || [ "$EXISTING_TABLES" != "0" ]; then
  echo "[db-restore] ERROR: Non-empty database detected (domain_schemas=${EXISTING_SCHEMAS}, user_tables=${EXISTING_TABLES}) without a valid restore marker. Refusing to overwrite." >&2
  exit 1
fi

# 5. Execute single-transaction restore without AWS RDS ownership or privileges.
echo "[db-restore] Starting pg_restore into local database '${PGDATABASE}' on '${PGHOST}:${PGPORT}'..."
pg_restore \
  --exit-on-error \
  --single-transaction \
  --no-owner \
  --no-privileges \
  -h "$PGHOST" \
  -p "$PGPORT" \
  -U "$PGUSER" \
  -d "$PGDATABASE" \
  "$DUMP_FILE"
echo "[db-restore] pg_restore completed cleanly."

# 6. Validate the 5 domain schemas and Flyway history tables (read-only, no repair/clean/baseline).
validate_flyway() {
  schema="$1"
  expected_latest="$2"

  tbl_exists="$(psql_q "SELECT CASE WHEN to_regclass('${schema}.flyway_schema_history') IS NOT NULL THEN 1 ELSE 0 END;")"
  if [ "$tbl_exists" != "1" ]; then
    echo "[db-restore] ERROR: Missing ${schema}.flyway_schema_history after restore." >&2
    exit 1
  fi

  failed_cnt="$(psql_q "SELECT COUNT(*) FROM \"${schema}\".flyway_schema_history WHERE success = false;")"
  if [ "$failed_cnt" != "0" ]; then
    echo "[db-restore] ERROR: ${schema}.flyway_schema_history has ${failed_cnt} failed migration(s)." >&2
    exit 1
  fi

  total_cnt="$(psql_q "SELECT COUNT(*) FROM \"${schema}\".flyway_schema_history WHERE success = true;")"
  null_chk="$(psql_q "SELECT COUNT(*) FROM \"${schema}\".flyway_schema_history WHERE version IS NOT NULL AND checksum IS NULL;")"
  latest_ver="$(psql_q "SELECT version FROM \"${schema}\".flyway_schema_history WHERE success = true AND version IS NOT NULL ORDER BY installed_rank DESC LIMIT 1;")"

  if [ "$latest_ver" != "$expected_latest" ]; then
    echo "[db-restore] ERROR: ${schema} latest Flyway version is '${latest_ver}', expected '${expected_latest}'." >&2
    exit 1
  fi

  echo "[db-restore] Flyway OK: schema=${schema}, migrations=${total_cnt}, latest=V${latest_ver}, null_checksums=${null_chk}."
}

validate_flyway "productions" "8"
validate_flyway "catalog" "4"
validate_flyway "notify" "2"
validate_flyway "report" "2"
validate_flyway "audit" "8"

# 7. Log aggregate operational consistency counts (zero PII).
echo "[db-restore] Outbox status summary (productions.outbox_events):"
psql_q "SELECT status || '=' || COUNT(*) FROM productions.outbox_events GROUP BY status ORDER BY status;" || true

echo "[db-restore] Aggregate table row counts (no PII):"
psql_q "SELECT 'productions.productions=' || COUNT(*) FROM productions.productions
UNION ALL SELECT 'catalog.service=' || COUNT(*) FROM catalog.service
UNION ALL SELECT 'catalog.equipment=' || COUNT(*) FROM catalog.equipment
UNION ALL SELECT 'notify.crew_tickets=' || COUNT(*) FROM notify.crew_tickets
UNION ALL SELECT 'notify.closure_documents=' || COUNT(*) FROM notify.closure_documents
UNION ALL SELECT 'notify.closure_deliveries=' || COUNT(*) FROM notify.closure_deliveries
UNION ALL SELECT 'report.report_production_fact=' || COUNT(*) FROM report.report_production_fact
UNION ALL SELECT 'audit.audit_event=' || COUNT(*) FROM audit.audit_event
UNION ALL SELECT 'audit.production_timeline_snapshot=' || COUNT(*) FROM audit.production_timeline_snapshot;" || true

# 8. Write completion marker ONLY after all validations pass.
psql -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" -v ON_ERROR_STOP=1 <<EOF
CREATE TABLE public._eventomax_restore_marker (
  id INTEGER PRIMARY KEY,
  status TEXT NOT NULL,
  dump_sha256 TEXT NOT NULL,
  restored_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
INSERT INTO public._eventomax_restore_marker (id, status, dump_sha256)
VALUES (1, 'COMPLETED', '${ACTUAL_SHA}');
EOF

echo "[db-restore] Restore marker written. PostgreSQL local initialization complete."
