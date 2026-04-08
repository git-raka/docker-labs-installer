#!/usr/bin/env bash

set -euo pipefail

INTERVAL_SECONDS="${1:-3}"
POSTGRES_CONTAINER="${POSTGRES_CONTAINER:-postgres-single}"

customers=("Alice" "Bob" "Carol" "David" "Erin")
products=("Graph Book" "Kafka Mug" "Cypher Sticker" "Neo4j T-Shirt" "Streaming Pen")
prices=("19.99" "12.50" "2.50" "24.90" "5.75")

while true; do
  customer_index=$((RANDOM % ${#customers[@]}))
  product_index=$((RANDOM % ${#products[@]}))

  customer_id=$((customer_index + 1))
  customer_name="${customers[$customer_index]}"
  product_id=$((101 + product_index))
  product_name="${products[$product_index]}"
  quantity=$((1 + RANDOM % 5))
  unit_price="${prices[$product_index]}"
  order_id="$(date +%s%3N)$((RANDOM % 1000))"
  total="$(awk -v q="$quantity" -v p="$unit_price" 'BEGIN { printf "%.2f", q * p }')"

  sql="
    INSERT INTO public.orders (id, customer_id, customer_name, product_id, product_name, quantity, total)
    VALUES (${order_id}, ${customer_id}, '${customer_name}', ${product_id}, '${product_name}', ${quantity}, ${total});
  "

  docker exec "$POSTGRES_CONTAINER" psql -U postgres -d appdb -v ON_ERROR_STOP=1 -c "$sql" >/dev/null 2>&1 || true
  sleep "$INTERVAL_SECONDS"
done
