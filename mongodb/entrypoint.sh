#!/bin/sh
# keyFile 은 이미지에 굽지 않고 실행 시 마운트한다. mongod 는 400 권한과 mongodb 소유를 요구하므로 복사본을 만든다.
set -eu

: "${MONGO_REPLSET:?}"
src="${MONGO_KEYFILE_SRC:-/run/secrets/mongo-keyfile}"
[ -s "$src" ] || { echo "keyFile not found at $src" >&2; exit 1; }

check_addr() { # 변수 이름, 값. 호스트명 (영숫자로 시작 · 끝, 가운데 . - _ 허용, 연속 점 불가) 또는 IPv4 와 포트만 받는다.
  host="${2%:*}"; port="${2##*:}"
  case "$2" in *:*) ;; *) echo "$1 must be host:port" >&2; exit 1 ;; esac
  case "$host" in
    ''|*[!A-Za-z0-9._-]*|[!A-Za-z0-9]*|*[!A-Za-z0-9]|*..*)
      echo "$1 host must be a hostname or IPv4 address (IPv6 is not supported)" >&2; exit 1 ;;
  esac
  case "$port" in
    ''|*[!0-9]*|0*) echo "$1 port must be a number between 1 and 65535" >&2; exit 1 ;;
  esac
  [ "${#port}" -le 5 ] && [ "$port" -le 65535 ] || { echo "$1 port must be a number between 1 and 65535" >&2; exit 1; }
}

# MONGO_PRIMARY_ADDR 를 주면 그 primary 의 replica set 에 투표권 없는 멤버로 합류한다. MONGO_MEMBER_ADDR 는 primary 가 이 멤버에 닿는 주소다.
if [ -n "${MONGO_PRIMARY_ADDR:-}${MONGO_MEMBER_ADDR:-}" ]; then
  [ -n "${MONGO_PRIMARY_ADDR:-}" ] && [ -n "${MONGO_MEMBER_ADDR:-}" ] || { echo "MONGO_PRIMARY_ADDR and MONGO_MEMBER_ADDR must be set together" >&2; exit 1; }
  check_addr MONGO_PRIMARY_ADDR "$MONGO_PRIMARY_ADDR"
  check_addr MONGO_MEMBER_ADDR "$MONGO_MEMBER_ADDR"
  [ "$MONGO_PRIMARY_ADDR" != "$MONGO_MEMBER_ADDR" ] || { echo "MONGO_MEMBER_ADDR must differ from MONGO_PRIMARY_ADDR" >&2; exit 1; }
  # 계정은 복제로 따라온다. 관리자 비밀번호를 2번째 호스트에 둘 이유가 없다.
  [ -z "${MONGO_INITDB_ROOT_USERNAME:-}${MONGO_INITDB_ROOT_PASSWORD:-}${MONGO_INITDB_ROOT_USERNAME_FILE:-}${MONGO_INITDB_ROOT_PASSWORD_FILE:-}" ] || { echo "MONGO_INITDB_ROOT_* must not be set with MONGO_PRIMARY_ADDR" >&2; exit 1; }
fi

dst=/etc/mongo-keyfile
cp "$src" "$dst"
chown mongodb:mongodb "$dst"
chmod 400 "$dst"

[ "$1" = mongod ] && shift
set -- docker-entrypoint.sh mongod --replSet "$MONGO_REPLSET" --keyFile "$dst" --bind_ip_all "$@"
[ -n "${MONGO_PRIMARY_ADDR:-}" ] || exec "$@"

# 내려갈 때 멤버 목록에서 먼저 빠져야 하므로 이 셸이 PID 1 로 남아 신호를 받는다.
stop() {
  trap '' TERM INT
  # 늦게 끝난 합류가 이탈을 되돌리지 않게 먼저 끝낸다.
  kill "$join" 2>/dev/null || true
  wait "$join" || true
  HOME=/tmp timeout -k 1 10 mongosh --quiet --nodb --eval 'var action = "leave"' --file /usr/local/lib/rs-member.js \
    || echo "failed to leave the replica set; $MONGO_MEMBER_ADDR stays in the member list" >&2
  kill -TERM "$mongod" 2>/dev/null || true
  rc=0
  wait "$mongod" || rc=$?
  exit "$rc"
}
"$@" &
mongod=$!
# HOME: 기본값 /data/db 에 쓰면 공식 entrypoint 의 데이터 디렉터리 chown 과 겹친다.
HOME=/tmp mongosh --quiet --nodb --eval 'var action = "join"' --file /usr/local/lib/rs-member.js &
join=$!
trap stop TERM INT
wait "$mongod"
