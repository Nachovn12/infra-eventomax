#!/bin/sh
set -eu

# ==============================================================================
# EventoMax EFT — Idempotent Synthetic Baseline Seeder (OCI Distribution)
# ==============================================================================
# Runs once after all microservices apply their official Flyway migrations.
# - Verifies local PostgreSQL target (refuses AWS/RDS endpoints).
# - Idempotent via public.eventomax_oci_seed_marker.
# - Never overwrites a non-empty database without a valid marker.
# - Seeds ONLY realistic synthetic business data (ZERO AWS backups, ZERO PII).
# ==============================================================================

PGHOST="${PGHOST:-postgres}"
PGPORT="${PGPORT:-5432}"
PGDATABASE="${POSTGRES_DB:-eventomax}"
PGUSER="${POSTGRES_USER:-eventomax_local}"
PGPASSWORD="${POSTGRES_PASSWORD:-}"
export PGHOST PGPORT PGDATABASE PGUSER PGPASSWORD

if [ -z "$PGPASSWORD" ]; then
  echo "[db-seed] ERROR: POSTGRES_PASSWORD is required." >&2
  exit 1
fi

case "$PGHOST" in
  *amazonaws.com*|*rds.*)
    echo "[db-seed] ABORT: Refusing to seed remote AWS/RDS host '$PGHOST'." >&2
    exit 1
    ;;
esac

if [ "$PGHOST" != "postgres" ]; then
  echo "[db-seed] ABORT: Expected local service host 'postgres', got '$PGHOST'." >&2
  exit 1
fi

echo "[db-seed] Waiting for PostgreSQL (${PGHOST}:${PGPORT}/${PGDATABASE})..."
until pg_isready -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" >/dev/null 2>&1; do
  sleep 1
done

MARKER_EXISTS="$(psql -Atc "SELECT EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema='public' AND table_name='eventomax_oci_seed_marker');")"
if [ "$MARKER_EXISTS" = "t" ]; then
  SEED_VERSION="$(psql -Atc "SELECT seed_version FROM public.eventomax_oci_seed_marker ORDER BY applied_at DESC LIMIT 1;" || true)"
  if [ -n "$SEED_VERSION" ]; then
    echo "[db-seed] Synthetic baseline already applied (version=${SEED_VERSION}). Skipping idempotently."
    exit 0
  fi
fi

# Verify official Flyway schemas and tables exist before seeding.
for tbl in \
  "catalog.service" \
  "catalog.equipment" \
  "catalog.inventory" \
  "catalog.production_reservation" \
  "catalog.reservation_generations" \
  "productions.productions" \
  "productions.production_services" \
  "productions.organizer_contacts" \
  "notify.crew_tickets" \
  "notify.closure_deliveries" \
  "report.report_production_fact" \
  "report.report_service_hire_fact" \
  "audit.audit_event" \
  "audit.production_timeline_snapshot"
do
  EXISTS="$(psql -Atc "SELECT to_regclass('${tbl}') IS NOT NULL;")"
  if [ "$EXISTS" != "t" ]; then
    echo "[db-seed] ERROR: Expected Flyway table '${tbl}' does not exist." >&2
    exit 1
  fi
done

# Safety guard: refuse to seed over a non-empty database without a valid marker.
EXISTING_COUNT="$(psql -Atc "SELECT (SELECT COUNT(*) FROM catalog.service) + (SELECT COUNT(*) FROM productions.productions);")"
if [ "$EXISTING_COUNT" != "0" ]; then
  echo "[db-seed] ABORT: Database already contains ${EXISTING_COUNT} rows without a valid OCI seed marker. Refusing to overwrite." >&2
  exit 1
fi

echo "[db-seed] Applying synthetic baseline seed in a single transaction..."
psql -v ON_ERROR_STOP=1 --single-transaction -f /usr/local/share/eventomax/seed-synthetic.sql

# Post-seed verification of deterministic sequences and closure isolation.
NEXT_SEQ_CHECK="$(psql -Atc "SELECT last_value || ':' || CASE WHEN is_called THEN 't' ELSE 'f' END FROM productions.productions_id_seq;")"
CLOSURE_COUNT="$(psql -Atc "SELECT COUNT(*) FROM notify.closure_deliveries;")"
OUTBOX_COUNT="$(psql -Atc "SELECT COUNT(*) FROM productions.outbox_events;")"

echo "[db-seed] Verified: productions_id_seq=${NEXT_SEQ_CHECK}, closure_deliveries=${CLOSURE_COUNT}, outbox_events=${OUTBOX_COUNT}."
if [ "$NEXT_SEQ_CHECK" != "5:t" ] || [ "$CLOSURE_COUNT" != "0" ] || [ "$OUTBOX_COUNT" != "0" ]; then
  echo "[db-seed] ERROR: Post-seed integrity check failed." >&2
  exit 1
fi

echo "[db-seed] Synthetic OCI baseline ready. Next new production ID will deterministically be 6."
