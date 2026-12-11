#!/bin/sh
# 업스트림 주소와 인증 정보는 실행 시 환경변수로만 받아 설정 파일을 만든다 (이미지에 비밀값 없음).
set -eu

: "${PGBOUNCER_DB_HOST:?}" "${PGBOUNCER_DB_NAME:?}" "${PGBOUNCER_DB_USER:?}" "${PGBOUNCER_DB_PASSWORD:?}"

dir=/tmp/pgbouncer
mkdir -p "$dir"
umask 077

# userlist 형식은 "user" "password" 이고 큰따옴표는 두 번 쓴다.
esc() { printf '%s' "$1" | sed 's/"/""/g'; }
printf '"%s" "%s"\n' "$(esc "$PGBOUNCER_DB_USER")" "$(esc "$PGBOUNCER_DB_PASSWORD")" > "$dir/userlist.txt"

cat > "$dir/pgbouncer.ini" <<INI
[databases]
${PGBOUNCER_DB_NAME} = host=${PGBOUNCER_DB_HOST} port=${PGBOUNCER_DB_PORT:-5432} dbname=${PGBOUNCER_DB_NAME}

[pgbouncer]
listen_addr = 0.0.0.0
listen_port = 6432
auth_type = scram-sha-256
auth_file = $dir/userlist.txt
pool_mode = transaction
max_client_conn = 200
default_pool_size = 40
reserve_pool_size = 5
; WAS 가 PgJDBC prepareThreshold=0 을 쓰므로 서버측 prepared statement 를 쓰지 않는다.
max_prepared_statements = 0
; PgJDBC 가 보내는 시작 파라미터.
ignore_startup_parameters = extra_float_digits
INI

exec pgbouncer "$dir/pgbouncer.ini"
