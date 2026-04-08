FROM confluentinc/cp-kafka-connect:8.2.0

RUN confluent-hub install --no-prompt neo4j/kafka-connect-neo4j:latest \
 && confluent-hub install --no-prompt debezium/debezium-connector-mysql:latest \
 && confluent-hub install --no-prompt debezium/debezium-connector-postgresql:latest
