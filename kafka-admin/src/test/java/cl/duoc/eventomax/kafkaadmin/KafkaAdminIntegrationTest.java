package cl.duoc.eventomax.kafkaadmin;

import org.apache.kafka.clients.admin.AdminClient;
import org.apache.kafka.clients.admin.ConsumerGroupDescription;
import org.apache.kafka.clients.admin.NewTopic;
import org.apache.kafka.clients.consumer.ConsumerConfig;
import org.apache.kafka.clients.consumer.ConsumerRecord;
import org.apache.kafka.clients.consumer.ConsumerRecords;
import org.apache.kafka.clients.consumer.KafkaConsumer;
import org.apache.kafka.clients.consumer.OffsetAndMetadata;
import org.apache.kafka.clients.producer.KafkaProducer;
import org.apache.kafka.clients.producer.ProducerConfig;
import org.apache.kafka.clients.producer.ProducerRecord;
import org.apache.kafka.common.ConsumerGroupState;
import org.apache.kafka.common.TopicPartition;
import org.apache.kafka.common.serialization.StringDeserializer;
import org.apache.kafka.common.serialization.StringSerializer;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.MethodOrderer;
import org.junit.jupiter.api.Order;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.TestMethodOrder;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.webmvc.test.autoconfigure.AutoConfigureMockMvc;
import org.springframework.boot.webmvc.test.autoconfigure.MockMvcPrint;
import org.springframework.http.MediaType;
import org.springframework.security.oauth2.jwt.Jwt;
import org.springframework.security.oauth2.jwt.JwtDecoder;
import org.springframework.test.annotation.DirtiesContext;
import org.springframework.test.context.DynamicPropertyRegistry;
import org.springframework.test.context.DynamicPropertySource;
import org.springframework.test.context.bean.override.mockito.MockitoBean;
import org.springframework.test.web.servlet.MockMvc;
import org.testcontainers.junit.jupiter.Container;
import org.testcontainers.junit.jupiter.Testcontainers;
import org.testcontainers.kafka.ConfluentKafkaContainer;

import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.concurrent.TimeUnit;

import static org.assertj.core.api.Assertions.assertThat;
import static org.hamcrest.Matchers.containsString;
import static org.hamcrest.Matchers.not;
import static org.hamcrest.Matchers.nullValue;
import static org.mockito.Mockito.when;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

@SpringBootTest(properties = {
        "ENTRA_ISSUER_URI=https://issuer.invalid",
        "ENTRA_AUDIENCE=api://eventomax"
})
@AutoConfigureMockMvc(print = MockMvcPrint.NONE)
@Testcontainers
@DirtiesContext
@TestMethodOrder(MethodOrderer.OrderAnnotation.class)
class KafkaAdminIntegrationTest {

    private static final String TOPIC = "eft.replay.test";
    private static final String REPLAY_GROUP = "eft-demo-replay";
    private static final String ACTIVE_GROUP = "eft-demo-active";

    @Container
    static final ConfluentKafkaContainer KAFKA = new ConfluentKafkaContainer("confluentinc/cp-kafka:7.8.11");

    @DynamicPropertySource
    static void kafkaProperties(DynamicPropertyRegistry registry) {
        if (!KAFKA.isRunning()) {
            throw new IllegalStateException("Testcontainers Kafka debe estar activo antes de iniciar el contexto.");
        }
        String bootstrap = KAFKA.getBootstrapServers();
        if (bootstrap.contains(":9092") || bootstrap.contains(":29092")) {
            throw new IllegalStateException("Bootstrap efímero inválido: " + bootstrap);
        }
        registry.add("spring.kafka.bootstrap-servers", () -> bootstrap);
    }

    @Autowired
    private MockMvc mvc;

    @Autowired
    private AdminClient adminClient;

    @MockitoBean
    private JwtDecoder decoder;

    @BeforeAll
    static void seedTopicAndInitialConsumerCommit() throws Exception {
        String bootstrap = KAFKA.getBootstrapServers();
        try (AdminClient admin = AdminClient.create(Map.of("bootstrap.servers", bootstrap))) {
            admin.createTopics(List.of(new NewTopic(TOPIC, 3, (short) 1)))
                    .all().get(15, TimeUnit.SECONDS);
        }

        // Publicar 2 registros por partición (offsets 0 y 1 en particiones 0, 1 y 2)
        try (var producer = new KafkaProducer<String, String>(
                Map.of(ProducerConfig.BOOTSTRAP_SERVERS_CONFIG, bootstrap, ProducerConfig.ACKS_CONFIG, "all"),
                new StringSerializer(),
                new StringSerializer())) {
            for (int p = 0; p < 3; p++) {
                for (int seq = 0; seq < 2; seq++) {
                    String key = "prod-" + p;
                    String value = "evt-p" + p + "-seq" + seq;
                    producer.send(new ProducerRecord<>(TOPIC, p, key, value)).get(10, TimeUnit.SECONDS);
                }
            }
        }

        // Consumir los 6 registros con eft-demo-replay, confirmar commits (offset 2 en cada partición) y cerrar (EMPTY)
        List<String> consumed = consumeAndCommit(bootstrap, REPLAY_GROUP, "earliest", 6);
        assertThat(consumed).hasSize(6);
    }

    @BeforeEach
    void setupAdminJwt() {
        when(decoder.decode("test-token")).thenReturn(Jwt.withTokenValue("test-token")
                .header("alg", "RS256")
                .issuer("https://issuer.invalid")
                .audience(List.of("api://eventomax"))
                .subject("test-admin")
                .expiresAt(Instant.now().plusSeconds(300))
                .claim("roles", List.of("Admin"))
                .claim("scp", "access_as_user")
                .build());
    }

    @Test
    @Order(1)
    void previewDoesNotMutateOffsetsInRealBroker() throws Exception {
        String previewBody = """
                {
                  "topic": "%s",
                  "partitions": [0, 1, 2],
                  "strategy": "EARLIEST"
                }
                """.formatted(TOPIC);

        mvc.perform(post("/api/kafka-admin/consumer-groups/" + REPLAY_GROUP + "/offsets/reset")
                        .header("Authorization", "Bearer test-token")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(previewBody))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.dryRun").value(true))
                .andExpect(jsonPath("$.applied").value(false))
                .andExpect(jsonPath("$.status").value("PREVIEW"))
                .andExpect(jsonPath("$.groupState").value("EMPTY"))
                .andExpect(jsonPath("$.partitions.length()").value(3))
                .andExpect(jsonPath("$.partitions[0].previousOffset").value(2))
                .andExpect(jsonPath("$.partitions[0].earliestOffset").value(0))
                .andExpect(jsonPath("$.partitions[0].latestOffset").value(2))
                .andExpect(jsonPath("$.partitions[0].targetOffset").value(0))
                .andExpect(jsonPath("$.partitions[0].verifiedOffset").value(nullValue()));

        Map<TopicPartition, OffsetAndMetadata> committed = adminClient.listConsumerGroupOffsets(REPLAY_GROUP)
                .partitionsToOffsetAndMetadata().get(10, TimeUnit.SECONDS);
        assertThat(committed.get(new TopicPartition(TOPIC, 0)).offset()).isEqualTo(2L);
        assertThat(committed.get(new TopicPartition(TOPIC, 1)).offset()).isEqualTo(2L);
        assertThat(committed.get(new TopicPartition(TOPIC, 2)).offset()).isEqualTo(2L);
    }

    @Test
    @Order(2)
    void activeGroupAllowsPreview200AndRejectsApplyWith409() throws Exception {
        try (var activeConsumer = new KafkaConsumer<String, String>(
                Map.of(
                        ConsumerConfig.BOOTSTRAP_SERVERS_CONFIG, KAFKA.getBootstrapServers(),
                        ConsumerConfig.GROUP_ID_CONFIG, ACTIVE_GROUP,
                        ConsumerConfig.AUTO_OFFSET_RESET_CONFIG, "earliest",
                        ConsumerConfig.ENABLE_AUTO_COMMIT_CONFIG, "false"),
                new StringDeserializer(),
                new StringDeserializer())) {
            activeConsumer.subscribe(List.of(TOPIC));
            long deadline = System.currentTimeMillis() + 15_000;
            while (activeConsumer.assignment().size() < 3 && System.currentTimeMillis() < deadline) {
                activeConsumer.poll(Duration.ofMillis(200));
            }
            assertThat(activeConsumer.assignment()).hasSize(3);

            String previewBody = """
                    {
                      "topic": "%s",
                      "partitions": [0, 1, 2],
                      "strategy": "EARLIEST",
                      "dryRun": true
                    }
                    """.formatted(TOPIC);
            mvc.perform(post("/api/kafka-admin/consumer-groups/" + ACTIVE_GROUP + "/offsets/reset")
                            .header("Authorization", "Bearer test-token")
                            .contentType(MediaType.APPLICATION_JSON)
                            .content(previewBody))
                    .andExpect(status().isOk())
                    .andExpect(jsonPath("$.status").value("PREVIEW"))
                    .andExpect(jsonPath("$.groupState").value("STABLE"));

            String applyBody = """
                    {
                      "topic": "%s",
                      "partitions": [0, 1, 2],
                      "strategy": "EARLIEST",
                      "dryRun": false,
                      "confirm": true
                    }
                    """.formatted(TOPIC);
            mvc.perform(post("/api/kafka-admin/consumer-groups/" + ACTIVE_GROUP + "/offsets/reset")
                            .header("Authorization", "Bearer test-token")
                            .contentType(MediaType.APPLICATION_JSON)
                            .content(applyBody))
                    .andExpect(status().isConflict());
        }
    }

    @Test
    @Order(3)
    void resetEarliestAllowsReconsumingExactSameRecords() throws Exception {
        String applyBody = """
                {
                  "topic": "%s",
                  "partitions": [0, 1, 2],
                  "strategy": "EARLIEST",
                  "dryRun": false,
                  "confirm": true
                }
                """.formatted(TOPIC);

        mvc.perform(post("/api/kafka-admin/consumer-groups/" + REPLAY_GROUP + "/offsets/reset")
                        .header("Authorization", "Bearer test-token")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(applyBody))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.dryRun").value(false))
                .andExpect(jsonPath("$.applied").value(true))
                .andExpect(jsonPath("$.status").value("RESET_APPLIED"))
                .andExpect(jsonPath("$.partitions[0].previousOffset").value(2))
                .andExpect(jsonPath("$.partitions[0].targetOffset").value(0))
                .andExpect(jsonPath("$.partitions[0].verifiedOffset").value(0))
                .andExpect(jsonPath("$.partitions[0].status").value("APPLIED"));

        // Con auto.offset.reset=none, el consumidor solo puede leer desde el offset alterado por kafka-admin
        List<String> replayed = consumeAndCommit(KAFKA.getBootstrapServers(), REPLAY_GROUP, "none", 6);
        assertThat(replayed).containsExactlyInAnyOrder(
                "evt-p0-seq0", "evt-p0-seq1",
                "evt-p1-seq0", "evt-p1-seq1",
                "evt-p2-seq0", "evt-p2-seq1"
        );
    }

    @Test
    @Order(4)
    void resetExplicitOffsetReplaysFromExactOffset() throws Exception {
        String offsetBody = """
                {
                  "topic": "%s",
                  "partitions": [0, 1, 2],
                  "strategy": "OFFSET",
                  "targetOffset": 1,
                  "dryRun": false,
                  "confirm": true
                }
                """.formatted(TOPIC);

        mvc.perform(post("/api/kafka-admin/consumer-groups/" + REPLAY_GROUP + "/offsets/reset")
                        .header("Authorization", "Bearer test-token")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(offsetBody))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.status").value("RESET_APPLIED"))
                .andExpect(jsonPath("$.partitions[0].previousOffset").value(2))
                .andExpect(jsonPath("$.partitions[0].targetOffset").value(1))
                .andExpect(jsonPath("$.partitions[0].verifiedOffset").value(1));

        List<String> partialReplay = consumeAndCommit(KAFKA.getBootstrapServers(), REPLAY_GROUP, "none", 3);
        assertThat(partialReplay).containsExactlyInAnyOrder("evt-p0-seq1", "evt-p1-seq1", "evt-p2-seq1");
    }

    @Test
    @Order(5)
    void resetLatestMovesToLogEndAndSkipsOldRecords() throws Exception {
        // Primero volvemos a offset 1 para comprobar que LATEST avanza a 2
        String prepareBody = """
                {
                  "topic": "%s",
                  "partitions": [0, 1, 2],
                  "strategy": "OFFSET",
                  "targetOffset": 1,
                  "dryRun": false,
                  "confirm": true
                }
                """.formatted(TOPIC);
        mvc.perform(post("/api/kafka-admin/consumer-groups/" + REPLAY_GROUP + "/offsets/reset")
                        .header("Authorization", "Bearer test-token")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(prepareBody))
                .andExpect(status().isOk());

        String latestBody = """
                {
                  "topic": "%s",
                  "partitions": [0, 1, 2],
                  "strategy": "LATEST",
                  "dryRun": false,
                  "confirm": true
                }
                """.formatted(TOPIC);
        mvc.perform(post("/api/kafka-admin/consumer-groups/" + REPLAY_GROUP + "/offsets/reset")
                        .header("Authorization", "Bearer test-token")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(latestBody))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.status").value("RESET_APPLIED"))
                .andExpect(jsonPath("$.partitions[0].previousOffset").value(1))
                .andExpect(jsonPath("$.partitions[0].targetOffset").value(2))
                .andExpect(jsonPath("$.partitions[0].verifiedOffset").value(2));

        List<String> nothingAfterLatest = consumeWithTimeout(KAFKA.getBootstrapServers(), REPLAY_GROUP, "none", 1500);
        assertThat(nothingAfterLatest).isEmpty();
    }

    @Test
    @Order(6)
    void nonexistentGroupReportedAsDeadByBrokerReturns404AndProtectedReturnsGeneric403() throws Exception {
        String missingGroup = "eft-demo-never-existed";
        ConsumerGroupDescription rawDesc = adminClient.describeConsumerGroups(List.of(missingGroup))
                .all().get(10, TimeUnit.SECONDS).get(missingGroup);
        assertThat(rawDesc).isNotNull();
        assertThat(rawDesc.state()).isEqualTo(ConsumerGroupState.DEAD);

        String previewBody = """
                {
                  "topic": "%s",
                  "partitions": [0],
                  "strategy": "EARLIEST"
                }
                """.formatted(TOPIC);

        mvc.perform(post("/api/kafka-admin/consumer-groups/" + missingGroup + "/offsets/reset")
                        .header("Authorization", "Bearer test-token")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(previewBody))
                .andExpect(status().isNotFound());

        mvc.perform(post("/api/kafka-admin/consumer-groups/report-group/offsets/reset")
                        .header("Authorization", "Bearer test-token")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(previewBody))
                .andExpect(status().isForbidden())
                .andExpect(jsonPath("$.error", not(containsString("report-group"))))
                .andExpect(jsonPath("$.error", not(containsString("eft-demo-"))));

        mvc.perform(post("/api/kafka-admin/consumer-groups/unauthorized-group/offsets/reset")
                        .header("Authorization", "Bearer test-token")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(previewBody))
                .andExpect(status().isForbidden())
                .andExpect(jsonPath("$.error", not(containsString("unauthorized-group"))))
                .andExpect(jsonPath("$.error", not(containsString("eft-demo-"))));
    }

    private static List<String> consumeAndCommit(
            String bootstrap, String groupId, String autoOffsetReset, int expectedCount) {
        List<String> values = new ArrayList<>();
        try (var consumer = new KafkaConsumer<String, String>(
                Map.of(
                        ConsumerConfig.BOOTSTRAP_SERVERS_CONFIG, bootstrap,
                        ConsumerConfig.GROUP_ID_CONFIG, groupId,
                        ConsumerConfig.AUTO_OFFSET_RESET_CONFIG, autoOffsetReset,
                        ConsumerConfig.ENABLE_AUTO_COMMIT_CONFIG, "false"),
                new StringDeserializer(),
                new StringDeserializer())) {
            consumer.subscribe(List.of(TOPIC));
            long deadline = System.currentTimeMillis() + 20_000;
            while (values.size() < expectedCount && System.currentTimeMillis() < deadline) {
                ConsumerRecords<String, String> records = consumer.poll(Duration.ofMillis(300));
                for (ConsumerRecord<String, String> rec : records) {
                    values.add(rec.value());
                }
            }
            consumer.commitSync(Duration.ofSeconds(10));
        }
        return values;
    }

    private static List<String> consumeWithTimeout(
            String bootstrap, String groupId, String autoOffsetReset, long waitMs) {
        List<String> values = new ArrayList<>();
        try (var consumer = new KafkaConsumer<String, String>(
                Map.of(
                        ConsumerConfig.BOOTSTRAP_SERVERS_CONFIG, bootstrap,
                        ConsumerConfig.GROUP_ID_CONFIG, groupId,
                        ConsumerConfig.AUTO_OFFSET_RESET_CONFIG, autoOffsetReset,
                        ConsumerConfig.ENABLE_AUTO_COMMIT_CONFIG, "false"),
                new StringDeserializer(),
                new StringDeserializer())) {
            consumer.subscribe(List.of(TOPIC));
            long deadline = System.currentTimeMillis() + waitMs;
            while (System.currentTimeMillis() < deadline) {
                ConsumerRecords<String, String> records = consumer.poll(Duration.ofMillis(200));
                for (ConsumerRecord<String, String> rec : records) {
                    values.add(rec.value());
                }
            }
        }
        return values;
    }
}
