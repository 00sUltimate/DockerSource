#!/bin/sh
# 빈 데이터 디렉터리의 첫 기동에서만 공식 entrypoint 가 실행한다. replica 는 basebackup 으로 채워져 여기 오지 않는다.
set -eu

[ "${PG_ROLE:-}" = primary ] || exit 0
: "${REPLICATION_PASSWORD:?REPLICATION_PASSWORD is required for primary}"
REPLICATION_USER="${REPLICATION_USER:-replicator}"

# 비밀번호가 SQL 문자열에 직접 들어가지 않도록 psql 변수로 넘긴다.
psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d postgres \
  -v repl_user="$REPLICATION_USER" -v repl_pw="$REPLICATION_PASSWORD" <<'SQL'
CREATE ROLE :"repl_user" WITH REPLICATION LOGIN PASSWORD :'repl_pw';
SQL

echo "include '/etc/postgresql/pg.conf'" >> "$PGDATA/postgresql.conf"

# 쉼표로 구분한 CIDR 마다 복제 허용 줄을 추가한다.
cidrs="${PG_HBA_REPLICATION_CIDRS:-10.0.0.0/8,172.16.0.0/12,192.168.0.0/16}"
for cidr in $(echo "$cidrs" | tr ',' ' '); do
  echo "host replication $REPLICATION_USER $cidr scram-sha-256" >> "$PGDATA/pg_hba.conf"
done
