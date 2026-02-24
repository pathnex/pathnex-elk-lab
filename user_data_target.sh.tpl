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

retry apt-get update
retry apt-get install -y ca-certificates curl gnupg lsb-release

install -m 0755 -d /etc/apt/keyrings
retry curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
chmod a+r /etc/apt/keyrings/docker.asc
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo $VERSION_CODENAME) stable" > /etc/apt/sources.list.d/docker.list

retry apt-get update
retry apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

systemctl enable docker
systemctl start docker

# ---- Pathnex demo app (JSON logs) ----
docker rm -f pathnex-app || true
docker run -d \
  --name pathnex-app \
  --restart unless-stopped \
  alpine:3.20 \
  sh -c '
    while true; do
      ts=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

      # Pick endpoint without eval / weird expansions (template-safe)
      n=$((RANDOM % 5))
      case "$n" in
        0) endpoint="/pay" ;;
        1) endpoint="/login" ;;
        2) endpoint="/search" ;;
        3) endpoint="/profile" ;;
        *) endpoint="/checkout" ;;
      esac

      # latency
      base=$(( (RANDOM % 220) + 20 ))
      if [ "$endpoint" = "/pay" ] || [ "$endpoint" = "/checkout" ]; then
        lat=$((base + (RANDOM % 250)))
      else
        lat=$((base + (RANDOM % 120)))
      fi

      # status + level
      r=$((RANDOM % 100))
      if [ "$r" -lt 78 ]; then
        status=200; lvl="INFO"
      elif [ "$r" -lt 88 ]; then
        status=400; lvl="WARN"
      elif [ "$r" -lt 93 ]; then
        status=401; lvl="WARN"
      elif [ "$r" -lt 97 ]; then
        status=404; lvl="WARN"
      else
        status=500; lvl="ERROR"
      fi

      svc="${service_name}"
      msg="request completed"

      printf "{\"ts\":\"%s\",\"service\":\"%s\",\"level\":\"%s\",\"endpoint\":\"%s\",\"status_code\":%d,\"latency_ms\":%d,\"msg\":\"%s\"}\n" \
        "$ts" "$svc" "$lvl" "$endpoint" "$status" "$lat" "$msg"

      sleep 1
    done
  '

# ---- Filebeat ----
mkdir -p /opt/pathnex-filebeat
cat >/opt/pathnex-filebeat/filebeat.yml <<'FBYML'
${filebeat_yml}
FBYML

retry docker pull docker.elastic.co/beats/filebeat:${elastic_version}

docker rm -f filebeat || true
docker run -d \
  --name filebeat \
  --restart unless-stopped \
  --user=root \
  --net=host \
  -v /opt/pathnex-filebeat/filebeat.yml:/usr/share/filebeat/filebeat.yml:ro \
  -v /var/log:/var/log:ro \
  -v /var/lib/docker/containers:/var/lib/docker/containers:ro \
  docker.elastic.co/beats/filebeat:${elastic_version} \
  -e