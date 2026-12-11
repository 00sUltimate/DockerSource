#!/bin/sh
# replica set 을 한 번만 초기화한다. 이미 초기화돼 있으면 아무것도 하지 않는다.
# 필요: MONGO_REPLSET, MONGO_RS_MEMBERS (host:port 쉼표 목록), MONGO_INITDB_ROOT_USERNAME / PASSWORD,
# MONGO_MONITOR_USER / PASSWORD (exporter 용 clusterMonitor 계정. primary 선출 뒤 없으면 만들고, 역할이 같은 기존 계정이면 비밀번호만 맞추며, 역할이 다르면 실패한다).
# 초기화는 첫 번째 멤버로, 계정 작업은 선출된 primary 로 접속한다. 비밀번호는 인자가 아니라 eval 안에서 환경변수로 쓴다.
set -eu

: "${MONGO_REPLSET:?}" "${MONGO_RS_MEMBERS:?}" "${MONGO_INITDB_ROOT_USERNAME:?}" "${MONGO_INITDB_ROOT_PASSWORD:?}"
: "${MONGO_MONITOR_USER:?}" "${MONGO_MONITOR_PASSWORD:?}"
# 개행은 거부한다.
for v in "$MONGO_MONITOR_USER" "$MONGO_MONITOR_PASSWORD"; do
  case "$v" in
    *'
'*) echo "MONGO_MONITOR_USER / PASSWORD must not contain a newline" >&2; exit 1 ;;
  esac
done
# root 와 같은 이름이면 기존 root 의 역할이 바뀌므로 거부한다.
[ "$MONGO_MONITOR_USER" != "$MONGO_INITDB_ROOT_USERNAME" ] || { echo "MONGO_MONITOR_USER must differ from MONGO_INITDB_ROOT_USERNAME" >&2; exit 1; }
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
    // 계정은 primary 에만 만들 수 있다. 첫 멤버가 secondary 일 수 있으므로 rs.status() 로 primary 를 찾아 거기에 접속한다 (최대 60초).
    // initiate 직후에는 status 가 잠시 실패할 수 있어 재시도로 흡수한다.
    const findPrimary = () => { try { return rs.status().members.find(m => m.stateStr === "PRIMARY"); } catch (e) { return undefined; } };
    let primary;
    for (let i = 0; !(primary = findPrimary()); i++) {
      if (i >= 30) throw new Error("no primary elected");
      sleep(2000);
    }
    const admin = new Mongo(primary.name).getDB("admin");
    admin.auth(process.env.MONGO_INITDB_ROOT_USERNAME, process.env.MONGO_INITDB_ROOT_PASSWORD);
    const user = process.env.MONGO_MONITOR_USER, pwd = process.env.MONGO_MONITOR_PASSWORD;
    const want = ["clusterMonitor@admin", "read@local"];
    const existing = admin.getUser(user);
    if (!existing) {
      admin.createUser({user, pwd, roles: [{role: "clusterMonitor", db: "admin"}, {role: "read", db: "local"}]});
      print("monitor user created");
    } else if (existing.roles.map(r => r.role + "@" + r.db).sort().join() === want.join()) {
      // 역할이 기대와 같을 때만 비밀번호를 맞춘다.
      admin.updateUser(user, {pwd});
      print("monitor user password updated");
    } else {
      throw new Error("user " + user + " already exists with unexpected roles; refusing to change it");
    }'
