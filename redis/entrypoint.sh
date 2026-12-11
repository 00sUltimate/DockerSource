#!/bin/sh
# 목록 캐시 전용: 재생성 가능한 데이터만 두므로 영속화하지 않는다.
# noeviction: 축출은 쓰기 모드 플래그도 지워 L2 를 조용히 풀기 때문에, 넘치면 put 만 실패시킨다 (TripAdvisor D-020).
set -eu

case "${REDIS_PASSWORD:-}" in
  *\"*|*\\*) echo "REDIS_PASSWORD must not contain double quote or backslash" >&2; exit 1 ;;
esac

# 설정을 stdin 으로 넘겨 비밀번호가 프로세스 인자 · 파일에 남지 않게 한다.
{
  echo 'save ""'
  echo 'appendonly no'
  echo "maxmemory ${REDIS_MAXMEMORY:-256mb}"
  echo 'maxmemory-policy noeviction'
  # 비밀번호는 선택: 없으면 인증 없이 기동한다 (네트워크 격리가 전제).
  [ -z "${REDIS_PASSWORD:-}" ] || echo "requirepass \"$REDIS_PASSWORD\""
} | exec docker-entrypoint.sh redis-server -
