#!/bin/sh
# keyFile 은 이미지에 굽지 않고 실행 시 마운트한다. mongod 는 400 권한과 mongodb 소유를 요구하므로 복사본을 만든다.
set -eu

: "${MONGO_REPLSET:?}"
src="${MONGO_KEYFILE_SRC:-/run/secrets/mongo-keyfile}"
[ -s "$src" ] || { echo "keyFile not found at $src" >&2; exit 1; }

dst=/etc/mongo-keyfile
cp "$src" "$dst"
chown mongodb:mongodb "$dst"
chmod 400 "$dst"

[ "$1" = mongod ] && shift
exec docker-entrypoint.sh mongod --replSet "$MONGO_REPLSET" --keyFile "$dst" --bind_ip_all "$@"
