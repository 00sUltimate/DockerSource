#!/bin/sh
# compose 로 띄운 전체를 Nginx 경유로 검사한다. 하나라도 실패하면 0 이 아닌 코드로 끝난다.
# 사용: scripts/smoke.sh   (ENV_FILE 로 환경 파일 지정, 기본 .env)
set -eu

cd "$(dirname "$0")/.."
ENV_FILE="${ENV_FILE:-.env}"
case "$ENV_FILE" in /*) env_path="$ENV_FILE" ;; *) env_path="./$ENV_FILE" ;; esac
set -a; . "$env_path"; set +a
# 비밀값은 docker exec 인자가 아니라 이 셸의 환경에서 -e NAME 으로 넘긴다 (인자에 값이 남지 않는다).
export PGPASSWORD="$APP_DB_PASSWORD" REDISCLI_AUTH="${REDIS_PASSWORD:-}"
dc() { docker compose --env-file "$ENV_FILE" "$@"; }

fail=0
check() { # 이름, 기대 문자열, 명령...
  name="$1"; want="$2"; shift 2
  got=$("$@" 2>&1) || true
  if [ "$got" = "$want" ]; then echo "ok   $name"; else echo "FAIL $name: expected '$want', got '$got'"; fail=1; fi
}

# 클라이언트 도구는 각 이미지에 이미 있으므로 컨테이너 안에서 Nginx 서비스 이름으로 접속한다.
psql_via_nginx() { dc exec -T -e PGPASSWORD postgres-primary \
  psql -h nginx -p "$1" -U "$APP_DB_USER" -d "$POSTGRES_DB" -Atc 'SELECT 1'; }
redis_via_nginx() { dc exec -T -e REDISCLI_AUTH redis redis-cli --no-auth-warning -h nginx "$@"; }
# 컨테이너에 이미 있는 환경변수로 eval 안에서 인증한다.
mongo_eval() { dc exec -T mongo mongosh --quiet --eval \
  "db.getSiblingDB('admin').auth(process.env.MONGO_INITDB_ROOT_USERNAME, process.env.MONGO_INITDB_ROOT_PASSWORD); $1"; }
repl_count() { dc exec -T postgres-primary \
  psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Atc "SELECT count(*) FROM pg_stat_replication WHERE state = 'streaming'"; }

check "nginx -> pgbouncer SELECT 1" 1 psql_via_nginx 6432
check "nginx -> postgres direct SELECT 1" 1 psql_via_nginx 5432
check "nginx -> redis PING" PONG redis_via_nginx ping
redis_policy() { redis_via_nginx CONFIG GET maxmemory-policy | tail -n 1; }
check "redis maxmemory-policy" noeviction redis_policy

retry_check() { # 준비될 때까지 기다리는 항목: 이름, 기대값, 함수
  name="$1"; want="$2"; fn="$3"
  i=0
  until [ "$($fn 2>/dev/null || true)" = "$want" ]; do
    i=$((i + 1))
    if [ "$i" -ge 30 ]; then echo "FAIL $name"; fail=1; return; fi
    sleep 2
  done
  echo "ok   $name"
}
mongo_ok() { mongo_eval 'rs.status().ok'; }
retry_check "primary has 1 streaming replica" 1 repl_count
retry_check "mongo rs.status().ok == 1" 1 mongo_ok

[ "$fail" -eq 0 ] && echo "smoke passed"
exit "$fail"
