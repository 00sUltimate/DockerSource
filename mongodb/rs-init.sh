#!/bin/sh
# replica set 을 한 번만 초기화한다. 이미 초기화돼 있으면 계정만 맞춘다.
# 필요: MONGO_REPLSET, MONGO_RS_MEMBERS (host:port 쉼표 목록), MONGO_INITDB_ROOT_USERNAME / PASSWORD,
# MONGO_MONITOR_USER / PASSWORD (exporter 용 clusterMonitor 계정. primary 선출 뒤 없으면 만들고, 역할이 같은 기존 계정이면 비밀번호만 맞추며, 역할이 다르면 실패한다).
# 선택: MONGO_CORE_USER / PASSWORD / DB (코어 전용 계정. MONGO_CORE_DB 에 만들고 그 DB 의 readWrite 만 준다. 셋을 모두 주거나 모두 비운다).
# 선택: MONGO_LOG_USER / PASSWORD / CAPPED_BYTES (앱 로그 적재 계정과 capped 컬렉션 app_logs. MONGO_CORE_DB 에 만들고 app_logs insert 와 컬렉션 목록만 허용한다.
# 셋을 모두 주거나 모두 비운다. 다시 돌리면 상한과 비밀번호를 맞추며, 상한을 줄이면 넘치는 오래된 로그가 지워진다. app_logs 가 capped 가 아니면 실패한다).
# 초기화는 첫 번째 멤버로, 계정 작업은 선출된 primary 로 접속한다. 비밀번호는 인자가 아니라 eval 안에서 환경변수로 쓴다.
set -eu

: "${MONGO_REPLSET:?}" "${MONGO_RS_MEMBERS:?}" "${MONGO_INITDB_ROOT_USERNAME:?}" "${MONGO_INITDB_ROOT_PASSWORD:?}"
: "${MONGO_MONITOR_USER:?}" "${MONGO_MONITOR_PASSWORD:?}"
if [ -n "${MONGO_CORE_USER:-}${MONGO_CORE_PASSWORD:-}${MONGO_CORE_DB:-}" ]; then
  [ -n "${MONGO_CORE_USER:-}" ] && [ -n "${MONGO_CORE_PASSWORD:-}" ] && [ -n "${MONGO_CORE_DB:-}" ] \
    || { echo "MONGO_CORE_USER / PASSWORD / DB must be set together" >&2; exit 1; }
  case "$MONGO_CORE_DB" in
    *[!A-Za-z0-9_-]*) echo "MONGO_CORE_DB must contain only letters, digits, _ and -" >&2; exit 1 ;;
    [Aa][Dd][Mm][Ii][Nn]|[Ll][Oo][Cc][Aa][Ll]|[Cc][Oo][Nn][Ff][Ii][Gg]) echo "MONGO_CORE_DB must not be a system database" >&2; exit 1 ;;
  esac
fi
if [ -n "${MONGO_LOG_USER:-}${MONGO_LOG_PASSWORD:-}${MONGO_LOG_CAPPED_BYTES:-}" ]; then
  [ -n "${MONGO_LOG_USER:-}" ] && [ -n "${MONGO_LOG_PASSWORD:-}" ] && [ -n "${MONGO_LOG_CAPPED_BYTES:-}" ] \
    || { echo "MONGO_LOG_USER / PASSWORD / CAPPED_BYTES must be set together" >&2; exit 1; }
  [ -n "${MONGO_CORE_DB:-}" ] || { echo "MONGO_LOG_* requires MONGO_CORE_USER / PASSWORD / DB" >&2; exit 1; }
  # 하한 1 MiB: 단위를 착각한 작은 값 (5, 100) 이 재실행 때 로그를 지우는 것을 막는다.
  case "$MONGO_LOG_CAPPED_BYTES" in
    *[!0-9]*|0*) false ;;
    *) [ "$MONGO_LOG_CAPPED_BYTES" -ge 1048576 ] ;;
  esac || { echo "MONGO_LOG_CAPPED_BYTES must be an integer of at least 1048576 (1 MiB)" >&2; exit 1; }
fi
# 개행은 거부한다.
for v in "$MONGO_MONITOR_USER" "$MONGO_MONITOR_PASSWORD" "${MONGO_CORE_USER:-}" "${MONGO_CORE_PASSWORD:-}" "${MONGO_LOG_USER:-}" "${MONGO_LOG_PASSWORD:-}"; do
  case "$v" in
    *'
'*) echo "MONGO_MONITOR_* / MONGO_CORE_* / MONGO_LOG_* must not contain a newline" >&2; exit 1 ;;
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
    // initiate 직후에는 status 가 잠시 실패하거나, PRIMARY 로 보여도 아직 쓰기를 받지 않을 수 있어 재시도로 흡수한다.
    let lastError;
    const findPrimary = () => {
      try {
        const conn = new Mongo(rs.status().members.find(m => m.stateStr === "PRIMARY").name);
        return conn.getDB("admin").hello().isWritablePrimary ? conn : undefined;
      } catch (e) { lastError = e.message; return undefined; }
    };
    let primary;
    for (let i = 0; !(primary = findPrimary()); i++) {
      if (i >= 30) throw new Error("no writable primary: " + lastError);
      sleep(2000);
    }
    const admin = primary.getDB("admin");
    admin.auth(process.env.MONGO_INITDB_ROOT_USERNAME, process.env.MONGO_INITDB_ROOT_PASSWORD);
    const ensureUser = (label, authDb, user, pwd, roles) => {
      const target = admin.getSiblingDB(authDb);
      const key = list => list.map(r => r.role + "@" + r.db).sort().join();
      const existing = target.getUser(user);
      if (!existing) {
        target.createUser({user, pwd, roles});
        print(label + " user created");
      } else if (key(existing.roles) === key(roles)) {
        // 역할이 기대와 같을 때만 비밀번호를 맞춘다.
        target.updateUser(user, {pwd});
        print(label + " user password updated");
      } else {
        throw new Error("user " + user + " already exists with unexpected roles; refusing to change it");
      }
    };
    ensureUser("monitor", "admin", process.env.MONGO_MONITOR_USER, process.env.MONGO_MONITOR_PASSWORD,
      [{role: "clusterMonitor", db: "admin"}, {role: "read", db: "local"}]);
    const coreDb = process.env.MONGO_CORE_DB;
    // 계정을 코어의 DB 에 두면 접속 URI 에 authSource 가 필요 없다.
    if (coreDb) ensureUser("core", coreDb, process.env.MONGO_CORE_USER, process.env.MONGO_CORE_PASSWORD, [{role: "readWrite", db: coreDb}]);
    if (process.env.MONGO_LOG_USER) {
      const core = admin.getSiblingDB(coreDb);
      const size = Number(process.env.MONGO_LOG_CAPPED_BYTES);
      // 계정보다 먼저 만든다. 적재기가 먼저 붙으면 첫 쓰기가 일반 컬렉션을 만든다.
      const existing = core.getCollectionInfos({name: "app_logs"})[0];
      if (!existing) core.createCollection("app_logs", {capped: true, size});
      else if (existing.options.capped) core.runCommand({collMod: "app_logs", cappedSize: size});
      else throw new Error("app_logs already exists and is not capped; refusing to change it");
      core.app_logs.createIndexes([{timestamp: -1}, {level: 1, timestamp: -1}]);
      print("app_logs capped at " + size + " bytes");
      const role = "appLogsWriter";
      const privileges = [
        {resource: {db: coreDb, collection: "app_logs"}, actions: ["insert"]},
        {resource: {db: coreDb, collection: ""}, actions: ["listCollections"]},
      ];
      if (core.getRole(role)) core.updateRole(role, {privileges, roles: []});
      else core.createRole({role, privileges, roles: []});
      ensureUser("log", coreDb, process.env.MONGO_LOG_USER, process.env.MONGO_LOG_PASSWORD, [{role, db: coreDb}]);
    }'
