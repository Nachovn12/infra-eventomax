FROM rabbitmq:4.3.6-management

# Self-contained EventoMax RabbitMQ image (cluster config, definitions topology,
# and idempotent user provisioning script baked in; zero secrets, zero bind mounts).
COPY portable/config/rabbitmq.portable.conf /etc/rabbitmq/rabbitmq.conf
COPY mq/definitions.json /etc/rabbitmq/definitions.json
COPY portable/scripts/init-rabbitmq-users.sh /usr/local/bin/init-rabbitmq-users.sh

RUN sed -i 's/\r$//' /etc/rabbitmq/rabbitmq.conf /etc/rabbitmq/definitions.json /usr/local/bin/init-rabbitmq-users.sh && \
    chown rabbitmq:rabbitmq /etc/rabbitmq/rabbitmq.conf /etc/rabbitmq/definitions.json && \
    chmod 0644 /etc/rabbitmq/rabbitmq.conf /etc/rabbitmq/definitions.json && \
    chmod 0755 /usr/local/bin/init-rabbitmq-users.sh
