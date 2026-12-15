#!/bin/sh
set -eu

# Idempotent RabbitMQ 2-node cluster verification and user provisioning.
# Runs against rabbit@rabbitmq-1 over Erlang distribution using the shared cookie.
# Supports optional local read-only monitoring account (RABBITMQ_DEMO_USER/PASSWORD).
# Never logs passwords or Erlang cookies.

reject_placeholder() {
  var_name="$1"
  var_val="$2"
  case "$var_val" in
    ""|*CHANGE_ME*|*"<"*|*"REPLACE_ME"*)
      echo "[rabbitmq-init] ERROR: $var_name is missing or still contains a placeholder value." >&2
      exit 1
      ;;
  esac
}

reject_placeholder "RABBITMQ_ERLANG_COOKIE" "${RABBITMQ_ERLANG_COOKIE:-}"
reject_placeholder "RABBITMQ_ADMIN_USER" "${RABBITMQ_ADMIN_USER:-}"
reject_placeholder "RABBITMQ_ADMIN_PASSWORD" "${RABBITMQ_ADMIN_PASSWORD:-}"
reject_placeholder "RABBITMQ_APP_USER" "${RABBITMQ_APP_USER:-}"
reject_placeholder "RABBITMQ_APP_PASSWORD" "${RABBITMQ_APP_PASSWORD:-}"

TARGET_NODE="${RABBITMQ_TARGET_NODE:-rabbit@rabbitmq-1}"
VHOST="${RABBITMQ_VHOST:-/}"

# Write Erlang cookie privately with 0400 permissions so rabbitmqctl can connect.
COOKIE_FILE="${HOME:-/root}/.erlang.cookie"
(
  umask 077
  printf '%s' "$RABBITMQ_ERLANG_COOKIE" > "$COOKIE_FILE"
)
chmod 400 "$COOKIE_FILE"
unset RABBITMQ_ERLANG_COOKIE

echo "[rabbitmq-init] Waiting for 2-node RabbitMQ cluster on ${TARGET_NODE}..."
if ! rabbitmqctl -n "$TARGET_NODE" await_online_nodes 2 --timeout 90 >/dev/null 2>&1; then
  echo "[rabbitmq-init] ERROR: RabbitMQ 2-node cluster did not reach 2 online nodes within timeout." >&2
  exit 1
fi

CLUSTER_STATUS="$(rabbitmqctl -n "$TARGET_NODE" cluster_status 2>&1)"
echo "$CLUSTER_STATUS" | grep -q "rabbit@rabbitmq-1" || {
  echo "[rabbitmq-init] ERROR: rabbit@rabbitmq-1 missing from cluster_status." >&2
  exit 1
}
echo "$CLUSTER_STATUS" | grep -q "rabbit@rabbitmq-2" || {
  echo "[rabbitmq-init] ERROR: rabbit@rabbitmq-2 missing from cluster_status." >&2
  exit 1
}
echo "[rabbitmq-init] Verified 2-node cluster (rabbit@rabbitmq-1 + rabbit@rabbitmq-2)."

# Ensure vhost exists.
if ! rabbitmqctl -n "$TARGET_NODE" list_vhosts --silent | grep -Fxq "$VHOST"; then
  rabbitmqctl -n "$TARGET_NODE" add_vhost "$VHOST" >/dev/null
fi

ensure_user() {
  user="$1"
  pass="$2"
  tags="$3"
  perm_conf="$4"
  perm_write="$5"
  perm_read="$6"

  if rabbitmqctl -n "$TARGET_NODE" list_users --silent | awk '{print $1}' | grep -Fxq "$user"; then
    if ! rabbitmqctl -n "$TARGET_NODE" authenticate_user "$user" "$pass" >/dev/null 2>&1; then
      rabbitmqctl -n "$TARGET_NODE" change_password "$user" "$pass" >/dev/null
      echo "[rabbitmq-init] Updated password for existing user '${user}'."
    else
      echo "[rabbitmq-init] Verified existing user '${user}'."
    fi
  else
    rabbitmqctl -n "$TARGET_NODE" add_user "$user" "$pass" >/dev/null
    echo "[rabbitmq-init] Created user '${user}'."
  fi

  if [ -n "$tags" ]; then
    rabbitmqctl -n "$TARGET_NODE" set_user_tags "$user" "$tags" >/dev/null
  else
    rabbitmqctl -n "$TARGET_NODE" set_user_tags "$user" >/dev/null
  fi

  rabbitmqctl -n "$TARGET_NODE" set_permissions -p "$VHOST" "$user" "$perm_conf" "$perm_write" "$perm_read" >/dev/null
}

# Internal operational & admin accounts (unchanged privileges).
ensure_user "$RABBITMQ_ADMIN_USER" "$RABBITMQ_ADMIN_PASSWORD" "administrator" ".*" ".*" ".*"
ensure_user "$RABBITMQ_APP_USER" "$RABBITMQ_APP_PASSWORD" "" ".*" ".*" ".*"

# Optional local academic read-only monitoring account (e.g., eventomax/eventomax).
if [ -n "${RABBITMQ_DEMO_USER:-}" ] && [ -n "${RABBITMQ_DEMO_PASSWORD:-}" ]; then
  if [ "$RABBITMQ_DEMO_USER" = "$RABBITMQ_ADMIN_USER" ] || [ "$RABBITMQ_DEMO_USER" = "$RABBITMQ_APP_USER" ]; then
    echo "[rabbitmq-init] ERROR: RABBITMQ_DEMO_USER must be distinct from internal admin/app users." >&2
    exit 1
  fi
  ensure_user "$RABBITMQ_DEMO_USER" "$RABBITMQ_DEMO_PASSWORD" "monitoring" "" "" ""
  echo "[rabbitmq-init] Provisioned local monitoring user '${RABBITMQ_DEMO_USER}' (tag=monitoring, read-only vhost '${VHOST}')."
fi

# Remove default guest account if present.
if rabbitmqctl -n "$TARGET_NODE" list_users --silent | awk '{print $1}' | grep -Fxq "guest"; then
  rabbitmqctl -n "$TARGET_NODE" delete_user guest >/dev/null
  echo "[rabbitmq-init] Removed default guest user."
fi

# Verify business topology queues from definitions.json exist on vhost.
QUEUES="$(rabbitmqctl -n "$TARGET_NODE" list_queues -p "$VHOST" --silent name | awk '{print $1}')"
for q in q.cmd.email q.cmd.email.dlq q.cmd.crew q.cmd.crew.dlq q.cmd.quote q.cmd.quote.dlq; do
  echo "$QUEUES" | grep -Fxq "$q" || {
    echo "[rabbitmq-init] ERROR: Expected queue '${q}' not found in vhost '${VHOST}'." >&2
    exit 1
  }
done

echo "[rabbitmq-init] RabbitMQ users, permissions, cluster and 6 queues verified."