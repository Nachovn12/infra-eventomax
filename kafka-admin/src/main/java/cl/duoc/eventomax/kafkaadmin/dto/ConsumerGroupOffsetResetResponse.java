package cl.duoc.eventomax.kafkaadmin.dto;

import java.util.List;

public record ConsumerGroupOffsetResetResponse(
        String groupId,
        String topic,
        String strategy,
        boolean dryRun,
        boolean applied,
        String status,
        String groupState,
        String message,
        List<PartitionOffsetResetResult> partitions
) {
    public record PartitionOffsetResetResult(
            int partition,
            Long previousOffset,
            long earliestOffset,
            long latestOffset,
            long targetOffset,
            Long verifiedOffset,
            String status,
            String error
    ) {}
}
