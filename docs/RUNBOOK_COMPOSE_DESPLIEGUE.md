# Runbook Integral Docker Compose y Despliegue Reproducible (EFT-08)

Este runbook consolida el inventario, orden de arranque, validación sin mutación y procedimiento de rollback para la solución **EventoMax**.
**Responsable exclusivo de despliegue en AWS:** Ignacio Valeria.

> [!CAUTION]
> **Prohibido en producción y entornos con datos:** nunca ejecutar `docker compose down -v`, `docker volume rm` ni `docker system prune --volumes`. Los volúmenes de Kafka, RabbitMQ y PostgreSQL contienen estado operativo.

---

## 1. Inventario de archivos Compose

| Componente / Repo | Archivo Compose | Contenedores / Servicios | Puertos expuestos | Red externa (`prod`) | Volúmenes persistentes |
|---|---|---|---|---|---|
| `infra-eventomax` (Kafka) | `kafka/compose.yml`, `kafka/compose.prod.yml` | `zookeeper-1..3`, `kafka-1..3`, `kafka-ui`, `kafka-init` | `2181-2183`, `9092-9094`, `8089` | `eventomax-net` | `zookeeper-1..3-data/log`, `kafka-1..3-data` |
| `infra-eventomax` (Kafka UI) | `kafka/compose.kafka-ui.yml` | `eventomax-kafka-ui` | `8089:8080` | `eventomax-net` | Ninguno |
| `infra-eventomax` (RabbitMQ) | `mq/compose.yml`, `mq/compose.cluster.yml`, `mq/compose.prod.yml` | `eventomax-rabbitmq-1`, `eventomax-rabbitmq-2` | `5672/5673`, `15672/15673` | `eventomax-net` | Datos y config RabbitMQ |
| `infra-eventomax` (Kafka Admin) | `kafka-admin/docker-compose.prod.yml` | `eventomax-kafka-admin` | `${KAFKA_ADMIN_PORT:-8088}:8088` | `eventomax-net` | Ninguno |
| `infra-eventomax` (Rabbit Admin) | `rabbit-admin/docker-compose.prod.yml` | `ms-eventomax-rabbit-admin` | Interno (`8080`) | `eventomax-net` | Ninguno |
| `infra-eventomax` (Edge Proxy) | `proxy/compose.prod.yml` | `eventomax-edge-proxy` | `${EDGE_PROXY_PORT:-8080}:80` | `eventomax-net` | Config Nginx |
| `ms-eventomax-bff` | `docker-compose.prod.yml` | `ms-eventomax-bff` | `127.0.0.1:${BFF_HOST_PORT:-8081}:8080` | `eventomax-net` | Ninguno |
| `ms-eventomax-productions` | `docker-compose.yml`, `docker-compose.prod.yml` | `ms-eventomax-productions` (+ DB local) | Interno (`8080` en `prod`) | `eventomax-net` | DB local (solo `compose.yml`) |
| `ms-eventomax-catalog` | `docker-compose.yml`, `docker-compose.prod.yml` | `ms-eventomax-catalog` (+ DB local) | Interno (`8080` en `prod`) | `eventomax-net` | DB local (solo `compose.yml`) |
| `ms-eventomax-notify` | `docker-compose.yml`, `docker-compose.prod.yml` | `ms-eventomax-notify` | Interno (`8080` en `prod`) | `eventomax-net` | Config / assets si aplica |
| `ms-eventomax-report` | `docker-compose.yml`, `docker-compose.prod.yml` | `eventomax-report-prod` (+ DB local) | Interno (`8080` en `prod`) | `eventomax-net` | DB local (solo `compose.yml`) |
| `ms-eventomax-audit` | `docker-compose.yml`, `docker-compose.prod.yml` | `eventomax-audit-prod` (+ DB local) | Interno (`8080` en `prod`) | `eventomax-net` | DB local (solo `compose.yml`) |
| `frontend-eventomax` | `docker-compose.yml`, `docker-compose.prod.yml` | `eventomax-frontend` | `${FRONTEND_PORT:-4200}:80` | `eventomax-net` | Ninguno (estático Nginx) |

> **Nota sobre healthchecks:** `kafka-admin/docker-compose.prod.yml` no declara bloque `healthcheck:` en Compose, aunque el servicio expone `/actuator/health` (liveness/readiness). Todos los demás servicios `prod` (`bff`, `proxy`, `rabbit-admin`, `mq`, `kafka`, los 5 microservicios y `frontend`) sí declaran `healthcheck:` en su Compose.

> **Nota de topología AWS:** Una red bridge `eventomax-net` solo conecta contenedores en el **mismo host EC2**. Entre instancias distintas (`ec2-eventomax-apps`, `ec2-eventomax-kafka`, `ec2-eventomax-mq`) la comunicación usa IPs privadas/VPC y Security Groups. **RDS, AWS API Gateway y Microsoft Entra ID permanecen como servicios administrados externos.**

---

## 2. Variables de entorno clave introducidas para EFT (solo nombres y ejemplos)

| Variable | Servicio | Ejemplo seguro | Propósito |
|---|---|---|---|
| `KAFKA_ADMIN_PROTECTED_GROUPS` | `kafka-admin` | `""` | Grupos adicionales protegidos contra reset |
| `KAFKA_ADMIN_RESET_ALLOWED_GROUP_PREFIXES` | `kafka-admin` | `eft-demo-` | Allowlist de prefijos permitidos para reset |
| `REPORT_KAFKA_CONCURRENCY` | `ms-eventomax-report` | `3` | Hilos del listener sobre 3 particiones |
| `AUDIT_KAFKA_CONCURRENCY` | `ms-eventomax-audit` | `3` | Hilos de `audit-group` |
| `AUDIT_TIMELINE_KAFKA_CONCURRENCY` | `ms-eventomax-audit` | `3` | Hilos de `audit-timeline-group` |
| `AUDIT_RETRY_KAFKA_CONCURRENCY` | `ms-eventomax-audit` | `1` | Hilos de retry no bloqueante |
| `FRONTEND_PORT` | `frontend-eventomax` | `4200` | Puerto HTTP Nginx del portal contenerizado |

---

## 3. Orden reproducible de arranque y verificación

1. **Red compartida (si no existe):**
   ```bash
   docker network inspect eventomax-net >/dev/null 2>&1 || docker network create eventomax-net
   ```
2. **Validación sintáctica previa (sin levantar contenedores):**
   ```bash
   docker compose --env-file .env.prod.example -f kafka/compose.prod.yml config -q
   docker compose --env-file .env.prod.example -f mq/compose.prod.yml config -q
   docker compose --env-file .env.prod.example -f proxy/compose.prod.yml config -q
   docker compose -f ../frontend-eventomax/docker-compose.prod.yml config -q
   ```
3. **Orden de arranque recomendado:**
   1. **RDS (externo)** verificado disponible.
   2. **Mensajería:** `kafka/compose.prod.yml` (esperar healthchecks de `zookeeper-1..3`, `kafka-1..3` y término de `kafka-init`) y `mq/compose.prod.yml`.
   3. **Administradores:** `kafka-admin/docker-compose.prod.yml` y `rabbit-admin/docker-compose.prod.yml`.
   4. **Microservicios de dominio:** `catalog`, `productions`, `notify`, `report`, `audit`.
   5. **Borde y Frontend:** `ms-eventomax-bff`, `proxy/compose.prod.yml` y `frontend-eventomax/docker-compose.prod.yml` (si se usa variante contenerizada en lugar de S3).
4. **Verificación de salud, red y diagnóstico básico:**
   ```bash
   docker compose -f <archivo-compose> ps
   docker compose -f <archivo-compose> logs --tail=100 <servicio>
   docker inspect --format='{{.Name}} -> {{if .State.Health}}{{.State.Health.Status}}{{else}}sin healthcheck{{end}}' <contenedor>
   docker network inspect eventomax-net
   ```

---

## 4. Detención segura y Rollback

- **Detención/actualización selectiva de un componente sin destruir volúmenes:**
  ```bash
  docker compose -f <archivo-compose> up -d --build --no-deps <servicio>
  docker compose -f <archivo-compose> stop <servicio>
  ```
- **Rollback sin pérdida de datos:**
  1. Revertir al commit/tag previo o imagen Docker previa (`docker tag eventomax/<servicio>:<prev> eventomax/<servicio>:latest`).
  2. Recrear solo el contenedor afectado con `--no-deps`: `docker compose -f <archivo-compose> up -d --no-deps <servicio>`.
  3. En `report` / `audit`, rollback inmediato de concurrencia mediante `REPORT_KAFKA_CONCURRENCY=1` / `AUDIT_KAFKA_CONCURRENCY=1` sin cambiar imagen.
  4. En `frontend-eventomax`, mantener el portal en **S3** disponible como fallback inmediato si se requiere revertir la variante Nginx/Docker.
