# EventoMax EFT — Despliegue Local Portable (Docker Desktop)

Orquestación centralizada de los **21 servicios persistentes + 4 jobs de inicialización idempotentes** de EventoMax sin infraestructura AWS. Las únicas dependencias externas activas son **Microsoft Entra ID** y **Microsoft Graph** (vía HTTPS).

## Modalidades de instalación

- **Modalidad A (Reproducible desde GitHub, SHA fijos):**
  1. `.\scripts\clone-baseline.ps1 -TargetDir <ruta-src>`
  2. `.\scripts\build-images.ps1 -SrcRoot <ruta-src>`
  3. `.\scripts\prepare-env.ps1 -BackupDir <ruta-privada-backup> -Mode Build`
  4. `docker compose up -d --wait`
- **Modalidad B (Prioritaria para demo — Paquete portable con 16 imágenes preconstruidas):**
  1. `.\scripts\import-portable-bundle.ps1 -BundleDir <ruta-paquete> -BackupDir <ruta-privada-backup>`
  2. `docker compose up -d --wait`

> El paquete técnico portable **nunca** incluye `.env`, `graph.json`, secretos, claves PEM, `eventomax.dump` ni `notify-quotes.tar.gz`.

## Integración privada con Microsoft Graph (opcional / solo equipos autorizados)

Por defecto, `prepare-env.ps1` deja `PRODUCTIONS_GRAPH_ENABLED=false` y `AUDIT_GRAPH_ENABLED=false`.

- **Modo sin Graph (práctica local limitada):** permite probar navegación, catálogo, reportes, Kafka, RabbitMQ y Mailpit sin distribuir el Client Secret de aplicación; sin embargo, los organizadores Entra ID canónicos (`tid:oid`) se muestran como *«Organizador no disponible»* (`UNRESOLVED`) y el selector de organizadores Entra ID (`GET /api/organizers/eligible`) queda deshabilitado. **No equivale a la integración completa del EFT.**
- **Modo completo con Graph (solo en computadores expresamente autorizados):**
  ```powershell
  .\scripts\import-graph-config.ps1 -GraphJsonPath <ruta-privada>\graph.json
  docker compose up -d --wait ms-eventomax-productions ms-eventomax-audit
  ```
  El script valida las 5 claves requeridas, formatos GUID y Tenant ID esperado, preserva todas las contraseñas locales y respaldos, restringe los permisos ACL de `.env` al usuario actual, valida con `docker compose config --quiet` antes de reemplazar `.env` atómicamente y nunca imprime secretos.

## Procedimiento de retirada posterior en el PC institucional

Al finalizar la demostración institucional en un equipo compartido, ejecutar **en este orden** (no ejecutar durante ensayos activos):

1. Detener y eliminar los contenedores que mantienen variables de entorno en su definición (sin dejar secretos en `docker inspect`):
   ```powershell
   cd <ruta-paquete>\portable
   docker compose down -v
   ```
2. Eliminar permanentemente los archivos privados del equipo institucional:
   - `portable\.env`
   - Carpeta privada con `graph.json`
   - Carpeta privada con `eventomax.dump`, `notify-quotes.tar.gz` y `SHA256SUMS`
3. Cerrar sesión de Microsoft Entra ID en el navegador y borrar cookies/almacenamiento local de `http://localhost:8888`.
4. *(Recomendado tras la evaluación)* Rotar o revocar el `Client Secret` de la aplicación Microsoft Graph en Microsoft Entra ID si se utilizó en un equipo institucional compartido.
