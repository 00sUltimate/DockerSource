#!/bin/sh
# replica set 을 한 번만 초기화한다. 이미 초기화돼 있으면 아무것도 하지 않는다.
# 필요: MONGO_REPLSET, MONGO_RS_MEMBERS (host:port 쉼표 목록), MONGO_INITDB_ROOT_USERNAME / PASSWORD,
# MONGO_MONITOR_USER / PASSWORD (exporter 용 clusterMonitor 계정. primary 선출 뒤 없으면 만들고 있으면 비밀번호를 맞춘다).
# 접속은 첫 번째 멤버로 한다. 비밀번호는 인자가 아니라 eval 안에서 환경변수로 쓴다.
set -eu

: "${MONGO_REPLSET:?}" "${MONGO_RS_MEMBERS:?}" "${MONGO_INITDB_ROOT_USERNAME:?}" "${MONGO_INITDB_ROOT_PASSWORD:?}"
: "${MONGO_MONITOR_USER:?}" "${MONGO_MONITOR_PASSWORD:?}"
# 개행은 거부한다. exporter URI 에 들어가므로 비밀번호는 URL 에 안전한 문자만 쓴다 (README).
for v in "$MONGO_MONITOR_USER" "$MONGO_MONITOR_PASSWORD"; do
  case "$v" in
    *'
'*) echo "MONGO_MONITOR_USER / PASSWORD must not contain a newline" >&2; exit 1 ;;
  esac
done
first="${MONGO_RS_MEMBERS%%,*}"

tries=0
until mongosh --quiet --host "$first" --eval 'db.adminCommand({ping: 1}).ok' >/dev/null 2>&1; do
  tries=$((tries + 1))
  [ "$tries" -le 60 ] || { echo "mongod at $first is not reachable" >&2; exit 1; }
  sleep 2
done

exec mongosh --quiet --host "$first" --eval '
    db.getSiblingDB("admin").auth(process.env.MONGO_INITDB_ROOT_USERNAME, process.env.MONGO_INITDB_ROOT_PASSWORD);
    try {
      rs.status();
      print("replica set already initialized");
    } catch (e) {
      // 94 = NotYetInitialized. 그 밖의 오류는 숨기지 않는다.
      if (e.code !== 94) throw e;
      const members = process.env.MONGO_RS_MEMBERS.split(",").map((host, _id) => ({_id, host}));
      printjson(rs.initiate({_id: process.env.MONGO_REPLSET, members}));
    }
    // 계정은 primary 에만 만들 수 있으므로 선출을 기다린다 (최대 60초).
    for (let i = 0; !db.hello().isWritablePrimary; i++) {
      if (i >= 30) throw new Error("no primary elected");
      sleep(2000);
    }
    const admin = db.getSiblingDB("admin");
    const user = process.env.MONGO_MONITOR_USER, pwd = process.env.MONGO_MONITOR_PASSWORD;
    const roles = [{role: "clusterMonitor", db: "admin"}, {role: "read", db: "local"}];
    if (admin.getUser(user)) {
      admin.updateUser(user, {pwd, roles});
      print("monitor user updated");
    } else {
      admin.createUser({user, pwd, roles});
      print("monitor user created");
    }'
