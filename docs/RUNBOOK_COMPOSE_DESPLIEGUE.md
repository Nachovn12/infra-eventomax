# Runbook Integral Docker Compose y Despliegue Reproducible (EFT-08 / Quality Gate V4)

Este runbook consolida el inventario, orden de arranque por instancia EC2, seguridad de enrutamiento API Gateway, conectividad privada entre hosts, validación sin mutación y procedimiento de rollback para **EventoMax**.  
**Responsable exclusivo de despliegue en AWS:** Ignacio Valeria.

> [!CAUTION]
> **Prohibido en producción y entornos con datos:** nunca ejecutar `docker compose down -v`, `docker volume rm` ni `docker system prune --volumes`. Los volúmenes de Kafka, RabbitMQ y PostgreSQL contienen estado operativo.

---

## 1. Inventario de archivos Compose

| Componente / Repo | Archivo Compose | Contenedores / Servicios | Puertos expuestos | Red externa (`prod`) | Volúmenes persistentes |
|---|---|---|---|---|---|
| `infra-eventomax` (Kafka) | `kafka/compose.yml`, `kafka/compose.prod.yml` | `eventomax-zookeeper-1..3`, `eventomax-kafka-1..3`, `eventomax-kafka-ui`, `kafka-init` | `2181-2183`, `9092-9094`, `${KAFKA_UI_BIND_HOST:-127.0.0.1}:${KAFKA_UI_PORT:-8089}` | `eventomax-net` | `zookeeper-1..3-prod-data/log`, `kafka-1..3-prod-data` |
| `infra-eventomax` (Kafka UI) | `kafka/compose.kafka-ui.yml` | `eventomax-kafka-ui` | `8089:8080` | `eventomax-net` | Ninguno |
| `infra-eventomax` (RabbitMQ) | `mq/compose.yml`, `mq/compose.cluster.yml`, `mq/compose.prod.yml` | `eventomax-rabbitmq-1`, `eventomax-rabbitmq-2` | `5672/5673`, `${RABBITMQ_MGMT_BIND_HOST:-127.0.0.1}:${RABBITMQ_MGMT_PORT_1:-15672}/${RABBITMQ_MGMT_PORT_2:-15673}` | `eventomax-net` | `rabbitmq-1-data`, `rabbitmq-2-data` |
| `infra-eventomax` (Kafka Admin) | `kafka-admin/docker-compose.prod.yml` | `eventomax-kafka-admin` | `${KAFKA_ADMIN_PORT:-8088}:8088` | `eventomax-net` | Ninguno |
| `infra-eventomax` (Rabbit Admin) | `rabbit-admin/docker-compose.prod.yml` | `ms-eventomax-rabbit-admin` | Interno (`8080`) | `eventomax-net` | Ninguno |
| `infra-eventomax` (Edge Proxy) | `proxy/compose.prod.yml` | `eventomax-edge-proxy` | `${EDGE_PROXY_PORT:-8080}:80` | `eventomax-net` | Config Nginx (`ro`) |
| `ms-eventomax-bff` | `docker-compose.prod.yml` | `ms-eventomax-bff` | `127.0.0.1:${BFF_HOST_PORT:-8081}:8080` | `eventomax-net` | Ninguno |
| `ms-eventomax-productions` | `docker-compose.yml`, `docker-compose.prod.yml` | `ms-eventomax-productions` | Interno (`8080` en `prod`) | `eventomax-net` | DB local (solo `compose.yml`) |
| `ms-eventomax-catalog` | `docker-compose.yml`, `docker-compose.prod.yml` | `ms-eventomax-catalog` | Interno (`8080` en `prod`) | `eventomax-net` | DB local (solo `compose.yml`) |
| `ms-eventomax-notify` | `docker-compose.yml`, `docker-compose.prod.yml` | `ms-eventomax-notify` | Interno (`8080` en `prod`) | `eventomax-net` | `notify-quotes-data` |
| `ms-eventomax-report` | `docker-compose.yml`, `docker-compose.prod.yml` | `eventomax-report-prod` | Interno (`8080` en `prod`) | `eventomax-net` | DB local (solo `compose.yml`) |
| `ms-eventomax-audit` | `docker-compose.yml`, `docker-compose.prod.yml` | `ms-eventomax-audit-prod` | Interno (`8080` en `prod`) | `eventomax-net` | DB local (solo `compose.yml`) |
| `frontend-eventomax` | `docker-compose.yml`, `docker-compose.prod.yml` | `eventomax-frontend` | `${FRONTEND_PORT:-4200}:80` | `eventomax-net` | Ninguno (estático Nginx) |

> **Conectividad privada entre instancias EC2:** Una red bridge `eventomax-net` solo conecta contenedores en el **mismo host EC2**. Cuando `ec2-eventomax-apps`, `ec2-eventomax-kafka` y `ec2-eventomax-mq` corren en instancias distintas, Ignacio debe enlazar `KAFKA_UI_BIND_HOST` y `RABBITMQ_MGMT_BIND_HOST` a la IP privada VPC de cada instancia (conservando `127.0.0.1` como default seguro; **nunca publicar `0.0.0.0`** sin restricción), apuntar `KAFKA_UI_UPSTREAM=<EC2_KAFKA_PRIVATE_IP>:8089` y `RABBITMQ_MGMT_UPSTREAM=<EC2_MQ_PRIVATE_IP>:15672` en `proxy`, y restringir Security Groups para aceptar tráfico únicamente desde `ec2-eventomax-apps`. **RDS, AWS API Gateway y Entra ID permanecen externos.**

---

## 2. Seguridad del Enrutamiento API Gateway, Frontend Docker e Identidad

Para el EFT, el portal Angular **debe desplegarse contenerizado** (`eventomax-frontend` detrás de `eventomax-edge-proxy` y AWS API Gateway HTTPS). El bucket **S3 permanece exclusivamente como respaldo** de rollback.

1. **Reglas estrictas de AWS API Gateway (prohibido habilitar `GET /{proxy+}` público indiscriminado):**
   - **Rutas públicas (sin JWT Authorizer):** limitar exclusivamente a las rutas necesarias para cargar Angular (`/`, `/index.html`, `/favicon.ico`, assets JS/CSS compilados y rutas SPA declaradas). **Nunca** utilizar un comodín público que pueda alcanzar `/api/**`, `/actuator/**` o consolas administrativas. Si por restricción operativa se usara un comodín de recursos estáticos, debe garantizarse explícitamente que rutas `/api/**`, `/kafka-ui/**` y `/rabbitmq/**` queden excluidas o protegidas con precedencia superior.
   - **Rutas protegidas del backend:** una ruta explícita por cada endpoint protegido (incluyendo `POST /api/kafka-admin/consumer-groups/{groupId}/offsets/reset`), todas con **JWT Authorizer** validando `issuer` (`https://login.microsoftonline.com/f191bdc8-7926-4722-9ec0-cba663701940/v2.0`) y `audience` (`api://a1a87bcd-fed7-4d65-83c3-338389b80093`).
   - **Consolas administrativas (`/kafka-ui/`, `/rabbitmq/`):** mantener autenticación propia (`LOGIN_FORM` en Kafka UI y credenciales RabbitMQ Management) y restringir acceso por Security Group / red privada o túnel autorizado; no exponer sin protección.
   - **No bypass directo al BFF:** el puerto del BFF (`127.0.0.1:8081` / interno `8080`) no debe quedar expuesto públicamente en Security Groups; todo tráfico externo entra por API Gateway + Edge Proxy.
   - **CORS y respuestas HTTP:** CORS limitado exclusivamente al origen HTTPS efectivo (`https://7dewsdyt7i.execute-api.us-east-1.amazonaws.com`); validar respuestas `200`, `401`, `403` y `404` coherentes (los errores REST de `/api/**` nunca caen a fallback SPA).
   - *(La seguridad de API Gateway solo puede declararse verificada una vez que Ignacio compruebe las rutas reales en AWS.)*
2. **Microsoft Entra ID (SPA Authorization Code + PKCE):**
   - **Redirect URI exacta:** `https://7dewsdyt7i.execute-api.us-east-1.amazonaws.com/index.html`
   - **Post-Logout Redirect URI:** `https://7dewsdyt7i.execute-api.us-east-1.amazonaws.com/index.html`
   - Validar registro SPA, scope `access_as_user`, roles (`Admin`, `Productor`, `Organizador`, `Auditor`) y claim `aud` real en el token de acceso.

---

## 3. Validación de Kafka Distribuido y RabbitMQ / DLQ (DEMO)

### 3.1 Kafka distribuido (`ec2-eventomax-kafka`)
> **Advertencia sobre `init-topics.sh`:** el script usa `--if-not-exists`; volver a ejecutarlo **no actualiza** tópicos persistentes ya creados. No eliminar ni recrear tópicos operacionales existentes.

Ignacio debe verificar en vivo mediante comandos de solo lectura:
- 3 nodos ZooKeeper y 3 brokers Kafka activos (`kafka-1..3`).
- `productions.events` (3 particiones, `RF=3`, `min.insync.replicas=2`, `cleanup.policy=delete`, retención 7 días) y `audit.timeline` (3 particiones, `RF=3`, `min.insync.replicas=2`, `cleanup.policy=compact,delete`, retención 30 días), verificando ISR real por partición.
- Distribución de consumidores (`report-group`, `audit-group`, `audit-timeline-group`), claves (`aggregateId`), offsets y lag.

### 3.2 RabbitMQ y DLQ (`ms-eventomax-notify`)
- Topología separada en `RabbitQueueConfiguration`, `RabbitExchangeConfiguration` y `RabbitBindingConfiguration` (constantes centralizadas en `RabbitMQConfig`), preservando 2 nodos RabbitMQ, 3 colas de negocio (`q.cmd.email`, `q.cmd.crew`, `q.cmd.quote`) y sus DLQ (`*.dlq`) vía `cmd.dead.dlx`.
- `NOTIFY_DLQ_AUDIT_AUTO_CONSUME=false` por defecto: nunca habilitar consumo automático sobre DLQ con mensajes operacionales que deban conservarse.
- **DEMO controlada IE8:** publicar mensaje de prueba inválido → NACK del consumidor original → llegada a DLQ → inspección no destructiva en `/rabbitmq/` (*Nack message requeue true*) → activación controlada en entorno de prueba para log `[DLQ_AUDIT_RECORDED]`; ante fallo de auditoría `DlqCommandListener` registra `[DLQ_AUDIT_FALLBACK]`, reencola (`requeue=true`) sin descartar el mensaje y detiene el listener tras 2 fallos consecutivos.

---

## 4. Orden Reproducible de Arranque y Rollback Seguro

1. **RDS PostgreSQL (externo):** confirmar disponibilidad y migraciones Flyway.
2. **`ec2-eventomax-kafka`:** `kafka/compose.prod.yml` (esperar `zookeeper-1..3`, `kafka-1..3` healthy y fin de `kafka-init`).
3. **`ec2-eventomax-mq`:** `mq/compose.prod.yml` (requiere `RABBITMQ_ERLANG_COOKIE`, `RABBITMQ_DEFAULT_USER` y `RABBITMQ_DEFAULT_PASS` obligatorios).
4. **`ec2-eventomax-apps` (Administradores y Dominio):** `kafka-admin` (con `healthcheck:`), `rabbit-admin`, `catalog`, `productions`, `notify` (`NOTIFY_DLQ_AUDIT_AUTO_CONSUME=false`), `report`, `audit`.
5. **`ec2-eventomax-apps` (Borde y Frontend Docker):** `ms-eventomax-bff`, `frontend-eventomax/docker-compose.prod.yml`, `proxy/compose.prod.yml`.
- **Rollback:** re-etiquetar imagen anterior y recrear con `docker compose -f <archivo> up -d --no-deps <servicio>` (S3 solo como respaldo de frontend).
