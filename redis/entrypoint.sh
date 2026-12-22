#!/bin/sh
# 목록 캐시 전용: 재생성 가능한 데이터만 두므로 영속화하지 않는다.
# noeviction: 축출은 쓰기 모드 플래그도 지워 L2 를 조용히 풀기 때문에, 넘치면 put 만 실패시킨다 (TripAdvisor D-020).
set -eu

# 인증 없는 기동은 명시적으로 REDIS_AUTH_DISABLED=true 일 때만 허용한다.
auth_line=
if [ -n "${REDIS_PASSWORD:-}" ]; then
  case "$REDIS_PASSWORD" in
    *\"*|*\\*|*'
'*) echo "REDIS_PASSWORD must not contain double quote, backslash or newline" >&2; exit 1 ;;
  esac
  auth_line="requirepass \"$REDIS_PASSWORD\""
elif [ "${REDIS_AUTH_DISABLED:-}" != true ]; then
  echo "REDIS_PASSWORD is required (set REDIS_AUTH_DISABLED=true to run without auth)" >&2
  exit 1
fi

# REDIS_PRIMARY_HOST 를 주면 그 primary 의 복제본으로 기동한다 (읽기 전용, 같은 비밀번호로 인증). 자동 승격은 하지 않는다.
replica_lines=
if [ -n "${REDIS_PRIMARY_HOST:-}" ]; then
  case "$REDIS_PRIMARY_HOST" in
    *[!A-Za-z0-9._-]*) echo "REDIS_PRIMARY_HOST must be a hostname or IP address" >&2; exit 1 ;;
  esac
  case "${REDIS_PRIMARY_PORT:-6379}" in
    ''|*[!0-9]*) echo "REDIS_PRIMARY_PORT must be a number" >&2; exit 1 ;;
  esac
  replica_lines="replicaof $REDIS_PRIMARY_HOST ${REDIS_PRIMARY_PORT:-6379}"
  [ -z "${REDIS_PASSWORD:-}" ] || replica_lines="$replica_lines
masterauth \"$REDIS_PASSWORD\""
fi

# 설정을 stdin 으로 넘겨 비밀번호가 프로세스 인자 · 파일에 남지 않게 하고, exec 로 redis-server 가 PID 1 이 되게 한다.
exec docker-entrypoint.sh redis-server - <<CONF
save ""
appendonly no
maxmemory ${REDIS_MAXMEMORY:-256mb}
maxmemory-policy noeviction
${auth_line}
${replica_lines}
CONF
