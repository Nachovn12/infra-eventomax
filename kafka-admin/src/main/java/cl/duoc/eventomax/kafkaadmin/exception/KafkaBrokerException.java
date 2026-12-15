package cl.duoc.eventomax.kafkaadmin.exception;

public class KafkaBrokerException extends RuntimeException {
    public KafkaBrokerException(String message, Throwable cause) {
        super(message, cause);
    }

    public KafkaBrokerException(String message) {
        super(message);
    }
}
