#!/bin/sh
# 업스트림 주소와 인증 정보는 실행 시 환경변수로만 받아 설정 파일을 만든다 (이미지에 비밀값 없음).
set -eu

: "${PGBOUNCER_DB_HOST:?}" "${PGBOUNCER_DB_NAME:?}" "${PGBOUNCER_DB_USER:?}" "${PGBOUNCER_DB_PASSWORD:?}"
: "${PGBOUNCER_STATS_USER:?}" "${PGBOUNCER_STATS_PASSWORD:?}"

# 개행은 ini · userlist 줄을 깨뜨리고, 포트는 숫자여야 한다.
for name in PGBOUNCER_DB_HOST PGBOUNCER_DB_NAME PGBOUNCER_DB_USER PGBOUNCER_DB_PASSWORD PGBOUNCER_DB_PORT PGBOUNCER_STATS_USER PGBOUNCER_STATS_PASSWORD; do
  eval "v=\${$name:-}"
  case "$v" in
    *'
'*) echo "$name must not contain a newline" >&2; exit 1 ;;
  esac
done
# stats_users 는 쉼표 구분 ini 값이라 이름에 쓸 수 있는 문자를 제한한다.
case "$PGBOUNCER_STATS_USER" in
  *[!A-Za-z0-9_.-]*) echo "PGBOUNCER_STATS_USER may contain only letters, digits, '_', '.', '-'" >&2; exit 1 ;;
esac
# 같은 이름이면 userlist 에 중복 항목이 생겨 앱 계정이 stats 권한이나 다른 비밀번호를 갖게 된다.
[ "$PGBOUNCER_STATS_USER" != "$PGBOUNCER_DB_USER" ] || { echo "PGBOUNCER_STATS_USER must differ from PGBOUNCER_DB_USER" >&2; exit 1; }
case "${PGBOUNCER_DB_PORT:-5432}" in
  ''|*[!0-9]*) echo "PGBOUNCER_DB_PORT must be numeric" >&2; exit 1 ;;
esac

dir=/tmp/pgbouncer
mkdir -p "$dir"
umask 077

# userlist 형식은 "user" "password" 이고 큰따옴표는 두 번 쓴다.
esc() { printf '%s' "$1" | sed 's/"/""/g'; }
printf '"%s" "%s"\n' "$(esc "$PGBOUNCER_DB_USER")" "$(esc "$PGBOUNCER_DB_PASSWORD")" > "$dir/userlist.txt"
printf '"%s" "%s"\n' "$(esc "$PGBOUNCER_STATS_USER")" "$(esc "$PGBOUNCER_STATS_PASSWORD")" >> "$dir/userlist.txt"

cat > "$dir/pgbouncer.ini" <<INI
[databases]
${PGBOUNCER_DB_NAME} = host=${PGBOUNCER_DB_HOST} port=${PGBOUNCER_DB_PORT:-5432} dbname=${PGBOUNCER_DB_NAME}

[pgbouncer]
listen_addr = 0.0.0.0
listen_port = 6432
auth_type = scram-sha-256
auth_file = $dir/userlist.txt
; exporter 전용 읽기 계정. SHOW 명령만 허용되고 admin 권한은 없다.
stats_users = ${PGBOUNCER_STATS_USER}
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
