FROM confluentinc/cp-kafka:7.8.11

# Self-contained Kafka topic initializer (3 brokers, RF=3, minISR=2; zero bind mounts).
USER root
COPY kafka/init-topics.sh /usr/local/bin/init-topics.sh
RUN sed -i 's/\r$//' /usr/local/bin/init-topics.sh && \
    chmod 0755 /usr/local/bin/init-topics.sh
USER appuser

ENTRYPOINT ["/bin/bash", "/usr/local/bin/init-topics.sh"]
