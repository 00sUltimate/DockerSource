#!/bin/sh
# PG_ROLE 에 따라 primary 는 공식 초기화 흐름 (init-primary.sh), replica 는 pg_basebackup 으로 데이터 디렉터리를 채운 뒤 기동한다.
set -eu

PG_ROLE="${PG_ROLE:-}"
case "$PG_ROLE" in
  primary)
    # 승격 전 standby 볼륨을 primary 로 띄우면 split brain 이 되므로 막는다.
    if [ -e "$PGDATA/standby.signal" ]; then
      echo "PG_ROLE=primary but $PGDATA has standby.signal; empty the directory and start again" >&2
      exit 1
    fi
    ;;
  replica)
    : "${PRIMARY_HOST:?PRIMARY_HOST is required for replica}"
    : "${REPLICATION_USER:?REPLICATION_USER is required for replica}"
    : "${REPLICATION_PASSWORD:?REPLICATION_PASSWORD is required for replica}"
    # 비루트로 기동하면 basebackup · 검사를 건너뛰게 되므로 조용히 넘기지 않고 거절한다.
    if [ "$(id -u)" != 0 ]; then
      echo "replica must start as root (the entrypoint drops to postgres itself)" >&2
      exit 1
    fi
    if [ -s "$PGDATA/PG_VERSION" ]; then
      # standby.signal 이 없으면 반쯤 받은 basebackup 이거나 승격된 볼륨이다.
      if [ ! -e "$PGDATA/standby.signal" ]; then
        echo "PG_ROLE=replica but $PGDATA has no standby.signal (partial basebackup or promoted volume); empty the directory and start again" >&2
        exit 1
      fi
    else
      mkdir -p "$PGDATA"
      chown postgres:postgres "$PGDATA"
      chmod 700 "$PGDATA"
      tries=0
      until pg_isready -q -h "$PRIMARY_HOST" -p "${PRIMARY_PORT:-5432}"; do
        tries=$((tries + 1))
        [ "$tries" -le 60 ] || { echo "primary $PRIMARY_HOST is not reachable" >&2; exit 1; }
        sleep 2
      done
      # 비밀번호는 인자가 아니라 환경변수로 넘긴다 (su-exec 는 환경을 유지한다).
      export PGPASSWORD="$REPLICATION_PASSWORD"
      # 중간에 실패하면 반쯤 채워진 디렉터리가 다음 기동을 막으므로 비운다.
      if ! su-exec postgres pg_basebackup \
          -h "$PRIMARY_HOST" -p "${PRIMARY_PORT:-5432}" -U "$REPLICATION_USER" \
          -D "$PGDATA" -R -X stream -w; then
        find "$PGDATA" -mindepth 1 -delete
        echo "pg_basebackup failed" >&2
        exit 1
      fi
      unset PGPASSWORD
    fi
    ;;
  *) echo "PG_ROLE must be primary or replica (got '$PG_ROLE')" >&2; exit 1 ;;
esac

exec docker-entrypoint.sh "$@"
