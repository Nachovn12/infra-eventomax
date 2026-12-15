package cl.duoc.eventomax.kafkaadmin.dto;

import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.NotEmpty;
import jakarta.validation.constraints.NotNull;
import jakarta.validation.constraints.Pattern;

import java.util.List;

public record ConsumerGroupOffsetResetRequest(
        @NotBlank(message = "El nombre del tópico es obligatorio")
        @Pattern(regexp = "^[a-zA-Z0-9._-]+$", message = "El nombre del tópico solo puede contener letras, números, puntos, guiones y guiones bajos")
        String topic,

        @NotEmpty(message = "Debe especificar al menos una partición")
        List<@NotNull(message = "La partición no puede ser nula") Integer> partitions,

        @NotNull(message = "La estrategia de reset es obligatoria")
        ResetStrategy strategy,

        Long targetOffset,

        Boolean dryRun,

        Boolean confirm
) {
    public enum ResetStrategy {
        EARLIEST,
        LATEST,
        OFFSET
    }

    public ConsumerGroupOffsetResetRequest {
        if (dryRun == null) {
            dryRun = Boolean.TRUE;
        }
        if (confirm == null) {
            confirm = Boolean.FALSE;
        }
    }
}
