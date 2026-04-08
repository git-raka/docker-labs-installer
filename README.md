# Docker Labs Installer

A simple CLI installer to quickly spin up local data stack labs using Docker Compose.

## What You Can Install

- PostgreSQL (single instance)
- MySQL (single instance)
- MongoDB (single instance)
- Neo4j (single instance)
- Neo4j Cluster (3 cores + 2 replicas)
- NeoDash
- Kafka Confluent stack (broker, schema registry, connect, control center, prometheus, alertmanager)

## Built-in Demo Flow

The installer includes a CDC demo flow:

`PostgreSQL (public.orders) -> Debezium PostgreSQL Source -> Kafka topic (cdc.public.orders) -> Neo4j Sink`

It also supports a live generator that continuously inserts rows into `public.orders` so CDC events keep flowing while containers are running.

## Requirements

- Linux environment with `bash`
- Docker Engine + Docker Compose plugin
- Sudo access (script supports `SUDO_PASSWORD` env)

## Quick Start

```bash
cd cli-installer
chmod +x db-installer.sh
./db-installer.sh
```

Default sudo password in script:

- `ddi123`

You can override it with:

```bash
SUDO_PASSWORD='your-password' ./db-installer.sh
```

## Main Menu

- `Install instance`
- `Delete instance`
- `Exit`

### Neo4j Menu

- Single instance
- Cluster (3 cores + 2 replicas)
- NeoDash

### Kafka Confluent Menu

- Install/Start stack
- Setup CDC demo (PostgreSQL -> Kafka Connect -> Neo4j)
- Start orders live data generator
- Stop orders live data generator
- Generator status

## Useful Endpoints

- Neo4j Browser: `http://localhost:7474`
- Neo4j Bolt: `bolt://localhost:7687`
- NeoDash: `http://localhost:5005`
- Kafka Broker (host): `localhost:19092`
- Schema Registry: `http://localhost:18081`
- Kafka Connect REST: `http://localhost:18083`
- Confluent Control Center: `http://localhost:19021`

## Default Credentials

- Neo4j
  - Username: `neo4j`
  - Password: `password`
- PostgreSQL
  - Host: `localhost`
  - Port: `5432`
  - Database: `appdb`
  - Username: `postgres`
  - Password: `postgres`
- MySQL
  - Host: `localhost`
  - Port: `3306`
  - Database: `appdb`
  - Username: `appuser`
  - Password: `apppass`
  - Root password: `rootpass`
- MongoDB
  - Host: `localhost`
  - Port: `27017`
  - Username: `root`
  - Password: `rootpass`

## CDC Demo Query for Neo4j

After running Kafka CDC demo setup, use this Cypher query:

```cypher
MATCH (c:Customer)-[:PLACED]->(o:Order)-[:CONTAINS]->(p:Product)
RETURN c, o, p
LIMIT 25;
```

## Data Generator

The live generator inserts synthetic orders continuously.

- Default interval: every `3s`
- Optional override:

```bash
GENERATOR_INTERVAL_SECONDS=1 ./db-installer.sh
```

Generator artifacts:

- PID file: `data/cdc-orders-generator.pid`
- Log file: `data/cdc-orders-generator.log`

## Delete Behavior

- Delete menu lists currently detected running instances.
- `Delete all instances` accepts `yes` and removes all managed instances and persisted data.

## Project Structure

```text
cli-installer/
  compose/
  scripts/
    orders-cdc-generator.sh
  db-installer.sh
```

