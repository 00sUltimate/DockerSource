#!/bin/sh
# 빈 데이터 디렉터리의 첫 기동에서만 공식 entrypoint 가 실행한다. replica 는 basebackup 으로 채워져 여기 오지 않는다.
set -eu

[ "${PG_ROLE:-}" = primary ] || exit 0
: "${REPLICATION_PASSWORD:?REPLICATION_PASSWORD is required for primary}"
: "${APP_DB_USER:?APP_DB_USER is required for primary}" "${APP_DB_PASSWORD:?APP_DB_PASSWORD is required for primary}"
: "${MONITOR_DB_USER:?MONITOR_DB_USER is required for primary}" "${MONITOR_DB_PASSWORD:?MONITOR_DB_PASSWORD is required for primary}"
REPLICATION_USER="${REPLICATION_USER:-replicator}"
export REPLICATION_USER

# 개행이 든 값은 SQL · hba 줄을 깨뜨리므로 거부한다.
for name in REPLICATION_USER REPLICATION_PASSWORD APP_DB_USER APP_DB_PASSWORD MONITOR_DB_USER MONITOR_DB_PASSWORD; do
  eval "v=\$$name"
  case "$v" in
    *'
'*) echo "$name must not contain a newline" >&2; exit 1 ;;
  esac
done

# 복제 허용 대역 검증: IPv4 CIDR 만, 전체 개방 (0.0.0.0/0 · all) 은 거부.
cidrs="${PG_HBA_REPLICATION_CIDRS:-10.0.0.0/8,172.16.0.0/12,192.168.0.0/16}"
for cidr in $(echo "$cidrs" | tr ',' ' '); do
  echo "$cidr" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}/([0-9]|[12][0-9]|3[0-2])$' \
    || { echo "invalid CIDR in PG_HBA_REPLICATION_CIDRS: '$cidr'" >&2; exit 1; }
  [ "$cidr" != 0.0.0.0/0 ] || { echo "0.0.0.0/0 is not allowed in PG_HBA_REPLICATION_CIDRS" >&2; exit 1; }
  ip="${cidr%/*}"
  for octet in $(echo "$ip" | tr '.' ' '); do
    [ "$octet" -le 255 ] || { echo "invalid CIDR in PG_HBA_REPLICATION_CIDRS: '$cidr'" >&2; exit 1; }
  done
done

# 비밀번호가 프로세스 인자에 보이지 않도록 psql 이 환경변수에서 직접 읽게 한다 (\getenv, PG15+).
psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d postgres <<'SQL'
\getenv repl_user REPLICATION_USER
\getenv repl_pw REPLICATION_PASSWORD
\getenv app_user APP_DB_USER
\getenv app_pw APP_DB_PASSWORD
\getenv app_db POSTGRES_DB
\getenv mon_user MONITOR_DB_USER
\getenv mon_pw MONITOR_DB_PASSWORD
CREATE ROLE :"repl_user" WITH REPLICATION LOGIN PASSWORD :'repl_pw';
-- 앱 전용 비-superuser. DB 소유자라 Flyway 가 테이블을 만들 수 있다.
CREATE ROLE :"app_user" WITH LOGIN PASSWORD :'app_pw';
ALTER DATABASE :"app_db" OWNER TO :"app_user";
-- exporter 전용. superuser 가 아니라 pg_monitor (통계 읽기) 만 가진다. 복제로 replica 에도 따라간다.
CREATE ROLE :"mon_user" WITH LOGIN PASSWORD :'mon_pw';
GRANT pg_monitor TO :"mon_user";
SQL

echo "include '/etc/postgresql/pg.conf'" >> "$PGDATA/postgresql.conf"

for cidr in $(echo "$cidrs" | tr ',' ' '); do
  echo "host replication $REPLICATION_USER $cidr scram-sha-256" >> "$PGDATA/pg_hba.conf"
done
