FROM postgres:16.16-alpine

# Self-contained idempotent synthetic baseline seeder for OCI distribution.
# Contains ONLY realistic synthetic business data — ZERO AWS backups, ZERO PII, ZERO secrets.
COPY portable/oci/docker/db-seed/seed-entrypoint.sh /usr/local/bin/seed-entrypoint.sh
COPY portable/oci/docker/db-seed/seed-synthetic.sql /usr/local/share/eventomax/seed-synthetic.sql

RUN sed -i 's/\r$//' /usr/local/bin/seed-entrypoint.sh /usr/local/share/eventomax/seed-synthetic.sql && \
    chmod 0755 /usr/local/bin/seed-entrypoint.sh && \
    chmod 0644 /usr/local/share/eventomax/seed-synthetic.sql

ENTRYPOINT ["/bin/sh", "/usr/local/bin/seed-entrypoint.sh"]
