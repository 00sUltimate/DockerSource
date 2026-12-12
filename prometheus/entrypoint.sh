#!/bin/sh
# 템플릿에 env 를 렌더하고 promtool 로 검증한 뒤 exec 로 prometheus 를 PID 1 로 띄운다.
set -eu

# 렌더 값은 설정 파일에 그대로 들어가므로 문자 부류로 판정한다 (줄 단위 grep 은 여러 줄 값을 통과시킨다).
valid_host() { case "$1" in ''|*[!A-Za-z0-9.-]*) return 1 ;; esac; }
valid_port() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; [ "${#1}" -le 5 ]; }
die() { echo "$1" >&2; exit 1; }

am_addr="${ALERTMANAGER_ADDR:-alertmanager:9093}"
am_host="${am_addr%:*}"; am_port="${am_addr##*:}"
[ "$am_host" != "$am_addr" ] && valid_host "$am_host" && valid_port "$am_port" \
  || die "ALERTMANAGER_ADDR must be host:port ([A-Za-z0-9.-]+:digits)"

conf=/run/prometheus/prometheus.yml
sed "s|__ALERTMANAGER_ADDR__|$am_addr|" /etc/prometheus/prometheus.yml.tmpl > "$conf"

# 비면 WAS job 을 넣지 않는다 (Cloud Map 이 없는 로컬).
if [ -n "${WAS_SD_NAME:-}" ]; then
  was_port="${WAS_SD_PORT:-8081}"
  valid_host "$WAS_SD_NAME" || die "WAS_SD_NAME must match [A-Za-z0-9.-]+"
  valid_port "$was_port" || die "WAS_SD_PORT must be numeric"
  cat >> "$conf" <<CONF
  - job_name: was
    metrics_path: /actuator/prometheus
    dns_sd_configs:
      - names: ["$WAS_SD_NAME"]
        type: A
        port: $was_port
    relabel_configs:
      - target_label: target
        replacement: "ecs:was-api"
CONF
fi

promtool check config "$conf"

exec prometheus \
  --config.file="$conf" \
  --storage.tsdb.path=/prometheus \
  --storage.tsdb.retention.time="${PROMETHEUS_RETENTION_TIME:-15d}" \
  --storage.tsdb.retention.size="${PROMETHEUS_RETENTION_SIZE:-8GB}" \
  --web.listen-address=:9090
