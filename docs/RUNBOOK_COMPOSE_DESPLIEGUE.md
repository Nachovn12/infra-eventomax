# Runbook Integral Docker Compose y Despliegue Reproducible (EFT-08 / Quality Gate V3)

Este runbook consolida el inventario, orden de arranque por instancia EC2, publicación HTTPS del frontend contenerizado, validación sin mutación y procedimiento de rollback para **EventoMax**.  
**Responsable exclusivo de despliegue en AWS:** Ignacio Valeria.

> [!CAUTION]
> **Prohibido en producción y entornos con datos:** nunca ejecutar `docker compose down -v`, `docker volume rm` ni `docker system prune --volumes`. Los volúmenes de Kafka, RabbitMQ y PostgreSQL contienen estado operativo.

---

## 1. Inventario de archivos Compose

| Componente / Repo | Archivo Compose | Contenedores / Servicios | Puertos expuestos | Red externa (`prod`) | Volúmenes persistentes |
|---|---|---|---|---|---|
| `infra-eventomax` (Kafka) | `kafka/compose.yml`, `kafka/compose.prod.yml` | `eventomax-zookeeper-1..3`, `eventomax-kafka-1..3`, `eventomax-kafka-ui`, `kafka-init` | `2181-2183`, `9092-9094`, `8089` | `eventomax-net` | `zookeeper-1..3-prod-data/log`, `kafka-1..3-prod-data` |
| `infra-eventomax` (Kafka UI) | `kafka/compose.kafka-ui.yml` | `eventomax-kafka-ui` | `8089:8080` | `eventomax-net` | Ninguno |
| `infra-eventomax` (RabbitMQ) | `mq/compose.yml`, `mq/compose.cluster.yml`, `mq/compose.prod.yml` | `eventomax-rabbitmq-1`, `eventomax-rabbitmq-2` | `5672/5673`, `127.0.0.1:15672/15673` | `eventomax-net` | `rabbitmq-1-data`, `rabbitmq-2-data` |
| `infra-eventomax` (Kafka Admin) | `kafka-admin/docker-compose.prod.yml` | `eventomax-kafka-admin` | `${KAFKA_ADMIN_PORT:-8088}:8088` | `eventomax-net` | Ninguno |
| `infra-eventomax` (Rabbit Admin) | `rabbit-admin/docker-compose.prod.yml` | `ms-eventomax-rabbit-admin` | Interno (`8080`) | `eventomax-net` | Ninguno |
| `infra-eventomax` (Edge Proxy) | `proxy/compose.prod.yml` | `eventomax-edge-proxy` | `${EDGE_PROXY_PORT:-8080}:80` | `eventomax-net` | Config Nginx (`ro`) |
| `ms-eventomax-bff` | `docker-compose.prod.yml` | `ms-eventomax-bff` | `127.0.0.1:${BFF_HOST_PORT:-8081}:8080` | `eventomax-net` | Ninguno |
| `ms-eventomax-productions` | `docker-compose.yml`, `docker-compose.prod.yml` | `ms-eventomax-productions` | Interno (`8080` en `prod`) | `eventomax-net` | DB local (solo `compose.yml`) |
| `ms-eventomax-catalog` | `docker-compose.yml`, `docker-compose.prod.yml` | `ms-eventomax-catalog` | Interno (`8080` en `prod`) | `eventomax-net` | DB local (solo `compose.yml`) |
| `ms-eventomax-notify` | `docker-compose.yml`, `docker-compose.prod.yml` | `ms-eventomax-notify` | Interno (`8080` en `prod`) | `eventomax-net` | `notify-quotes-data` |
| `ms-eventomax-report` | `docker-compose.yml`, `docker-compose.prod.yml` | `eventomax-report-prod` | Interno (`8080` en `prod`) | `eventomax-net` | DB local (solo `compose.yml`) |
| `ms-eventomax-audit` | `docker-compose.yml`, `docker-compose.prod.yml` | `eventomax-audit-prod` | Interno (`8080` en `prod`) | `eventomax-net` | DB local (solo `compose.yml`) |
| `frontend-eventomax` | `docker-compose.yml`, `docker-compose.prod.yml` | `eventomax-frontend` | `${FRONTEND_PORT:-4200}:80` | `eventomax-net` | Ninguno (estático Nginx) |

> **Healthchecks:** Todos los servicios `prod` (`edge-proxy`, `bff`, `kafka-admin`, `rabbit-admin`, `mq`, `kafka`, los 5 microservicios y `frontend`) declaran bloque `healthcheck:` en su Compose. En `kafka-admin`, verifica `curl --fail --silent http://127.0.0.1:8088/actuator/health`.

> **Topología de red entre instancias EC2:** Una red bridge `eventomax-net` solo conecta contenedores en el **mismo host EC2**. Entre instancias distintas (`ec2-eventomax-apps`, `ec2-eventomax-kafka`, `ec2-eventomax-mq`) la comunicación utiliza IPs privadas de VPC y Security Groups. **RDS PostgreSQL, AWS API Gateway y Microsoft Entra ID permanecen como servicios administrados externos.**

---

## 2. Frontend Docker Obligatorio con HTTPS, API Gateway y Entra ID

Para el EFT, el portal Angular **debe desplegarse contenerizado** (`frontend-eventomax/docker-compose.prod.yml` → `eventomax-frontend:80`), manteniendo el bucket S3 únicamente como respaldo de rollback.

1. **Enrutamiento en `eventomax-edge-proxy` (`proxy/nginx.conf.template`):**
   - `/api/**`, `/actuator/**`, `/swagger-ui*`, `/v3/api-docs*` → `${BFF_UPSTREAM}` (`ms-eventomax-bff:8080`). Los errores REST (`401`/`403`/`404`) nunca caen a fallback SPA.
   - `/kafka-ui/**` → `${KAFKA_UI_UPSTREAM}`.
   - `/rabbitmq/**` → `${RABBITMQ_MGMT_UPSTREAM}`.
   - `/` (SPA y assets JS/CSS) → `${FRONTEND_UPSTREAM}` (`eventomax-frontend:80`).
2. **AWS API Gateway (terminación TLS/HTTPS):**
   - Rutas públicas (sin Authorizer): `GET /`, `GET /index.html`, `GET /{proxy+}` hacia `eventomax-edge-proxy`.
   - Rutas protegidas (JWT Authorizer Entra v2.0): todas las rutas `/api/**`, incluyendo explícitamente `POST /api/kafka-admin/consumer-groups/{groupId}/offsets/reset`.
   - CORS mínimo al origen HTTPS del Gateway (`https://7dewsdyt7i.execute-api.us-east-1.amazonaws.com`).
3. **Microsoft Entra ID (SPA PKCE):**
   - Redirect URI exacta: `https://7dewsdyt7i.execute-api.us-east-1.amazonaws.com/index.html`
   - Post-Logout Redirect URI: `https://7dewsdyt7i.execute-api.us-east-1.amazonaws.com/index.html`

---

## 3. Variables de Entorno Clave (Solo Nombres y Ejemplos Seguros)

| Variable | Servicio | Ejemplo / Requisito | Propósito |
|---|---|---|---|
| `RABBITMQ_ERLANG_COOKIE` | `mq/compose.prod.yml` | **Obligatoria** (`:?`) | Cookie de clúster RabbitMQ (sin fallback inseguro) |
| `RABBITMQ_DEFAULT_USER` / `PASS` | `mq/compose.prod.yml` | **Obligatorias** (`:?`) | Credenciales administrativas del broker |
| `FRONTEND_UPSTREAM` | `proxy/compose.prod.yml` | `eventomax-frontend:80` | Upstream del portal Angular contenerizado |
| `NOTIFY_DLQ_AUDIT_AUTO_CONSUME` | `ms-eventomax-notify` | `false` (por defecto) | Mantiene DLQ intactas por defecto; `true` solo bajo control |
| `KAFKA_ADMIN_PROTECTED_GROUPS` | `kafka-admin` | `""` | Grupos adicionales protegidos contra reset |
| `KAFKA_ADMIN_RESET_ALLOWED_GROUP_PREFIXES` | `kafka-admin` | `eft-demo-` | Allowlist de prefijos permitidos para reset |
| `REPORT_KAFKA_CONCURRENCY` | `ms-eventomax-report` | `3` | Hilos del listener sobre 3 particiones |
| `AUDIT_KAFKA_CONCURRENCY` | `ms-eventomax-audit` | `3` | Hilos de `audit-group` |
| `AUDIT_TIMELINE_KAFKA_CONCURRENCY` | `ms-eventomax-audit` | `3` | Hilos de `audit-timeline-group` |
| `AUDIT_RETRY_KAFKA_CONCURRENCY` | `ms-eventomax-audit` | `1` | Hilos de retry no bloqueante |

---

## 4. Orden Reproducible de Arranque por Instancia EC2

1. **Verificar recursos del host y red compartida:**
   ```bash
   free -h && df -h && nproc
   docker network inspect eventomax-net >/dev/null 2>&1 || docker network create eventomax-net
   ```
2. **Validación sintáctica previa (`config -q`):**
   ```bash
   docker compose --env-file .env.prod -f kafka/compose.prod.yml config -q
   docker compose --env-file mq/.env.prod -f mq/compose.prod.yml config -q
   docker compose --env-file .env.prod -f proxy/compose.prod.yml config -q
   docker compose --env-file .env.prod -f kafka-admin/docker-compose.prod.yml config -q
   docker compose -f ../frontend-eventomax/docker-compose.prod.yml config -q
   ```
3. **Secuencia por capa:**
   1. **RDS PostgreSQL (externo):** confirmar disponibilidad y migraciones Flyway.
   2. **`ec2-eventomax-kafka`:** `kafka/compose.prod.yml` (esperar `zookeeper-1..3`, `kafka-1..3` healthy y fin de `kafka-init`).
   3. **`ec2-eventomax-mq`:** `mq/compose.prod.yml` (esperar `eventomax-rabbitmq-1` y `eventomax-rabbitmq-2` healthy).
   4. **`ec2-eventomax-apps` (Administradores y Dominio):** `kafka-admin`, `rabbit-admin`, `catalog`, `productions`, `notify` (con `NOTIFY_DLQ_AUDIT_AUTO_CONSUME=false`), `report`, `audit`.
   5. **`ec2-eventomax-apps` (Borde y Frontend):** `ms-eventomax-bff`, `frontend-eventomax/docker-compose.prod.yml`, `proxy/compose.prod.yml`.
4. **Verificación de salud:**
   ```bash
   docker compose -f <archivo-compose> ps
   docker inspect --format='{{.Name}} -> {{if .State.Health}}{{.State.Health.Status}}{{else}}sin healthcheck{{end}}' <contenedor>
   ```

---

## 5. Detención Segura y Rollback

- **Actualización selectiva sin destruir volúmenes:** `docker compose -f <archivo-compose> up -d --build --no-deps <servicio>`
- **Rollback sin pérdida de datos:**
  1. Re-etiquetar imagen anterior (`docker tag eventomax/<servicio>:<prev> eventomax/<servicio>:latest`) y recrear con `--no-deps`.
  2. En `report` / `audit`, rollback de concurrencia a `1` sin cambiar imagen.
  3. En `frontend-eventomax`, mantener S3 como fallback inmediato si falla la variante contenerizada.
