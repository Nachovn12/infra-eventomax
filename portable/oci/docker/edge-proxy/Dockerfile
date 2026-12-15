FROM nginx:1.27-alpine

# Self-contained EventoMax Edge Proxy (zero bind mounts required for OCI distribution).
COPY proxy/nginx.conf.template /etc/nginx/templates/default.conf.template
RUN sed -i 's/\r$//' /etc/nginx/templates/default.conf.template && \
    chmod 0644 /etc/nginx/templates/default.conf.template
