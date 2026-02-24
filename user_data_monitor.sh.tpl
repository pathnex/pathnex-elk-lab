#!/bin/bash
set -euxo pipefail
export DEBIAN_FRONTEND=noninteractive

retry() {
  local attempts=18
  local sleep_seconds=10
  local n=1
  while true; do
    if "$@"; then return 0; fi
    if [ "$n" -ge "$attempts" ]; then
      echo "Command failed after $attempts attempts: $*" >&2
      return 1
    fi
    n=$((n + 1))
    sleep "$sleep_seconds"
  done
}

# Elasticsearch kernel requirement
sysctl -w vm.max_map_count=262144
echo "vm.max_map_count=262144" >/etc/sysctl.d/99-elastic.conf

retry apt-get update
retry apt-get install -y ca-certificates curl gnupg lsb-release

# Add 2GB swap (helps avoid OOM on micro)
fallocate -l 2G /swapfile || dd if=/dev/zero of=/swapfile bs=1M count=2048
chmod 600 /swapfile
mkswap /swapfile
swapon /swapfile
echo "/swapfile none swap sw 0 0" >> /etc/fstab

install -m 0755 -d /etc/apt/keyrings
retry curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
chmod a+r /etc/apt/keyrings/docker.asc
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo $VERSION_CODENAME) stable" > /etc/apt/sources.list.d/docker.list

retry apt-get update
retry apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

systemctl enable docker
systemctl start docker

mkdir -p /opt/pathnex-elk/logstash/pipeline

cat >/opt/pathnex-elk/docker-compose.yml <<'COMPOSE'
${docker_compose_yml}
COMPOSE

cat >/opt/pathnex-elk/logstash/pipeline/logstash.conf <<'LSCFG'
${logstash_pipeline}
LSCFG

cat >/opt/pathnex-elk/.env <<EOF
elastic_password=${elastic_password}
ELASTIC_PASSWORD=${elastic_password}
EOF

cd /opt/pathnex-elk
retry docker compose pull
retry docker compose up -d

# Wait for Elasticsearch
echo "Waiting for Elasticsearch..."
for i in $(seq 1 60); do
  if curl -s -u "elastic:${elastic_password}" http://localhost:9200 >/dev/null 2>&1; then
    echo "Elasticsearch is up."
    break
  fi
  sleep 5
done

# -------------------------
# Create Kibana Service Account Token (Elastic 8.13+)
# -------------------------
KIBANA_TOKEN=$(curl -sS -u "elastic:${elastic_password}" \
  -X POST "http://localhost:9200/_security/service/elastic/kibana/credential/token/pathnex-kibana" \
  | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')

if [ -z "$${KIBANA_TOKEN}" ]; then
  echo "ERROR: Failed to create Kibana service token" >&2
  exit 1
fi

# Save into .env for docker-compose
echo "kibana_service_token=$${KIBANA_TOKEN}" >> /opt/pathnex-elk/.env
echo "KIBANA_SERVICE_TOKEN=$${KIBANA_TOKEN}" >> /opt/pathnex-elk/.env

# Restart Kibana so it picks up the token
docker compose restart kibana || true

# -------------------------
# AUTO-SETUP: ILM + Template + Write Index/Alias
# -------------------------
# ILM: hot rollover (single-node)
curl -sS -u "elastic:${elastic_password}" -H "Content-Type: application/json" \
  -X PUT "http://localhost:9200/_ilm/policy/pathnex-hot-only" \
  -d '{
    "policy": {
      "phases": {
        "hot": {
          "actions": {
            "rollover": {
              "max_primary_shard_size": "25mb",
              "max_age": "30m"
            }
          }
        }
      }
    }
  }' || true

# Index template: settings + mappings (so fields aggregate nicely)
curl -sS -u "elastic:${elastic_password}" -H "Content-Type: application/json" \
  -X PUT "http://localhost:9200/_index_template/pathnex-logs-template" \
  -d '{
    "index_patterns": ["pathnex-logs*"],
    "template": {
      "settings": {
        "index.lifecycle.name": "pathnex-hot-only",
        "index.lifecycle.rollover_alias": "pathnex-logs"
      },
      "mappings": {
        "properties": {
          "service":     { "type": "keyword" },
          "level":       { "type": "keyword" },
          "endpoint":    { "type": "keyword" },
          "status_code": { "type": "integer" },
          "latency_ms":  { "type": "integer" },
          "is_error":    { "type": "boolean" },
          "is_client_error": { "type": "boolean" }
        }
      }
    }
  }' || true

# Create initial index + alias (idempotent)
curl -sS -u "elastic:${elastic_password}" -H "Content-Type: application/json" \
  -X PUT "http://localhost:9200/pathnex-logs-000001" \
  -d '{
    "aliases": {
      "pathnex-logs": { "is_write_index": true }
    }
  }' || true

# Restart logstash so it writes to alias after template/ILM exists
docker compose restart logstash || true