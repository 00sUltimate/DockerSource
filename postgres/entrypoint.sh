#!/bin/sh
# PG_ROLE 에 따라 primary 는 공식 초기화 흐름 (init-primary.sh), replica 는 pg_basebackup 으로 데이터 디렉터리를 채운 뒤 기동한다.
set -eu

PG_ROLE="${PG_ROLE:-}"
case "$PG_ROLE" in
  primary) ;;
  replica)
    : "${PRIMARY_HOST:?PRIMARY_HOST is required for replica}"
    : "${REPLICATION_USER:?REPLICATION_USER is required for replica}"
    : "${REPLICATION_PASSWORD:?REPLICATION_PASSWORD is required for replica}"
    if [ "$(id -u)" = 0 ] && [ ! -s "$PGDATA/PG_VERSION" ]; then
      mkdir -p "$PGDATA"
      chown postgres:postgres "$PGDATA"
      chmod 700 "$PGDATA"
      tries=0
      until pg_isready -q -h "$PRIMARY_HOST" -p "${PRIMARY_PORT:-5432}"; do
        tries=$((tries + 1))
        [ "$tries" -le 60 ] || { echo "primary $PRIMARY_HOST is not reachable" >&2; exit 1; }
        sleep 2
      done
      # 중간에 실패하면 반쯤 채워진 디렉터리가 다음 기동을 막으므로 비운다.
      if ! su-exec postgres env PGPASSWORD="$REPLICATION_PASSWORD" pg_basebackup \
          -h "$PRIMARY_HOST" -p "${PRIMARY_PORT:-5432}" -U "$REPLICATION_USER" \
          -D "$PGDATA" -R -X stream -w; then
        find "$PGDATA" -mindepth 1 -delete
        echo "pg_basebackup failed" >&2
        exit 1
      fi
    fi
    ;;
  *) echo "PG_ROLE must be primary or replica (got '$PG_ROLE')" >&2; exit 1 ;;
esac

exec docker-entrypoint.sh "$@"
