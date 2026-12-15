package cl.duoc.eventomax.kafkaadmin;

import cl.duoc.eventomax.kafkaadmin.dto.ConsumerGroupDetailResponse;
import cl.duoc.eventomax.kafkaadmin.dto.ConsumerGroupOffsetResetResponse;
import cl.duoc.eventomax.kafkaadmin.dto.ConsumerGroupSummaryResponse;
import cl.duoc.eventomax.kafkaadmin.dto.TopicOperationResponse;
import cl.duoc.eventomax.kafkaadmin.dto.TopicResponse;
import cl.duoc.eventomax.kafkaadmin.dto.TopicSummaryResponse;
import cl.duoc.eventomax.kafkaadmin.exception.KafkaTimeoutException;
import cl.duoc.eventomax.kafkaadmin.service.KafkaAdminService;
import org.apache.kafka.clients.admin.AdminClient;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.webmvc.test.autoconfigure.AutoConfigureMockMvc;
import org.springframework.boot.webmvc.test.autoconfigure.MockMvcPrint;
import org.springframework.http.MediaType;
import org.springframework.security.access.AccessDeniedException;
import org.springframework.security.oauth2.jwt.BadJwtException;
import org.springframework.security.oauth2.jwt.Jwt;
import org.springframework.security.oauth2.jwt.JwtDecoder;
import org.springframework.test.context.bean.override.mockito.MockitoBean;
import org.springframework.test.web.servlet.MockMvc;

import java.time.Instant;
import java.util.Collections;
import java.util.List;
import java.util.Map;
import java.util.NoSuchElementException;

import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.when;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.*;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

@SpringBootTest(properties = {
        "spring.kafka.bootstrap-servers=localhost:9092",
        "ENTRA_ISSUER_URI=https://issuer.invalid",
        "ENTRA_AUDIENCE=api://eventomax"
})
@AutoConfigureMockMvc(print = MockMvcPrint.NONE)
class KafkaAdminHttpTest {

    @Autowired
    MockMvc mvc;

    @MockitoBean
    AdminClient adminClient;

    @MockitoBean
    KafkaAdminService kafkaAdminService;

    @MockitoBean
    JwtDecoder decoder;

    static final String BASE = "/api/kafka-admin";

    @BeforeEach
    void setupAdminAuth() {
        identity(List.of("Admin"), "access_as_user");
    }

    void identity(List<String> roles, String scope) {
        when(decoder.decode("test-token")).thenReturn(Jwt.withTokenValue("test-token")
                .header("alg", "RS256")
                .issuer("https://issuer.invalid")
                .audience(List.of("api://eventomax"))
                .subject("test-admin")
                .expiresAt(Instant.now().plusSeconds(120))
                .claim("roles", roles)
                .claim("scp", scope)
                .build());
    }

    @Test
    void withoutJwtIs401() throws Exception {
        mvc.perform(get(BASE + "/topics"))
                .andExpect(status().isUnauthorized());
    }

    @Test
    void invalidJwtIs401() throws Exception {
        when(decoder.decode("test-token")).thenThrow(new BadJwtException("invalid test token"));
        mvc.perform(get(BASE + "/topics")
                .header("Authorization", "Bearer test-token"))
                .andExpect(status().isUnauthorized());
    }

    @ParameterizedTest
    @ValueSource(strings = {"Productor", "Organizador", "Auditor", "Unknown"})
    void nonAdminRoleIs403(String role) throws Exception {
        identity(List.of(role), "access_as_user");
        mvc.perform(get(BASE + "/topics")
                .header("Authorization", "Bearer test-token"))
                .andExpect(status().isForbidden());
    }

    @Test
    void adminCanListTopics() throws Exception {
        when(kafkaAdminService.listTopics()).thenReturn(List.of(
                new TopicSummaryResponse("productions.events", false, 3),
                new TopicSummaryResponse("audit.timeline", false, 3)
        ));

        mvc.perform(get(BASE + "/topics")
                .header("Authorization", "Bearer test-token"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.length()").value(2))
                .andExpect(jsonPath("$[0].name").value("productions.events"))
                .andExpect(jsonPath("$[0].partitionsCount").value(3));
    }

    @Test
    void adminCanGetTopicDetail() throws Exception {
        when(kafkaAdminService.getTopic("productions.events")).thenReturn(
                new TopicResponse("productions.events", 3, 3, Collections.emptyList(), Map.of("retention.ms", "604800000"))
        );

        mvc.perform(get(BASE + "/topics/productions.events")
                .header("Authorization", "Bearer test-token"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.name").value("productions.events"))
                .andExpect(jsonPath("$.replicationFactor").value(3))
                .andExpect(jsonPath("$.configs['retention.ms']").value("604800000"));
    }

    @Test
    void adminCanCreateTopic() throws Exception {
        when(kafkaAdminService.createTopic(any())).thenReturn(
                new TopicOperationResponse("test.topic", "CREATED", "OK")
        );

        String payload = """
                {
                  "name": "test.topic",
                  "partitions": 3,
                  "replicationFactor": 3
                }
                """;

        mvc.perform(post(BASE + "/topics")
                .header("Authorization", "Bearer test-token")
                .contentType(MediaType.APPLICATION_JSON)
                .content(payload))
                .andExpect(status().isCreated())
                .andExpect(jsonPath("$.topic").value("test.topic"))
                .andExpect(jsonPath("$.status").value("CREATED"));
    }

    @Test
    void adminCanUpdateTopicConfigs() throws Exception {
        when(kafkaAdminService.updateTopicConfigs(eq("productions.events"), any())).thenReturn(
                new TopicOperationResponse("productions.events", "CONFIG_UPDATED", "Configuraciones actualizadas")
        );

        String payload = """
                {
                  "configs": {
                    "retention.ms": "604800000",
                    "cleanup.policy": "delete"
                  }
                }
                """;

        mvc.perform(put(BASE + "/topics/productions.events/configs")
                .header("Authorization", "Bearer test-token")
                .contentType(MediaType.APPLICATION_JSON)
                .content(payload))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.topic").value("productions.events"))
                .andExpect(jsonPath("$.status").value("CONFIG_UPDATED"));
    }

    @Test
    void adminCanUpdateTopicPartitions() throws Exception {
        when(kafkaAdminService.updateTopicPartitions(eq("productions.events"), any())).thenReturn(
                new TopicOperationResponse("productions.events", "PARTITIONS_UPDATED", "Particiones actualizadas a 6")
        );

        String payload = """
                {
                  "totalPartitions": 6
                }
                """;

        mvc.perform(put(BASE + "/topics/productions.events/partitions")
                .header("Authorization", "Bearer test-token")
                .contentType(MediaType.APPLICATION_JSON)
                .content(payload))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.topic").value("productions.events"))
                .andExpect(jsonPath("$.status").value("PARTITIONS_UPDATED"));
    }

    @Test
    void adminCanListConsumerGroups() throws Exception {
        when(kafkaAdminService.listConsumerGroups()).thenReturn(List.of(
                new ConsumerGroupSummaryResponse("report-group", "STABLE", false),
                new ConsumerGroupSummaryResponse("audit-group", "STABLE", false)
        ));

        mvc.perform(get(BASE + "/consumer-groups")
                .header("Authorization", "Bearer test-token"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.length()").value(2))
                .andExpect(jsonPath("$[0].groupId").value("report-group"))
                .andExpect(jsonPath("$[0].state").value("STABLE"));
    }

    @Test
    void adminCanGetConsumerGroupDetail() throws Exception {
        when(kafkaAdminService.getConsumerGroup("report-group")).thenReturn(
                new ConsumerGroupDetailResponse("report-group", "STABLE", "range", 1, List.of(
                        new ConsumerGroupDetailResponse.MemberInfoResponse("member-1", "client-1", "/127.0.0.1", List.of("productions.events-0"))
                ), 3L, List.of(
                        new ConsumerGroupDetailResponse.PartitionOffsetResponse("productions.events", 0, 12L, 15L, 3L)
                ))
        );

        mvc.perform(get(BASE + "/consumer-groups/report-group")
                .header("Authorization", "Bearer test-token"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.groupId").value("report-group"))
                .andExpect(jsonPath("$.state").value("STABLE"))
                .andExpect(jsonPath("$.totalLag").value(3))
                .andExpect(jsonPath("$.partitionOffsets[0].currentOffset").value(12))
                .andExpect(jsonPath("$.partitionOffsets[0].endOffset").value(15))
                .andExpect(jsonPath("$.partitionOffsets[0].lag").value(3))
                .andExpect(jsonPath("$.members[0].clientId").value("client-1"));
    }

    @Test
    void adminGetConsumerGroupDetailPreservesNullLagWhenUncommitted() throws Exception {
        when(kafkaAdminService.getConsumerGroup("audit-group-audit-retry")).thenReturn(
                new ConsumerGroupDetailResponse("audit-group-audit-retry", "STABLE", "range", 1, List.of(
                        new ConsumerGroupDetailResponse.MemberInfoResponse("member-1", "client-1", "/127.0.0.1", List.of("productions.events-0"))
                ), null, List.of(
                        new ConsumerGroupDetailResponse.PartitionOffsetResponse("productions.events", 0, null, 15L, null)
                ))
        );

        mvc.perform(get(BASE + "/consumer-groups/audit-group-audit-retry")
                .header("Authorization", "Bearer test-token"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.totalLag").value(org.hamcrest.Matchers.nullValue()))
                .andExpect(jsonPath("$.partitionOffsets[0].currentOffset").value(org.hamcrest.Matchers.nullValue()))
                .andExpect(jsonPath("$.partitionOffsets[0].endOffset").value(15))
                .andExpect(jsonPath("$.partitionOffsets[0].lag").value(org.hamcrest.Matchers.nullValue()));
    }

    @Test
    void invalidTopicNameIs400() throws Exception {
        String invalidPayload = """
                {
                  "name": "invalid topic with spaces!",
                  "partitions": 3,
                  "replicationFactor": 3
                }
                """;

        mvc.perform(post(BASE + "/topics")
                .header("Authorization", "Bearer test-token")
                .contentType(MediaType.APPLICATION_JSON)
                .content(invalidPayload))
                .andExpect(status().isBadRequest());
    }

    @Test
    void resetOffsetsWithoutJwtOrInvalidJwtIs401() throws Exception {
        String body = """
                {
                  "topic": "productions.events",
                  "partitions": [0],
                  "strategy": "EARLIEST"
                }
                """;
        mvc.perform(post(BASE + "/consumer-groups/eft-demo-replay/offsets/reset")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(body))
                .andExpect(status().isUnauthorized());

        when(decoder.decode("test-token")).thenThrow(new BadJwtException("expired"));
        mvc.perform(post(BASE + "/consumer-groups/eft-demo-replay/offsets/reset")
                        .header("Authorization", "Bearer test-token")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(body))
                .andExpect(status().isUnauthorized());
    }

    @Test
    void resetOffsetsNonAdminOrMissingScopeIs403() throws Exception {
        String body = """
                {
                  "topic": "productions.events",
                  "partitions": [0],
                  "strategy": "EARLIEST"
                }
                """;
        identity(List.of("Productor"), "access_as_user");
        mvc.perform(post(BASE + "/consumer-groups/eft-demo-replay/offsets/reset")
                        .header("Authorization", "Bearer test-token")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(body))
                .andExpect(status().isForbidden());

        identity(List.of("Admin"), "other_scope");
        mvc.perform(post(BASE + "/consumer-groups/eft-demo-replay/offsets/reset")
                        .header("Authorization", "Bearer test-token")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(body))
                .andExpect(status().isForbidden());
    }

    @Test
    void resetOffsetsAdminPreviewAndApplyReturn200() throws Exception {
        when(kafkaAdminService.resetConsumerGroupOffsets(eq("eft-demo-replay"), any()))
                .thenReturn(new ConsumerGroupOffsetResetResponse(
                        "eft-demo-replay", "productions.events", "EARLIEST", true, false,
                        "PREVIEW", "STABLE", "Vista previa",
                        List.of(new ConsumerGroupOffsetResetResponse.PartitionOffsetResetResult(
                                0, 12L, 0L, 15L, 0L, null, "PREVIEW", null))));

        String previewBody = """
                {
                  "topic": "productions.events",
                  "partitions": [0],
                  "strategy": "EARLIEST"
                }
                """;
        mvc.perform(post(BASE + "/consumer-groups/eft-demo-replay/offsets/reset")
                        .header("Authorization", "Bearer test-token")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(previewBody))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.dryRun").value(true))
                .andExpect(jsonPath("$.status").value("PREVIEW"))
                .andExpect(jsonPath("$.groupState").value("STABLE"));

        when(kafkaAdminService.resetConsumerGroupOffsets(eq("eft-demo-replay"), any()))
                .thenReturn(new ConsumerGroupOffsetResetResponse(
                        "eft-demo-replay", "productions.events", "EARLIEST", false, true,
                        "RESET_APPLIED", "EMPTY", "Aplicado",
                        List.of(new ConsumerGroupOffsetResetResponse.PartitionOffsetResetResult(
                                0, null, 0L, 15L, 0L, 0L, "APPLIED", null))));

        String applyBody = """
                {
                  "topic": "productions.events",
                  "partitions": [0],
                  "strategy": "EARLIEST",
                  "dryRun": false,
                  "confirm": true
                }
                """;
        mvc.perform(post(BASE + "/consumer-groups/eft-demo-replay/offsets/reset")
                        .header("Authorization", "Bearer test-token")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(applyBody))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.dryRun").value(false))
                .andExpect(jsonPath("$.applied").value(true))
                .andExpect(jsonPath("$.status").value("RESET_APPLIED"))
                .andExpect(jsonPath("$.partitions[0].verifiedOffset").value(0));
    }

    @Test
    void resetOffsetsInvalidJsonAndDomainErrorsMapCorrectly() throws Exception {
        String emptyPartitions = """
                {
                  "topic": "productions.events",
                  "partitions": [],
                  "strategy": "EARLIEST"
                }
                """;
        mvc.perform(post(BASE + "/consumer-groups/eft-demo-replay/offsets/reset")
                        .header("Authorization", "Bearer test-token")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(emptyPartitions))
                .andExpect(status().isBadRequest());

        String unknownProperty = """
                {
                  "topic": "productions.events",
                  "partitions": [0],
                  "strategy": "EARLIEST",
                  "unexpectedField": true
                }
                """;
        mvc.perform(post(BASE + "/consumer-groups/eft-demo-replay/offsets/reset")
                        .header("Authorization", "Bearer test-token")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(unknownProperty))
                .andExpect(status().isBadRequest());

        String validBody = """
                {
                  "topic": "productions.events",
                  "partitions": [0],
                  "strategy": "EARLIEST",
                  "dryRun": false,
                  "confirm": true
                }
                """;

        when(kafkaAdminService.resetConsumerGroupOffsets(eq("report-group"), any()))
                .thenThrow(new AccessDeniedException("Grupo protegido"));
        mvc.perform(post(BASE + "/consumer-groups/report-group/offsets/reset")
                        .header("Authorization", "Bearer test-token")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(validBody))
                .andExpect(status().isForbidden());

        when(kafkaAdminService.resetConsumerGroupOffsets(eq("eft-demo-missing"), any()))
                .thenThrow(new NoSuchElementException("No existe"));
        mvc.perform(post(BASE + "/consumer-groups/eft-demo-missing/offsets/reset")
                        .header("Authorization", "Bearer test-token")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(validBody))
                .andExpect(status().isNotFound());

        when(kafkaAdminService.resetConsumerGroupOffsets(eq("eft-demo-active"), any()))
                .thenThrow(new IllegalStateException("Grupo activo"));
        mvc.perform(post(BASE + "/consumer-groups/eft-demo-active/offsets/reset")
                        .header("Authorization", "Bearer test-token")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(validBody))
                .andExpect(status().isConflict());

        when(kafkaAdminService.resetConsumerGroupOffsets(eq("eft-demo-timeout"), any()))
                .thenThrow(new KafkaTimeoutException("Timeout", new RuntimeException("t")));
        mvc.perform(post(BASE + "/consumer-groups/eft-demo-timeout/offsets/reset")
                        .header("Authorization", "Bearer test-token")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(validBody))
                .andExpect(status().isGatewayTimeout());
    }
}
