package cl.duoc.eventomax.kafkaadmin;

import cl.duoc.eventomax.kafkaadmin.dto.ConsumerGroupDetailResponse;
import cl.duoc.eventomax.kafkaadmin.dto.ConsumerGroupOffsetResetRequest;
import cl.duoc.eventomax.kafkaadmin.dto.ConsumerGroupOffsetResetResponse;
import cl.duoc.eventomax.kafkaadmin.dto.TopicConfigUpdateRequest;
import cl.duoc.eventomax.kafkaadmin.dto.TopicOperationResponse;
import cl.duoc.eventomax.kafkaadmin.dto.TopicPartitionsUpdateRequest;
import cl.duoc.eventomax.kafkaadmin.exception.KafkaTimeoutException;
import cl.duoc.eventomax.kafkaadmin.service.KafkaAdminService;
import org.apache.kafka.clients.admin.AdminClient;
import org.apache.kafka.clients.admin.AlterConfigsResult;
import org.apache.kafka.clients.admin.AlterConsumerGroupOffsetsResult;
import org.apache.kafka.clients.admin.ConsumerGroupDescription;
import org.apache.kafka.clients.admin.CreatePartitionsResult;
import org.apache.kafka.clients.admin.DescribeConsumerGroupsResult;
import org.apache.kafka.clients.admin.DescribeTopicsResult;
import org.apache.kafka.clients.admin.ListConsumerGroupOffsetsResult;
import org.apache.kafka.clients.admin.ListOffsetsResult;
import org.apache.kafka.clients.admin.MemberAssignment;
import org.apache.kafka.clients.admin.MemberDescription;
import org.apache.kafka.clients.admin.OffsetSpec;
import org.apache.kafka.clients.admin.TopicDescription;
import org.apache.kafka.clients.consumer.OffsetAndMetadata;
import org.apache.kafka.common.ConsumerGroupState;
import org.apache.kafka.common.KafkaFuture;
import org.apache.kafka.common.Node;
import org.apache.kafka.common.TopicPartition;
import org.apache.kafka.common.TopicPartitionInfo;
import org.apache.kafka.common.errors.GroupIdNotFoundException;
import org.apache.kafka.common.errors.UnknownTopicOrPartitionException;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;
import org.springframework.security.access.AccessDeniedException;

import java.util.Collections;
import java.util.List;
import java.util.Map;
import java.util.NoSuchElementException;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.TimeoutException;

import static org.junit.jupiter.api.Assertions.*;
import static org.mockito.ArgumentMatchers.anyMap;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.ArgumentMatchers.argThat;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.*;

class KafkaAdminServiceTest {

    private AdminClient adminClient;
    private KafkaAdminService service;

    @BeforeEach
    void setUp() {
        adminClient = mock(AdminClient.class);
        service = new KafkaAdminService(adminClient);
    }

    @ParameterizedTest
    @ValueSource(strings = {
            "productions.events",
            "audit.timeline",
            "productions.events.report.DLT",
            "productions.events-audit-retry",
            "productions.events-audit-dlt"
    })
    void deletingProtectedTopicsThrowsException(String topic) {
        assertThrows(IllegalArgumentException.class, () -> service.deleteTopic(topic));
    }

    @ParameterizedTest
    @ValueSource(strings = {
            "report-group",
            "report-service-group",
            "audit-group",
            "audit-service-group",
            "audit-timeline-group",
            "audit-group-audit-retry"
    })
    void deletingProtectedConsumerGroupsThrowsException(String groupId) {
        assertThrows(IllegalArgumentException.class, () -> service.deleteConsumerGroup(groupId));
    }

    @Test
    void getConsumerGroupCalculatesOffsetsAndLag() {
        var tp0 = new TopicPartition("productions.events", 0);
        var tp1 = new TopicPartition("productions.events", 1);

        var desc = new ConsumerGroupDescription(
                "report-group",
                false,
                Collections.emptyList(),
                "range",
                ConsumerGroupState.STABLE,
                new Node(1, "kafka-1", 29092)
        );
        var describeResult = mock(DescribeConsumerGroupsResult.class);
        when(describeResult.all()).thenReturn(KafkaFuture.completedFuture(Map.of("report-group", desc)));
        when(adminClient.describeConsumerGroups(Collections.singletonList("report-group"))).thenReturn(describeResult);

        var offsetsResult = mock(ListConsumerGroupOffsetsResult.class);
        when(offsetsResult.partitionsToOffsetAndMetadata()).thenReturn(KafkaFuture.completedFuture(Map.of(
                tp0, new OffsetAndMetadata(42L),
                tp1, new OffsetAndMetadata(10L)
        )));
        when(adminClient.listConsumerGroupOffsets("report-group")).thenReturn(offsetsResult);

        var listOffsetsResult = mock(ListOffsetsResult.class);
        when(listOffsetsResult.all()).thenReturn(KafkaFuture.completedFuture(Map.of(
                tp0, new ListOffsetsResult.ListOffsetsResultInfo(47L, 0L, Optional.empty()),
                tp1, new ListOffsetsResult.ListOffsetsResultInfo(10L, 0L, Optional.empty())
        )));
        when(adminClient.listOffsets(anyMap())).thenReturn(listOffsetsResult);

        ConsumerGroupDetailResponse detail = service.getConsumerGroup("report-group");

        assertEquals("report-group", detail.groupId());
        assertEquals("STABLE", detail.state());
        assertEquals(5L, detail.totalLag());
        assertEquals(2, detail.partitionOffsets().size());
        assertEquals(42L, detail.partitionOffsets().get(0).currentOffset());
        assertEquals(47L, detail.partitionOffsets().get(0).endOffset());
        assertEquals(5L, detail.partitionOffsets().get(0).lag());
        assertEquals(0L, detail.partitionOffsets().get(1).lag());
    }

    @Test
    void getConsumerGroupReturnsNullLagWhenNoOffsetsAreCommitted() {
        var tp0 = new TopicPartition("productions.events", 0);
        var member = new MemberDescription(
                "member-1", "client-1", "/127.0.0.1",
                new MemberAssignment(Set.of(tp0)));
        var desc = new ConsumerGroupDescription(
                "audit-group-audit-retry",
                false,
                List.of(member),
                "range",
                ConsumerGroupState.STABLE,
                new Node(1, "kafka-1", 29092)
        );
        var describeResult = mock(DescribeConsumerGroupsResult.class);
        when(describeResult.all()).thenReturn(KafkaFuture.completedFuture(Map.of("audit-group-audit-retry", desc)));
        when(adminClient.describeConsumerGroups(Collections.singletonList("audit-group-audit-retry")))
                .thenReturn(describeResult);

        var offsetsResult = mock(ListConsumerGroupOffsetsResult.class);
        when(offsetsResult.partitionsToOffsetAndMetadata()).thenReturn(KafkaFuture.completedFuture(Map.of()));
        when(adminClient.listConsumerGroupOffsets("audit-group-audit-retry")).thenReturn(offsetsResult);

        var listOffsetsResult = mock(ListOffsetsResult.class);
        when(listOffsetsResult.all()).thenReturn(KafkaFuture.completedFuture(Map.of(
                tp0, new ListOffsetsResult.ListOffsetsResultInfo(14L, 0L, Optional.empty())
        )));
        when(adminClient.listOffsets(anyMap())).thenReturn(listOffsetsResult);

        ConsumerGroupDetailResponse detail = service.getConsumerGroup("audit-group-audit-retry");

        assertNull(detail.totalLag());
        assertEquals(1, detail.partitionOffsets().size());
        assertNull(detail.partitionOffsets().get(0).currentOffset());
        assertEquals(14L, detail.partitionOffsets().get(0).endOffset());
        assertNull(detail.partitionOffsets().get(0).lag());
    }

    @Test
    void getConsumerGroupReturnsNullTotalLagWhenPartitionsMixCommittedAndUncommitted() {
        var tp0 = new TopicPartition("productions.events", 0);
        var tp1 = new TopicPartition("productions.events", 1);
        var member = new MemberDescription(
                "member-1", "client-1", "/127.0.0.1",
                new MemberAssignment(Set.of(tp0, tp1)));
        var desc = new ConsumerGroupDescription(
                "eft-demo-mixed",
                false,
                List.of(member),
                "range",
                ConsumerGroupState.STABLE,
                new Node(1, "kafka-1", 29092)
        );
        var describeResult = mock(DescribeConsumerGroupsResult.class);
        when(describeResult.all()).thenReturn(KafkaFuture.completedFuture(Map.of("eft-demo-mixed", desc)));
        when(adminClient.describeConsumerGroups(Collections.singletonList("eft-demo-mixed")))
                .thenReturn(describeResult);

        var offsetsResult = mock(ListConsumerGroupOffsetsResult.class);
        when(offsetsResult.partitionsToOffsetAndMetadata()).thenReturn(KafkaFuture.completedFuture(Map.of(
                tp0, new OffsetAndMetadata(10L)
        )));
        when(adminClient.listConsumerGroupOffsets("eft-demo-mixed")).thenReturn(offsetsResult);

        var listOffsetsResult = mock(ListOffsetsResult.class);
        when(listOffsetsResult.all()).thenReturn(KafkaFuture.completedFuture(Map.of(
                tp0, new ListOffsetsResult.ListOffsetsResultInfo(10L, 0L, Optional.empty()),
                tp1, new ListOffsetsResult.ListOffsetsResultInfo(5L, 0L, Optional.empty())
        )));
        when(adminClient.listOffsets(anyMap())).thenReturn(listOffsetsResult);

        ConsumerGroupDetailResponse detail = service.getConsumerGroup("eft-demo-mixed");

        assertNull(detail.totalLag());
        assertEquals(0L, detail.partitionOffsets().get(0).lag());
        assertNull(detail.partitionOffsets().get(1).currentOffset());
        assertNull(detail.partitionOffsets().get(1).lag());
    }

    @Test
    void updateTopicConfigsWithAllowedKeysSucceeds() {
        AlterConfigsResult mockResult = mock(AlterConfigsResult.class);
        when(mockResult.all()).thenReturn(KafkaFuture.completedFuture(null));
        when(adminClient.incrementalAlterConfigs(anyMap())).thenReturn(mockResult);

        TopicConfigUpdateRequest request = new TopicConfigUpdateRequest(Map.of(
                "retention.ms", "86400000",
                "cleanup.policy", "compact,delete"
        ));

        TopicOperationResponse response = service.updateTopicConfigs("custom.topic", request);

        assertEquals("custom.topic", response.topic());
        assertEquals("CONFIG_UPDATED", response.status());
        verify(adminClient, times(1)).incrementalAlterConfigs(anyMap());
    }

    @Test
    void updateTopicConfigsWithForbiddenKeyThrowsException() {
        TopicConfigUpdateRequest request = new TopicConfigUpdateRequest(Map.of(
                "untrusted.broker.property", "true"
        ));

        assertThrows(IllegalArgumentException.class,
                () -> service.updateTopicConfigs("custom.topic", request));
        verifyNoInteractions(adminClient);
    }

    @Test
    void updateTopicPartitionsSucceeds() {
        CreatePartitionsResult mockResult = mock(CreatePartitionsResult.class);
        when(mockResult.all()).thenReturn(KafkaFuture.completedFuture(null));
        when(adminClient.createPartitions(anyMap())).thenReturn(mockResult);

        TopicPartitionsUpdateRequest request = new TopicPartitionsUpdateRequest(6);
        TopicOperationResponse response = service.updateTopicPartitions("custom.topic", request);

        assertEquals("custom.topic", response.topic());
        assertEquals("PARTITIONS_UPDATED", response.status());
        verify(adminClient, times(1)).createPartitions(anyMap());
    }

    @Test
    void resetOffsetsPreviewAllowsEmptyGroupAndPartitionWithoutPreviousCommit() {
        String groupId = "eft-demo-replay";
        String topic = "productions.events";
        var tp0 = new TopicPartition(topic, 0);
        var tp1 = new TopicPartition(topic, 1);

        mockGroup(groupId, ConsumerGroupState.EMPTY, Collections.emptyList());
        mockTopic(topic, 0, 1, 2);
        mockCommittedOffsets(groupId, Map.of(tp0, new OffsetAndMetadata(10L)));
        mockOffsetBounds(Map.of(tp0, 0L, tp1, 2L), Map.of(tp0, 20L, tp1, 8L));

        var request = new ConsumerGroupOffsetResetRequest(
                topic, List.of(0, 1), ConsumerGroupOffsetResetRequest.ResetStrategy.EARLIEST, null, null, null);

        ConsumerGroupOffsetResetResponse response = service.resetConsumerGroupOffsets(groupId, request);

        assertTrue(response.dryRun());
        assertFalse(response.applied());
        assertEquals("PREVIEW", response.status());
        assertEquals("EMPTY", response.groupState());
        assertEquals(2, response.partitions().size());
        assertEquals(10L, response.partitions().get(0).previousOffset());
        assertEquals(0L, response.partitions().get(0).targetOffset());
        assertNull(response.partitions().get(0).verifiedOffset());
        assertNull(response.partitions().get(1).previousOffset());
        assertEquals(2L, response.partitions().get(1).targetOffset());
        verify(adminClient, never()).alterConsumerGroupOffsets(anyString(), anyMap());
    }

    @Test
    void resetOffsetsPreviewOnActiveGroupReturns200WithGroupState() {
        String groupId = "eft-demo-active";
        String topic = "productions.events";
        var tp0 = new TopicPartition(topic, 0);
        var member = new MemberDescription("m-1", "client-1", "/127.0.0.1", new MemberAssignment(Set.of(tp0)));

        mockGroup(groupId, ConsumerGroupState.STABLE, List.of(member));
        mockTopic(topic, 0, 1, 2);
        mockCommittedOffsets(groupId, Map.of(tp0, new OffsetAndMetadata(5L)));
        mockOffsetBounds(Map.of(tp0, 0L), Map.of(tp0, 15L));

        var request = new ConsumerGroupOffsetResetRequest(
                topic, List.of(0), ConsumerGroupOffsetResetRequest.ResetStrategy.LATEST, null, true, false);

        ConsumerGroupOffsetResetResponse response = service.resetConsumerGroupOffsets(groupId, request);

        assertTrue(response.dryRun());
        assertFalse(response.applied());
        assertEquals("PREVIEW", response.status());
        assertEquals("STABLE", response.groupState());
        assertEquals(15L, response.partitions().get(0).targetOffset());
        verify(adminClient, never()).alterConsumerGroupOffsets(anyString(), anyMap());
    }

    @Test
    void resetOffsetsApplyEarliestOnEmptyGroupAltersAndVerifiesIncludingUncommittedPartition() {
        String groupId = "eft-demo-replay";
        String topic = "productions.events";
        var tp0 = new TopicPartition(topic, 0);
        var tp1 = new TopicPartition(topic, 1);

        mockGroup(groupId, ConsumerGroupState.EMPTY, Collections.emptyList());
        mockTopic(topic, 0, 1, 2);
        mockOffsetBounds(Map.of(tp0, 0L, tp1, 3L), Map.of(tp0, 25L, tp1, 10L));

        var beforeResult = mock(ListConsumerGroupOffsetsResult.class);
        when(beforeResult.partitionsToOffsetAndMetadata()).thenReturn(
                KafkaFuture.completedFuture(Map.of(tp0, new OffsetAndMetadata(12L))));
        var afterResult = mock(ListConsumerGroupOffsetsResult.class);
        when(afterResult.partitionsToOffsetAndMetadata()).thenReturn(
                KafkaFuture.completedFuture(Map.of(
                        tp0, new OffsetAndMetadata(0L),
                        tp1, new OffsetAndMetadata(3L))));
        when(adminClient.listConsumerGroupOffsets(groupId)).thenReturn(beforeResult, afterResult);

        var alterResult = mock(AlterConsumerGroupOffsetsResult.class);
        when(alterResult.partitionResult(tp0)).thenReturn(KafkaFuture.completedFuture(null));
        when(alterResult.partitionResult(tp1)).thenReturn(KafkaFuture.completedFuture(null));
        when(adminClient.alterConsumerGroupOffsets(eq(groupId), anyMap())).thenReturn(alterResult);

        var request = new ConsumerGroupOffsetResetRequest(
                topic, List.of(0, 1), ConsumerGroupOffsetResetRequest.ResetStrategy.EARLIEST, null, false, true);

        ConsumerGroupOffsetResetResponse response = service.resetConsumerGroupOffsets(groupId, request);

        assertFalse(response.dryRun());
        assertTrue(response.applied());
        assertEquals("RESET_APPLIED", response.status());
        assertEquals(12L, response.partitions().get(0).previousOffset());
        assertEquals(0L, response.partitions().get(0).verifiedOffset());
        assertNull(response.partitions().get(1).previousOffset());
        assertEquals(3L, response.partitions().get(1).verifiedOffset());
        verify(adminClient).alterConsumerGroupOffsets(eq(groupId), argThat(map ->
                map.get(tp0).offset() == 0L && map.get(tp1).offset() == 3L));
    }

    @Test
    void resetOffsetsApplyExplicitOffsetWithinRangeSucceedsAndOutOfRangeThrows() {
        String groupId = "eft-demo-offset";
        String topic = "productions.events";
        var tp0 = new TopicPartition(topic, 0);

        mockGroup(groupId, ConsumerGroupState.EMPTY, Collections.emptyList());
        mockTopic(topic, 0);
        mockOffsetBounds(Map.of(tp0, 5L), Map.of(tp0, 20L));

        var beforeResult = mock(ListConsumerGroupOffsetsResult.class);
        when(beforeResult.partitionsToOffsetAndMetadata()).thenReturn(
                KafkaFuture.completedFuture(Map.of(tp0, new OffsetAndMetadata(18L))));
        var afterResult = mock(ListConsumerGroupOffsetsResult.class);
        when(afterResult.partitionsToOffsetAndMetadata()).thenReturn(
                KafkaFuture.completedFuture(Map.of(tp0, new OffsetAndMetadata(10L))));
        when(adminClient.listConsumerGroupOffsets(groupId)).thenReturn(beforeResult, afterResult);

        var alterResult = mock(AlterConsumerGroupOffsetsResult.class);
        when(alterResult.partitionResult(tp0)).thenReturn(KafkaFuture.completedFuture(null));
        when(adminClient.alterConsumerGroupOffsets(eq(groupId), anyMap())).thenReturn(alterResult);

        var validRequest = new ConsumerGroupOffsetResetRequest(
                topic, List.of(0), ConsumerGroupOffsetResetRequest.ResetStrategy.OFFSET, 10L, false, true);
        ConsumerGroupOffsetResetResponse response = service.resetConsumerGroupOffsets(groupId, validRequest);
        assertEquals("RESET_APPLIED", response.status());
        assertEquals(10L, response.partitions().get(0).verifiedOffset());

        var outOfRangeLow = new ConsumerGroupOffsetResetRequest(
                topic, List.of(0), ConsumerGroupOffsetResetRequest.ResetStrategy.OFFSET, 4L, false, true);
        assertThrows(IllegalArgumentException.class, () -> service.resetConsumerGroupOffsets(groupId, outOfRangeLow));

        var outOfRangeHigh = new ConsumerGroupOffsetResetRequest(
                topic, List.of(0), ConsumerGroupOffsetResetRequest.ResetStrategy.OFFSET, 21L, false, true);
        assertThrows(IllegalArgumentException.class, () -> service.resetConsumerGroupOffsets(groupId, outOfRangeHigh));
    }

    @ParameterizedTest
    @ValueSource(strings = {
            "report-group",
            "report-service-group",
            "audit-group",
            "audit-service-group",
            "audit-timeline-group",
            "audit-group-audit-retry",
            "custom-non-demo-group"
    })
    void resetOffsetsRejectsProtectedAndNonAllowlistedGroups(String groupId) {
        var request = new ConsumerGroupOffsetResetRequest(
                "productions.events", List.of(0), ConsumerGroupOffsetResetRequest.ResetStrategy.EARLIEST, null, true, false);
        AccessDeniedException ex = assertThrows(
                AccessDeniedException.class, () -> service.resetConsumerGroupOffsets(groupId, request));
        assertFalse(ex.getMessage().contains("eft-demo-"));
        assertFalse(ex.getMessage().contains(groupId));
        verifyNoInteractions(adminClient);
    }

    @Test
    void resetOffsetsRespectsEnvConfiguredProtectedGroupsEvenWithAllowedPrefix() {
        var customService = new KafkaAdminService(
                adminClient,
                List.of("eft-demo-protected"),
                List.of("eft-demo-"));
        var request = new ConsumerGroupOffsetResetRequest(
                "productions.events", List.of(0), ConsumerGroupOffsetResetRequest.ResetStrategy.EARLIEST, null, true, false);

        assertThrows(AccessDeniedException.class,
                () -> customService.resetConsumerGroupOffsets("eft-demo-protected", request));
        verifyNoInteractions(adminClient);
    }

    @Test
    void resetOffsetsApplyOnActiveGroupThrowsConflict() {
        String groupId = "eft-demo-active";
        String topic = "productions.events";
        var tp0 = new TopicPartition(topic, 0);
        var member = new MemberDescription("m-1", "client-1", "/127.0.0.1", new MemberAssignment(Set.of(tp0)));

        mockGroup(groupId, ConsumerGroupState.STABLE, List.of(member));
        mockTopic(topic, 0);
        mockCommittedOffsets(groupId, Map.of(tp0, new OffsetAndMetadata(5L)));
        mockOffsetBounds(Map.of(tp0, 0L), Map.of(tp0, 15L));

        var applyRequest = new ConsumerGroupOffsetResetRequest(
                topic, List.of(0), ConsumerGroupOffsetResetRequest.ResetStrategy.EARLIEST, null, false, true);

        assertThrows(IllegalStateException.class, () -> service.resetConsumerGroupOffsets(groupId, applyRequest));
        verify(adminClient, never()).alterConsumerGroupOffsets(anyString(), anyMap());
    }

    @Test
    void resetOffsetsValidationRejectsIncompatibleOrInvalidInputs() {
        String groupId = "eft-demo-valid";

        assertThrows(IllegalArgumentException.class, () -> service.resetConsumerGroupOffsets(groupId,
                new ConsumerGroupOffsetResetRequest("productions.events", List.of(0),
                        ConsumerGroupOffsetResetRequest.ResetStrategy.EARLIEST, null, false, false)));

        assertThrows(IllegalArgumentException.class, () -> service.resetConsumerGroupOffsets(groupId,
                new ConsumerGroupOffsetResetRequest("productions.events", List.of(0),
                        ConsumerGroupOffsetResetRequest.ResetStrategy.EARLIEST, 5L, true, false)));

        assertThrows(IllegalArgumentException.class, () -> service.resetConsumerGroupOffsets(groupId,
                new ConsumerGroupOffsetResetRequest("productions.events", List.of(0),
                        ConsumerGroupOffsetResetRequest.ResetStrategy.OFFSET, null, true, false)));

        assertThrows(IllegalArgumentException.class, () -> service.resetConsumerGroupOffsets(groupId,
                new ConsumerGroupOffsetResetRequest("productions.events", List.of(0, 0),
                        ConsumerGroupOffsetResetRequest.ResetStrategy.EARLIEST, null, true, false)));

        assertThrows(IllegalArgumentException.class, () -> service.resetConsumerGroupOffsets(groupId,
                new ConsumerGroupOffsetResetRequest("__consumer_offsets", List.of(0),
                        ConsumerGroupOffsetResetRequest.ResetStrategy.EARLIEST, null, true, false)));

        mockGroup(groupId, ConsumerGroupState.EMPTY, Collections.emptyList());
        mockTopic("productions.events", 0, 1, 2);
        assertThrows(IllegalArgumentException.class, () -> service.resetConsumerGroupOffsets(groupId,
                new ConsumerGroupOffsetResetRequest("productions.events", List.of(5),
                        ConsumerGroupOffsetResetRequest.ResetStrategy.EARLIEST, null, true, false)));
    }

    @Test
    void resetOffsetsMissingGroupOrTopicThrowsNotFound() {
        var describeGroupResult = mock(DescribeConsumerGroupsResult.class);
        when(describeGroupResult.all()).thenReturn(failedFuture(new GroupIdNotFoundException("missing")));
        when(adminClient.describeConsumerGroups(Collections.singletonList("eft-demo-missing")))
                .thenReturn(describeGroupResult);

        var request = new ConsumerGroupOffsetResetRequest(
                "productions.events", List.of(0), ConsumerGroupOffsetResetRequest.ResetStrategy.EARLIEST, null, true, false);
        assertThrows(NoSuchElementException.class, () -> service.resetConsumerGroupOffsets("eft-demo-missing", request));

        mockGroup("eft-demo-valid", ConsumerGroupState.EMPTY, Collections.emptyList());
        var describeTopicResult = mock(DescribeTopicsResult.class);
        when(describeTopicResult.allTopicNames()).thenReturn(
                failedFuture(new UnknownTopicOrPartitionException("unknown topic")));
        when(adminClient.describeTopics(Collections.singletonList("missing.topic"))).thenReturn(describeTopicResult);

        var missingTopicReq = new ConsumerGroupOffsetResetRequest(
                "missing.topic", List.of(0), ConsumerGroupOffsetResetRequest.ResetStrategy.EARLIEST, null, true, false);
        assertThrows(NoSuchElementException.class,
                () -> service.resetConsumerGroupOffsets("eft-demo-valid", missingTopicReq));

        mockGroup("eft-demo-dead", ConsumerGroupState.DEAD, Collections.emptyList());
        assertThrows(NoSuchElementException.class, () -> service.resetConsumerGroupOffsets("eft-demo-dead", request));
    }

    @Test
    void resetOffsetsPartialFailureAndTimeoutAreHandled() {
        String groupId = "eft-demo-partial";
        String topic = "productions.events";
        var tp0 = new TopicPartition(topic, 0);
        var tp1 = new TopicPartition(topic, 1);

        mockGroup(groupId, ConsumerGroupState.EMPTY, Collections.emptyList());
        mockTopic(topic, 0, 1);
        mockOffsetBounds(Map.of(tp0, 0L, tp1, 0L), Map.of(tp0, 10L, tp1, 10L));

        var beforeResult = mock(ListConsumerGroupOffsetsResult.class);
        when(beforeResult.partitionsToOffsetAndMetadata()).thenReturn(
                KafkaFuture.completedFuture(Map.of(tp0, new OffsetAndMetadata(5L), tp1, new OffsetAndMetadata(5L))));
        var afterResult = mock(ListConsumerGroupOffsetsResult.class);
        when(afterResult.partitionsToOffsetAndMetadata()).thenReturn(
                KafkaFuture.completedFuture(Map.of(tp0, new OffsetAndMetadata(0L), tp1, new OffsetAndMetadata(5L))));
        when(adminClient.listConsumerGroupOffsets(groupId)).thenReturn(beforeResult, afterResult);

        var alterResult = mock(AlterConsumerGroupOffsetsResult.class);
        when(alterResult.partitionResult(tp0)).thenReturn(KafkaFuture.completedFuture(null));
        when(alterResult.partitionResult(tp1)).thenReturn(failedFuture(new RuntimeException("Broker IO failure")));
        when(adminClient.alterConsumerGroupOffsets(eq(groupId), anyMap())).thenReturn(alterResult);

        var applyRequest = new ConsumerGroupOffsetResetRequest(
                topic, List.of(0, 1), ConsumerGroupOffsetResetRequest.ResetStrategy.EARLIEST, null, false, true);
        ConsumerGroupOffsetResetResponse response = service.resetConsumerGroupOffsets(groupId, applyRequest);

        assertEquals("PARTIAL_FAILURE", response.status());
        assertTrue(response.applied());
        assertEquals("APPLIED", response.partitions().get(0).status());
        assertEquals(0L, response.partitions().get(0).verifiedOffset());
        assertEquals("FAILED", response.partitions().get(1).status());
        assertEquals("Error al alterar offset en el broker", response.partitions().get(1).error());

        @SuppressWarnings("unchecked")
        KafkaFuture<Map<String, ConsumerGroupDescription>> timeoutFuture = mock(KafkaFuture.class);
        var timeoutDescribe = mock(DescribeConsumerGroupsResult.class);
        try {
            when(timeoutFuture.get(anyLong(), any())).thenThrow(new TimeoutException("internal broker host 172.31.20.204:29092"));
        } catch (Exception ignored) {
        }
        when(timeoutDescribe.all()).thenReturn(timeoutFuture);
        when(adminClient.describeConsumerGroups(Collections.singletonList("eft-demo-timeout")))
                .thenReturn(timeoutDescribe);

        KafkaTimeoutException timeoutEx = assertThrows(
                KafkaTimeoutException.class, () -> service.resetConsumerGroupOffsets("eft-demo-timeout", applyRequest));
        assertFalse(timeoutEx.getMessage().contains("172.31"));
    }

    @Test
    void resetOffsetsNeverMarksAppliedWhenPostReadIsNullOrMissingPartition() {
        String groupId = "eft-demo-unverified";
        String topic = "productions.events";
        var tp0 = new TopicPartition(topic, 0);

        mockGroup(groupId, ConsumerGroupState.EMPTY, Collections.emptyList());
        mockTopic(topic, 0);
        mockOffsetBounds(Map.of(tp0, 0L), Map.of(tp0, 10L));

        var beforeResult = mock(ListConsumerGroupOffsetsResult.class);
        when(beforeResult.partitionsToOffsetAndMetadata()).thenReturn(
                KafkaFuture.completedFuture(Map.of(tp0, new OffsetAndMetadata(5L))));
        var afterResult = mock(ListConsumerGroupOffsetsResult.class);
        when(afterResult.partitionsToOffsetAndMetadata()).thenReturn(
                failedFuture(new RuntimeException("Broker readback timeout")));
        when(adminClient.listConsumerGroupOffsets(groupId)).thenReturn(beforeResult, afterResult);

        var alterResult = mock(AlterConsumerGroupOffsetsResult.class);
        when(alterResult.partitionResult(tp0)).thenReturn(KafkaFuture.completedFuture(null));
        when(adminClient.alterConsumerGroupOffsets(eq(groupId), anyMap())).thenReturn(alterResult);

        var applyRequest = new ConsumerGroupOffsetResetRequest(
                topic, List.of(0), ConsumerGroupOffsetResetRequest.ResetStrategy.EARLIEST, null, false, true);
        ConsumerGroupOffsetResetResponse response = service.resetConsumerGroupOffsets(groupId, applyRequest);

        assertFalse(response.applied());
        assertEquals("PARTIAL_FAILURE", response.status());
        assertEquals("FAILED", response.partitions().get(0).status());
        assertNull(response.partitions().get(0).verifiedOffset());
        assertTrue(response.partitions().get(0).error().contains("No se pudo verificar"));
    }

    @Test
    void resetOffsetsNeverMarksAppliedWhenVerifiedOffsetDiffersFromTarget() {
        String groupId = "eft-demo-discrepancy";
        String topic = "productions.events";
        var tp0 = new TopicPartition(topic, 0);

        mockGroup(groupId, ConsumerGroupState.EMPTY, Collections.emptyList());
        mockTopic(topic, 0);
        mockOffsetBounds(Map.of(tp0, 0L), Map.of(tp0, 10L));

        var beforeResult = mock(ListConsumerGroupOffsetsResult.class);
        when(beforeResult.partitionsToOffsetAndMetadata()).thenReturn(
                KafkaFuture.completedFuture(Map.of(tp0, new OffsetAndMetadata(8L))));
        var afterResult = mock(ListConsumerGroupOffsetsResult.class);
        when(afterResult.partitionsToOffsetAndMetadata()).thenReturn(
                KafkaFuture.completedFuture(Map.of(tp0, new OffsetAndMetadata(8L))));
        when(adminClient.listConsumerGroupOffsets(groupId)).thenReturn(beforeResult, afterResult);

        var alterResult = mock(AlterConsumerGroupOffsetsResult.class);
        when(alterResult.partitionResult(tp0)).thenReturn(KafkaFuture.completedFuture(null));
        when(adminClient.alterConsumerGroupOffsets(eq(groupId), anyMap())).thenReturn(alterResult);

        var applyRequest = new ConsumerGroupOffsetResetRequest(
                topic, List.of(0), ConsumerGroupOffsetResetRequest.ResetStrategy.EARLIEST, null, false, true);
        ConsumerGroupOffsetResetResponse response = service.resetConsumerGroupOffsets(groupId, applyRequest);

        assertFalse(response.applied());
        assertEquals("PARTIAL_FAILURE", response.status());
        assertEquals("FAILED", response.partitions().get(0).status());
        assertEquals(8L, response.partitions().get(0).verifiedOffset());
        assertTrue(response.partitions().get(0).error().contains("difiere del solicitado"));
    }

    @Test
    void resetOffsetsDifferentiatesApplyErrorFromVerificationErrorAcrossPartitions() {
        String groupId = "eft-demo-mixed";
        String topic = "productions.events";
        var tp0 = new TopicPartition(topic, 0);
        var tp1 = new TopicPartition(topic, 1);
        var tp2 = new TopicPartition(topic, 2);

        mockGroup(groupId, ConsumerGroupState.EMPTY, Collections.emptyList());
        mockTopic(topic, 0, 1, 2);
        mockOffsetBounds(Map.of(tp0, 0L, tp1, 0L, tp2, 0L), Map.of(tp0, 10L, tp1, 10L, tp2, 10L));

        var beforeResult = mock(ListConsumerGroupOffsetsResult.class);
        when(beforeResult.partitionsToOffsetAndMetadata()).thenReturn(
                KafkaFuture.completedFuture(Map.of(
                        tp0, new OffsetAndMetadata(4L),
                        tp1, new OffsetAndMetadata(4L),
                        tp2, new OffsetAndMetadata(4L))));
        var afterResult = mock(ListConsumerGroupOffsetsResult.class);
        when(afterResult.partitionsToOffsetAndMetadata()).thenReturn(
                KafkaFuture.completedFuture(Map.of(
                        tp0, new OffsetAndMetadata(0L),
                        tp1, new OffsetAndMetadata(4L))));
        when(adminClient.listConsumerGroupOffsets(groupId)).thenReturn(beforeResult, afterResult);

        var alterResult = mock(AlterConsumerGroupOffsetsResult.class);
        when(alterResult.partitionResult(tp0)).thenReturn(KafkaFuture.completedFuture(null));
        when(alterResult.partitionResult(tp1)).thenReturn(failedFuture(new RuntimeException("Broker IO failure")));
        when(alterResult.partitionResult(tp2)).thenReturn(KafkaFuture.completedFuture(null));
        when(adminClient.alterConsumerGroupOffsets(eq(groupId), anyMap())).thenReturn(alterResult);

        var applyRequest = new ConsumerGroupOffsetResetRequest(
                topic, List.of(0, 1, 2), ConsumerGroupOffsetResetRequest.ResetStrategy.EARLIEST, null, false, true);
        ConsumerGroupOffsetResetResponse response = service.resetConsumerGroupOffsets(groupId, applyRequest);

        assertTrue(response.applied());
        assertEquals("PARTIAL_FAILURE", response.status());
        assertEquals("APPLIED", response.partitions().get(0).status());
        assertEquals(0L, response.partitions().get(0).verifiedOffset());
        assertEquals("FAILED", response.partitions().get(1).status());
        assertEquals("Error al alterar offset en el broker", response.partitions().get(1).error());
        assertEquals("FAILED", response.partitions().get(2).status());
        assertNull(response.partitions().get(2).verifiedOffset());
        assertTrue(response.partitions().get(2).error().contains("No se pudo verificar"));
    }

    private void mockGroup(String groupId, ConsumerGroupState state, List<MemberDescription> members) {
        var desc = new ConsumerGroupDescription(
                groupId, false, members, "range", state, new Node(1, "kafka-1", 29092));
        var describeResult = mock(DescribeConsumerGroupsResult.class);
        when(describeResult.all()).thenReturn(KafkaFuture.completedFuture(Map.of(groupId, desc)));
        when(adminClient.describeConsumerGroups(Collections.singletonList(groupId))).thenReturn(describeResult);
    }

    private void mockTopic(String topic, int... partitions) {
        Node leader = new Node(1, "kafka-1", 29092);
        List<TopicPartitionInfo> infos = java.util.Arrays.stream(partitions)
                .mapToObj(p -> new TopicPartitionInfo(p, leader, List.of(leader), List.of(leader)))
                .toList();
        var topicDesc = new TopicDescription(topic, false, infos);
        var describeTopicsResult = mock(DescribeTopicsResult.class);
        when(describeTopicsResult.allTopicNames()).thenReturn(KafkaFuture.completedFuture(Map.of(topic, topicDesc)));
        when(adminClient.describeTopics(Collections.singletonList(topic))).thenReturn(describeTopicsResult);
    }

    private void mockCommittedOffsets(String groupId, Map<TopicPartition, OffsetAndMetadata> committed) {
        var offsetsResult = mock(ListConsumerGroupOffsetsResult.class);
        when(offsetsResult.partitionsToOffsetAndMetadata()).thenReturn(KafkaFuture.completedFuture(committed));
        when(adminClient.listConsumerGroupOffsets(groupId)).thenReturn(offsetsResult);
    }

    private void mockOffsetBounds(Map<TopicPartition, Long> earliest, Map<TopicPartition, Long> latest) {
        Map<TopicPartition, ListOffsetsResult.ListOffsetsResultInfo> earliestMap = earliest.entrySet().stream()
                .collect(java.util.stream.Collectors.toMap(
                        Map.Entry::getKey,
                        e -> new ListOffsetsResult.ListOffsetsResultInfo(e.getValue(), 0L, Optional.empty())));
        Map<TopicPartition, ListOffsetsResult.ListOffsetsResultInfo> latestMap = latest.entrySet().stream()
                .collect(java.util.stream.Collectors.toMap(
                        Map.Entry::getKey,
                        e -> new ListOffsetsResult.ListOffsetsResultInfo(e.getValue(), 0L, Optional.empty())));

        var earliestResult = mock(ListOffsetsResult.class);
        when(earliestResult.all()).thenReturn(KafkaFuture.completedFuture(earliestMap));
        var latestResult = mock(ListOffsetsResult.class);
        when(latestResult.all()).thenReturn(KafkaFuture.completedFuture(latestMap));

        when(adminClient.listOffsets(argThat(req -> req != null && req.values().stream()
                .anyMatch(spec -> spec instanceof OffsetSpec.EarliestSpec)))).thenReturn(earliestResult);
        when(adminClient.listOffsets(argThat(req -> req != null && req.values().stream()
                .anyMatch(spec -> spec instanceof OffsetSpec.LatestSpec)))).thenReturn(latestResult);
    }

    private static <T> KafkaFuture<T> failedFuture(Throwable ex) {
        var future = new org.apache.kafka.common.internals.KafkaFutureImpl<T>();
        future.completeExceptionally(ex);
        return future;
    }
}
