#!/usr/bin/env bash

set -euo pipefail

SUDO_PASSWORD="${SUDO_PASSWORD:-ddi123}"
BASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DATA_DIR="$BASE_DIR/data"
COMPOSE_DIR="$BASE_DIR/compose"
GENERATOR_SCRIPT="$BASE_DIR/scripts/orders-cdc-generator.sh"
GENERATOR_PID_FILE="$DATA_DIR/cdc-orders-generator.pid"
GENERATOR_LOG_FILE="$DATA_DIR/cdc-orders-generator.log"
GENERATOR_INTERVAL_SECONDS="${GENERATOR_INTERVAL_SECONDS:-3}"

log() {
  printf "\n[INFO] %s\n" "$1"
}

err() {
  printf "\n[ERROR] %s\n" "$1" >&2
}

sudo_exec() {
  echo "$SUDO_PASSWORD" | sudo -S "$@"
}

ensure_docker() {
  if command -v docker >/dev/null 2>&1; then
    log "Docker is already installed."
  else
    log "Docker is not installed. Installing Docker..."
    sudo_exec apt-get update
    sudo_exec apt-get install -y ca-certificates curl gnupg lsb-release
    sudo_exec install -m 0755 -d /etc/apt/keyrings
    curl -fsSL https://download.docker.com/linux/ubuntu/gpg | sudo_exec gpg --dearmor -o /etc/apt/keyrings/docker.gpg
    sudo_exec chmod a+r /etc/apt/keyrings/docker.gpg
    echo \
      "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu \
      $(. /etc/os-release && echo "$VERSION_CODENAME") stable" | sudo_exec tee /etc/apt/sources.list.d/docker.list >/dev/null
    sudo_exec apt-get update
    sudo_exec apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  fi

  log "Enabling and starting Docker service..."
  sudo_exec systemctl enable docker
  sudo_exec systemctl start docker

  if ! docker info >/dev/null 2>&1; then
    err "Docker is not accessible without sudo yet. Try logout/login, or run this script with sudo."
    exit 1
  fi
}

compose_cmd() {
  if docker compose version >/dev/null 2>&1; then
    docker compose "$@"
  elif command -v docker-compose >/dev/null 2>&1; then
    docker-compose "$@"
  else
    err "Docker Compose was not found."
    exit 1
  fi
}

instance_exists() {
  local container_name="$1"
  docker ps -a --format '{{.Names}}' | grep -Fxq "$container_name"
}

install_neo4j_single() {
  local compose_file="$COMPOSE_DIR/neo4j-single.yml"
  local data_path="$DATA_DIR/neo4j"

  if [ ! -f "$compose_file" ]; then
    err "Neo4j compose file not found: $compose_file"
    exit 1
  fi

  mkdir -p "$data_path"
  log "Installing/Starting Neo4j single instance via Docker Compose..."
  compose_cmd -f "$compose_file" up -d >/dev/null

  log "Neo4j is running."
  printf "Browser URL : http://localhost:7474\n"
  printf "Bolt URL    : bolt://localhost:7687\n"
  printf "Username    : neo4j\n"
  printf "Password    : password\n"
}

install_neodash() {
  local compose_file="$COMPOSE_DIR/neodash.yml"

  if [ ! -f "$compose_file" ]; then
    err "NeoDash compose file not found: $compose_file"
    exit 1
  fi

  log "Installing/Starting NeoDash via Docker Compose..."
  compose_cmd -f "$compose_file" up -d >/dev/null

  log "NeoDash is running."
  printf "NeoDash URL : http://localhost:5005\n"
  printf "Image       : neo4jlabs/neodash:latest\n"
}

install_postgres_single() {
  local compose_file="$COMPOSE_DIR/postgres-single.yml"
  local data_path="$DATA_DIR/postgres"

  if [ ! -f "$compose_file" ]; then
    err "PostgreSQL compose file not found: $compose_file"
    exit 1
  fi

  mkdir -p "$data_path"
  log "Installing/Starting PostgreSQL single instance via Docker Compose..."
  compose_cmd -f "$compose_file" up -d >/dev/null
  if ! wait_for_postgres_ready "postgres-single" 120; then
    err "PostgreSQL container started but is not ready yet. Check logs: sudo docker logs postgres-single"
    return
  fi

  log "PostgreSQL is running."
  printf "Host        : localhost\n"
  printf "Port        : 5432\n"
  printf "Database    : appdb\n"
  printf "Username    : postgres\n"
  printf "Password    : postgres\n"
}

install_mysql_single() {
  local compose_file="$COMPOSE_DIR/mysql-single.yml"
  local data_path="$DATA_DIR/mysql"

  if [ ! -f "$compose_file" ]; then
    err "MySQL compose file not found: $compose_file"
    exit 1
  fi

  mkdir -p "$data_path"
  log "Installing/Starting MySQL single instance via Docker Compose..."
  compose_cmd -f "$compose_file" up -d >/dev/null

  log "MySQL is running."
  printf "Host        : localhost\n"
  printf "Port        : 3306\n"
  printf "Database    : appdb\n"
  printf "Username    : appuser\n"
  printf "Password    : apppass\n"
  printf "Root Pass   : rootpass\n"
}

install_mongodb_single() {
  local compose_file="$COMPOSE_DIR/mongodb-single.yml"
  local data_path="$DATA_DIR/mongodb"

  if [ ! -f "$compose_file" ]; then
    err "MongoDB compose file not found: $compose_file"
    exit 1
  fi

  mkdir -p "$data_path"
  log "Installing/Starting MongoDB single instance via Docker Compose..."
  compose_cmd -f "$compose_file" up -d >/dev/null

  log "MongoDB is running."
  printf "Host        : localhost\n"
  printf "Port        : 27017\n"
  printf "Username    : root\n"
  printf "Password    : rootpass\n"
  printf "Auth DB     : admin\n"
}

install_kafka_confluent_stack() {
  local compose_file="$COMPOSE_DIR/kafka-confluent.yml"
  local data_path="$DATA_DIR/kafka-confluent/broker"
  local cc_url="http://localhost:19021"
  local max_wait=180
  local elapsed=0

  if [ ! -f "$compose_file" ]; then
    err "Kafka Confluent compose file not found: $compose_file"
    exit 1
  fi

  mkdir -p "$data_path"
  # cp-server uses appuser (uid/gid 1000) in the container.
  # Ensure bind-mounted host path is writable by that user.
  sudo_exec chown -R 1000:1000 "$DATA_DIR/kafka-confluent"
  sudo_exec chmod -R u+rwX,g+rwX "$DATA_DIR/kafka-confluent"
  log "Installing/Starting Kafka Confluent stack via Docker Compose..."
  log "Building Kafka Connect image with Neo4j and Debezium connectors. This may take a few minutes..."
  compose_cmd -f "$compose_file" up -d --build >/dev/null

  log "Waiting for Control Center to become ready at ${cc_url} ..."
  until curl -fsS "$cc_url" >/dev/null 2>&1; do
    sleep 5
    elapsed=$((elapsed + 5))
    if [ "$elapsed" -ge "$max_wait" ]; then
      err "Control Center is not ready after ${max_wait}s. Check logs: sudo docker logs kafka-confluent-control-center"
      return
    fi
  done

  log "Kafka Confluent stack is running."
  printf "Broker (host)          : localhost:19092\n"
  printf "Schema Registry        : http://localhost:18081\n"
  printf "Kafka Connect REST API : http://localhost:18083\n"
  printf "Control Center         : http://localhost:19021\n"
  printf "Installed connectors   : neo4j/kafka-connect-neo4j, debezium-connector-mysql, debezium-connector-postgresql\n"
}

wait_for_http_ok() {
  local url="$1"
  local timeout_seconds="$2"
  local elapsed=0

  until curl -fsS "$url" >/dev/null 2>&1; do
    sleep 5
    elapsed=$((elapsed + 5))
    if [ "$elapsed" -ge "$timeout_seconds" ]; then
      return 1
    fi
  done

  return 0
}

wait_for_postgres_ready() {
  local container_name="${1:-postgres-single}"
  local timeout_seconds="${2:-120}"
  local elapsed=0

  while true; do
    if docker exec "$container_name" pg_isready -U postgres -d appdb >/dev/null 2>&1; then
      return 0
    fi

    sleep 3
    elapsed=$((elapsed + 3))
    if [ "$elapsed" -ge "$timeout_seconds" ]; then
      return 1
    fi
  done
}

wait_for_neo4j_ready() {
  local container_name="${1:-neo4j-single}"
  local timeout_seconds="${2:-180}"
  local elapsed=0

  while true; do
    if docker exec "$container_name" cypher-shell -u neo4j -p password "RETURN 1;" >/dev/null 2>&1; then
      return 0
    fi

    sleep 3
    elapsed=$((elapsed + 3))
    if [ "$elapsed" -ge "$timeout_seconds" ]; then
      return 1
    fi
  done
}

wait_for_connector_running() {
  local connect_url="$1"
  local connector_name="$2"
  local timeout_seconds="${3:-180}"
  local elapsed=0
  local status_json

  while true; do
    status_json="$(curl -fsS "${connect_url}/connectors/${connector_name}/status" 2>/dev/null || true)"
    if printf "%s" "$status_json" | grep -q '"state":"RUNNING"'; then
      return 0
    fi

    sleep 5
    elapsed=$((elapsed + 5))
    if [ "$elapsed" -ge "$timeout_seconds" ]; then
      return 1
    fi
  done
}

is_orders_generator_running() {
  if [ ! -f "$GENERATOR_PID_FILE" ]; then
    return 1
  fi

  local pid
  pid="$(cat "$GENERATOR_PID_FILE" 2>/dev/null || true)"
  if [ -z "$pid" ]; then
    return 1
  fi

  if kill -0 "$pid" >/dev/null 2>&1; then
    return 0
  fi

  return 1
}

start_orders_generator() {
  if [ ! -x "$GENERATOR_SCRIPT" ]; then
    err "Orders generator script is missing or not executable: $GENERATOR_SCRIPT"
    return
  fi

  if ! instance_exists "postgres-single"; then
    err "PostgreSQL single instance is required for generator."
    return
  fi

  if ! instance_exists "kafka-confluent-connect"; then
    err "Kafka Confluent stack is required for generator."
    return
  fi

  if ! instance_exists "neo4j-single"; then
    err "Neo4j single instance is required for generator."
    return
  fi

  if is_orders_generator_running; then
    log "Orders CDC generator is already running (PID: $(cat "$GENERATOR_PID_FILE"))."
    return
  fi

  mkdir -p "$DATA_DIR"
  : >"$GENERATOR_LOG_FILE"

  nohup "$GENERATOR_SCRIPT" "$GENERATOR_INTERVAL_SECONDS" >>"$GENERATOR_LOG_FILE" 2>&1 &
  echo "$!" >"$GENERATOR_PID_FILE"

  log "Orders CDC generator started (PID: $(cat "$GENERATOR_PID_FILE"))."
  printf "Insert interval : %ss\n" "$GENERATOR_INTERVAL_SECONDS"
  printf "Generator log   : %s\n" "$GENERATOR_LOG_FILE"
}

stop_orders_generator() {
  local quiet="${1:-false}"
  local pid

  if [ ! -f "$GENERATOR_PID_FILE" ]; then
    if [ "$quiet" != "true" ]; then
      log "Orders CDC generator is not running."
    fi
    return
  fi

  pid="$(cat "$GENERATOR_PID_FILE" 2>/dev/null || true)"
  if [ -n "${pid:-}" ] && kill -0 "$pid" >/dev/null 2>&1; then
    kill "$pid" >/dev/null 2>&1 || true
    sleep 1
    kill -9 "$pid" >/dev/null 2>&1 || true
  fi

  rm -f "$GENERATOR_PID_FILE"
  if [ "$quiet" != "true" ]; then
    log "Orders CDC generator has been stopped."
  fi
}

show_orders_generator_status() {
  if is_orders_generator_running; then
    log "Orders CDC generator is running (PID: $(cat "$GENERATOR_PID_FILE"))."
  else
    log "Orders CDC generator is not running."
  fi

  if [ -f "$GENERATOR_LOG_FILE" ]; then
    printf "Generator log   : %s\n" "$GENERATOR_LOG_FILE"
  fi
}

setup_cdc_postgres_neo4j_demo() {
  local source_connector="cdc-postgres-orders-source"
  local sink_connector="cdc-orders-neo4j-sink"
  local source_topic="cdc.public.orders"
  local connect_url="http://localhost:18083"

  if instance_exists "neo4j-core1"; then
    err "Neo4j cluster is detected. Remove cluster first; this CDC demo uses Neo4j single instance only."
    return
  fi

  log "Preparing required services (Kafka Confluent, PostgreSQL single, Neo4j single)..."
  install_kafka_confluent_stack
  install_postgres_single
  install_neo4j_single

  log "Waiting for PostgreSQL endpoint..."
  if ! wait_for_postgres_ready "postgres-single" 120; then
    err "PostgreSQL is not ready. Check logs: sudo docker logs postgres-single"
    return
  fi

  log "Waiting for Neo4j endpoint..."
  if ! wait_for_neo4j_ready "neo4j-single" 180; then
    err "Neo4j is not ready. Check logs: sudo docker logs neo4j-single"
    return
  fi

  log "Waiting for Kafka Connect endpoint..."
  if ! wait_for_http_ok "${connect_url}/connectors" 180; then
    err "Kafka Connect is not ready. Check logs: sudo docker logs kafka-confluent-connect"
    return
  fi

  log "Creating demo source table in PostgreSQL (single table only: public.orders)..."
  docker exec postgres-single psql -U postgres -d appdb -v ON_ERROR_STOP=1 -c "
    CREATE TABLE IF NOT EXISTS public.orders (
      id BIGINT PRIMARY KEY,
      customer_id BIGINT NOT NULL,
      customer_name TEXT NOT NULL,
      product_id BIGINT NOT NULL,
      product_name TEXT NOT NULL,
      quantity INTEGER NOT NULL,
      total NUMERIC(12,2) NOT NULL,
      created_at TIMESTAMP WITHOUT TIME ZONE DEFAULT NOW()
    );
  " >/dev/null

  docker exec postgres-single psql -U postgres -d appdb -v ON_ERROR_STOP=1 -c "
    INSERT INTO public.orders (id, customer_id, customer_name, product_id, product_name, quantity, total)
    VALUES
      (1001, 1, 'Alice', 101, 'Graph Book', 2, 39.98),
      (1002, 1, 'Alice', 102, 'Kafka Mug', 1, 12.50),
      (1003, 2, 'Bob',   101, 'Graph Book', 1, 19.99)
    ON CONFLICT (id) DO UPDATE SET
      customer_id = EXCLUDED.customer_id,
      customer_name = EXCLUDED.customer_name,
      product_id = EXCLUDED.product_id,
      product_name = EXCLUDED.product_name,
      quantity = EXCLUDED.quantity,
      total = EXCLUDED.total,
      created_at = NOW();
  " >/dev/null

  log "Preparing Neo4j constraints for demo relationship model..."
  docker exec neo4j-single cypher-shell -u neo4j -p password "CREATE CONSTRAINT customer_id IF NOT EXISTS FOR (c:Customer) REQUIRE c.id IS UNIQUE;" >/dev/null
  docker exec neo4j-single cypher-shell -u neo4j -p password "CREATE CONSTRAINT product_id IF NOT EXISTS FOR (p:Product) REQUIRE p.id IS UNIQUE;" >/dev/null
  docker exec neo4j-single cypher-shell -u neo4j -p password "CREATE CONSTRAINT order_id IF NOT EXISTS FOR (o:Order) REQUIRE o.id IS UNIQUE;" >/dev/null

  log "Registering Debezium PostgreSQL source connector..."
  curl -fsS -X PUT "${connect_url}/connectors/${source_connector}/config" \
    -H "Content-Type: application/json" \
    --data @- <<EOF
{
  "name": "${source_connector}",
  "connector.class": "io.debezium.connector.postgresql.PostgresConnector",
  "tasks.max": "1",
  "topic.prefix": "cdc",
  "database.hostname": "host.docker.internal",
  "database.port": "5432",
  "database.user": "postgres",
  "database.password": "postgres",
  "database.dbname": "appdb",
  "plugin.name": "pgoutput",
  "slot.name": "cdc_orders_slot",
  "publication.autocreate.mode": "filtered",
  "table.include.list": "public.orders",
  "tombstones.on.delete": "false",
  "include.schema.changes": "false",
  "transforms": "unwrap",
  "transforms.unwrap.type": "io.debezium.transforms.ExtractNewRecordState",
  "transforms.unwrap.drop.tombstones": "true",
  "transforms.unwrap.delete.handling.mode": "rewrite",
  "key.converter": "org.apache.kafka.connect.json.JsonConverter",
  "key.converter.schemas.enable": "false",
  "value.converter": "org.apache.kafka.connect.json.JsonConverter",
  "value.converter.schemas.enable": "false"
}
EOF

  if ! wait_for_connector_running "${connect_url}" "${source_connector}" 180; then
    err "Source connector is not RUNNING yet. Checking status..."
    curl -fsS "${connect_url}/connectors/${source_connector}/status" || true
    return
  fi

  log "Registering Neo4j sink connector with sample relationship mapping..."
  curl -fsS -X PUT "${connect_url}/connectors/${sink_connector}/config" \
    -H "Content-Type: application/json" \
    --data @- <<EOF
{
  "name": "${sink_connector}",
  "connector.class": "org.neo4j.connectors.kafka.sink.Neo4jConnector",
  "tasks.max": "1",
  "topics": "${source_topic}",
  "neo4j.uri": "bolt://host.docker.internal:7687",
  "neo4j.authentication.type": "BASIC",
  "neo4j.authentication.basic.username": "neo4j",
  "neo4j.authentication.basic.password": "password",
  "neo4j.cypher.topic.${source_topic}": "MERGE (c:Customer {id: toInteger(__value.customer_id)}) SET c.name = __value.customer_name MERGE (p:Product {id: toInteger(__value.product_id)}) SET p.name = __value.product_name MERGE (o:Order {id: toInteger(__value.id)}) SET o.quantity = toInteger(__value.quantity), o.total = toFloat(__value.total), o.created_at = __value.created_at MERGE (c)-[:PLACED]->(o) MERGE (o)-[:CONTAINS]->(p)",
  "key.converter": "org.apache.kafka.connect.json.JsonConverter",
  "key.converter.schemas.enable": "false",
  "value.converter": "org.apache.kafka.connect.json.JsonConverter",
  "value.converter.schemas.enable": "false"
}
EOF

  if ! wait_for_connector_running "${connect_url}" "${sink_connector}" 180; then
    err "Sink connector is not RUNNING yet. Checking status..."
    curl -fsS "${connect_url}/connectors/${sink_connector}/status" || true
    return
  fi

  log "Inserting one more row to produce a fresh CDC event..."
  docker exec postgres-single psql -U postgres -d appdb -v ON_ERROR_STOP=1 -c "
    INSERT INTO public.orders (id, customer_id, customer_name, product_id, product_name, quantity, total)
    VALUES (1004, 3, 'Carol', 103, 'Cypher Sticker', 3, 7.50)
    ON CONFLICT (id) DO NOTHING;
  " >/dev/null

  sleep 8
  start_orders_generator
  log "CDC demo setup is complete."
  printf "Flow               : PostgreSQL (single) -> Kafka Connect -> Neo4j (single)\n"
  printf "Source table       : public.orders (one table)\n"
  printf "Source connector   : %s\n" "$source_connector"
  printf "Sink connector     : %s\n" "$sink_connector"
  printf "Kafka topic        : %s\n" "$source_topic"
  printf "Neo4j demo query   : MATCH (c:Customer)-[:PLACED]->(o:Order)-[:CONTAINS]->(p:Product) RETURN c,o,p LIMIT 25;\n"
}

install_neo4j_cluster_3c2r() {
  local compose_file="$COMPOSE_DIR/neo4j-cluster-3core-2replica.yml"
  local cluster_data_root="$DATA_DIR/neo4j-cluster"

  if instance_exists "neo4j-single"; then
    err "Neo4j single instance is detected. Remove it first to avoid port conflicts on 7474/7687."
    return
  fi

  if [ ! -f "$compose_file" ]; then
    err "Neo4j cluster compose file not found: $compose_file"
    exit 1
  fi

  mkdir -p \
    "$cluster_data_root/core1" \
    "$cluster_data_root/core2" \
    "$cluster_data_root/core3" \
    "$cluster_data_root/replica1" \
    "$cluster_data_root/replica2"

  log "Installing/Starting Neo4j cluster (3 cores + 2 replicas) via Docker Compose..."
  compose_cmd -f "$compose_file" up -d >/dev/null

  log "Neo4j cluster is running."
  printf "Core 1 Browser   : http://localhost:7474\n"
  printf "Core 1 Bolt      : bolt://localhost:7687\n"
  printf "Core 2 Browser   : http://localhost:8474\n"
  printf "Core 2 Bolt      : bolt://localhost:8687\n"
  printf "Core 3 Browser   : http://localhost:9474\n"
  printf "Core 3 Bolt      : bolt://localhost:9687\n"
  printf "Replica 1 Browser: http://localhost:10474\n"
  printf "Replica 1 Bolt   : bolt://localhost:10687\n"
  printf "Replica 2 Browser: http://localhost:11474\n"
  printf "Replica 2 Bolt   : bolt://localhost:11687\n"
  printf "Username         : neo4j\n"
  printf "Password         : password\n"
  printf "Check cluster    : SHOW SERVERS;\n"
}

delete_instance() {
  local label="$1"
  local compose_file="$2"
  local data_path="$3"

  if [ ! -f "$compose_file" ]; then
    err "Compose file not found: $compose_file"
    exit 1
  fi

  log "Stopping and removing ${label}..."
  if [ "$label" = "Kafka Confluent" ] || [ "$label" = "PostgreSQL (single instance)" ] || [ "$label" = "Neo4j (single instance)" ]; then
    stop_orders_generator true
  fi
  compose_cmd -f "$compose_file" down >/dev/null
  log "${label} instance has been removed."

  read -rp "Delete persisted data at ${data_path}? [y/N]: " wipe_data
  case "$wipe_data" in
    y|Y|yes|YES)
      rm -rf "$data_path"
      log "Persisted data deleted: ${data_path}"
      ;;
    *)
      log "Persisted data kept: ${data_path}"
      ;;
  esac
}

delete_all_instances() {
  local labels=("$@")
  local answer
  local i

  if [ "${#labels[@]}" -eq 0 ]; then
    log "No managed instances found to delete."
    return
  fi

  printf "\nThe following instances will be removed:\n"
  for i in "${!labels[@]}"; do
    printf -- "- %s\n" "${labels[$i]}"
  done

  read -rp "Type 'yes' to delete ALL instances and ALL persisted data: " answer
  if [ "$answer" != "yes" ]; then
    log "Delete all canceled. Nothing was removed."
    return
  fi

  log "Stopping and removing all managed instances and data..."
  stop_orders_generator true
  compose_cmd -f "$COMPOSE_DIR/neo4j-single.yml" down >/dev/null 2>&1 || true
  compose_cmd -f "$COMPOSE_DIR/postgres-single.yml" down >/dev/null 2>&1 || true
  compose_cmd -f "$COMPOSE_DIR/mysql-single.yml" down >/dev/null 2>&1 || true
  compose_cmd -f "$COMPOSE_DIR/mongodb-single.yml" down >/dev/null 2>&1 || true
  compose_cmd -f "$COMPOSE_DIR/neodash.yml" down >/dev/null 2>&1 || true
  compose_cmd -f "$COMPOSE_DIR/kafka-confluent.yml" down >/dev/null 2>&1 || true
  compose_cmd -f "$COMPOSE_DIR/neo4j-cluster-3core-2replica.yml" down >/dev/null 2>&1 || true

  rm -rf \
    "$DATA_DIR/neo4j" \
    "$DATA_DIR/postgres" \
    "$DATA_DIR/mysql" \
    "$DATA_DIR/mongodb" \
    "$DATA_DIR/neodash" \
    "$DATA_DIR/kafka-confluent" \
    "$DATA_DIR/neo4j-cluster"

  log "All instances and persisted data directories have been deleted."
}

show_main_menu() {
  printf "\n=== DB CLI Installer ===\n"
  printf "1) Install instance\n"
  printf "2) Delete instance\n"
  printf "3) Exit\n"
}

show_install_menu() {
  printf "\n--- Install Menu ---\n"
  printf "1) PostgreSQL\n"
  printf "2) MySQL\n"
  printf "3) MongoDB\n"
  printf "4) Neo4j\n"
  printf "5) Kafka Confluent\n"
  printf "6) Back\n"
}

show_neo4j_menu() {
  printf "\n--- Neo4j Install Menu ---\n"
  printf "1) Single instance\n"
  printf "2) Cluster (3 cores + 2 replicas)\n"
  printf "3) NeoDash\n"
  printf "4) Back\n"
}

show_kafka_confluent_menu() {
  printf "\n--- Kafka Confluent Menu ---\n"
  printf "1) Install/Start stack\n"
  printf "2) Setup CDC demo (PostgreSQL -> Kafka Connect -> Neo4j)\n"
  printf "3) Start orders live data generator\n"
  printf "4) Stop orders live data generator\n"
  printf "5) Generator status\n"
  printf "6) Back\n"
}

install_neo4j_menu() {
  while true; do
    show_neo4j_menu
    read -rp "Choose an option [1-4]: " choice

    case "$choice" in
      1)
        install_neo4j_single
        ;;
      2)
        install_neo4j_cluster_3c2r
        ;;
      3)
        install_neodash
        ;;
      4)
        return
        ;;
      *)
        err "Invalid option. Please try again."
        ;;
    esac
  done
}

install_kafka_confluent_menu() {
  while true; do
    show_kafka_confluent_menu
    read -rp "Choose an option [1-6]: " choice

    case "$choice" in
      1)
        install_kafka_confluent_stack
        ;;
      2)
        setup_cdc_postgres_neo4j_demo
        ;;
      3)
        start_orders_generator
        ;;
      4)
        stop_orders_generator
        ;;
      5)
        show_orders_generator_status
        ;;
      6)
        return
        ;;
      *)
        err "Invalid option. Please try again."
        ;;
    esac
  done
}

install_menu() {
  while true; do
    show_install_menu
    read -rp "Choose an option [1-6]: " choice

    case "$choice" in
      1)
        install_postgres_single
        ;;
      2)
        install_mysql_single
        ;;
      3)
        install_mongodb_single
        ;;
      4)
        install_neo4j_menu
        ;;
      5)
        install_kafka_confluent_menu
        ;;
      6)
        return
        ;;
      *)
        err "Invalid option. Please try again."
        ;;
    esac
  done
}

delete_menu() {
  local labels=()
  local compose_files=()
  local data_paths=()
  local total
  local choice

  if instance_exists "neo4j-single"; then
    labels+=("Neo4j (single instance)")
    compose_files+=("$COMPOSE_DIR/neo4j-single.yml")
    data_paths+=("$DATA_DIR/neo4j")
  fi

  if instance_exists "postgres-single"; then
    labels+=("PostgreSQL (single instance)")
    compose_files+=("$COMPOSE_DIR/postgres-single.yml")
    data_paths+=("$DATA_DIR/postgres")
  fi

  if instance_exists "mysql-single"; then
    labels+=("MySQL (single instance)")
    compose_files+=("$COMPOSE_DIR/mysql-single.yml")
    data_paths+=("$DATA_DIR/mysql")
  fi

  if instance_exists "mongodb-single"; then
    labels+=("MongoDB (single instance)")
    compose_files+=("$COMPOSE_DIR/mongodb-single.yml")
    data_paths+=("$DATA_DIR/mongodb")
  fi

  if instance_exists "neodash"; then
    labels+=("NeoDash")
    compose_files+=("$COMPOSE_DIR/neodash.yml")
    data_paths+=("$DATA_DIR/neodash")
  fi

  if instance_exists "kafka-confluent-broker"; then
    labels+=("Kafka Confluent")
    compose_files+=("$COMPOSE_DIR/kafka-confluent.yml")
    data_paths+=("$DATA_DIR/kafka-confluent")
  fi

  if instance_exists "neo4j-core1"; then
    labels+=("Neo4j cluster (3 cores + 2 replicas)")
    compose_files+=("$COMPOSE_DIR/neo4j-cluster-3core-2replica.yml")
    data_paths+=("$DATA_DIR/neo4j-cluster")
  fi

  total="${#labels[@]}"
  if [ "$total" -eq 0 ]; then
    log "No managed instances found to delete."
    return
  fi

  printf "\n--- Delete Menu ---\n"
  for i in "${!labels[@]}"; do
    printf "%d) %s\n" "$((i + 1))" "${labels[$i]}"
  done
  printf "%d) Delete all instances\n" "$((total + 1))"
  printf "%d) Back\n" "$((total + 2))"

  read -rp "Choose an option [1-$((total + 2))]: " choice

  if [ "$choice" -eq "$((total + 2))" ] 2>/dev/null; then
    return
  fi

  if [ "$choice" -eq "$((total + 1))" ] 2>/dev/null; then
    delete_all_instances "${labels[@]}"
    return
  fi

  if ! [[ "$choice" =~ ^[0-9]+$ ]] || [ "$choice" -lt 1 ] || [ "$choice" -gt "$total" ]; then
    err "Invalid option. Please try again."
    return
  fi

  delete_instance "${labels[$((choice - 1))]}" "${compose_files[$((choice - 1))]}" "${data_paths[$((choice - 1))]}"
}

main() {
  ensure_docker

  while true; do
    show_main_menu
    read -rp "Choose an option [1-3]: " choice

    case "$choice" in
      1)
        install_menu
        ;;
      2)
        delete_menu
        ;;
      3)
        log "Done."
        exit 0
        ;;
      *)
        err "Invalid option. Please try again."
        ;;
    esac
  done
}

main "$@"
