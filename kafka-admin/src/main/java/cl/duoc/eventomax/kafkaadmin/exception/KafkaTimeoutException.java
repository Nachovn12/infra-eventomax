package cl.duoc.eventomax.kafkaadmin.exception;

public class KafkaTimeoutException extends RuntimeException {
    public KafkaTimeoutException(String message, Throwable cause) {
        super(message, cause);
    }
}
