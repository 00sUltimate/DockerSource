#!/bin/sh
# compose 로 띄운 전체를 Nginx 경유로 검사한다. 하나라도 실패하면 0 이 아닌 코드로 끝난다.
# 사용: scripts/smoke.sh   (ENV_FILE 로 환경 파일 지정, 기본 .env)
set -eu

cd "$(dirname "$0")/.."
ENV_FILE="${ENV_FILE:-.env}"
case "$ENV_FILE" in /*) env_path="$ENV_FILE" ;; *) env_path="./$ENV_FILE" ;; esac
set -a; . "$env_path"; set +a
# 비밀값은 docker exec 인자가 아니라 이 셸의 환경에서 -e NAME 으로 넘긴다 (인자에 값이 남지 않는다).
export PGPASSWORD="$APP_DB_PASSWORD" REDISCLI_AUTH="${REDIS_PASSWORD:-}"
dc() { docker compose --env-file "$ENV_FILE" "$@"; }

fail=0
repl_val="$$-$(date +%s)" # 실행마다 다른 값이어야 링크가 끊긴 복제본의 옛 값으로 통과하지 않는다
check() { # 이름, 기대 문자열, 명령...
  name="$1"; want="$2"; shift 2
  got=$("$@" 2>&1) || true
  if [ "$got" = "$want" ]; then echo "ok   $name"; else echo "FAIL $name: expected '$want', got '$got'"; fail=1; fi
}

# 클라이언트 도구는 각 이미지에 이미 있으므로 컨테이너 안에서 Nginx 서비스 이름으로 접속한다.
psql_via_nginx() { dc exec -T -e PGPASSWORD postgres-primary \
  psql -h nginx -p "$1" -U "$APP_DB_USER" -d "$POSTGRES_DB" -Atc 'SELECT 1'; }
redis_via_nginx() { dc exec -T -e REDISCLI_AUTH redis redis-cli --no-auth-warning -h nginx "$@"; }
# 컨테이너에 이미 있는 환경변수로 eval 안에서 인증한다.
mongo_eval() { dc exec -T -e MONGO_MONITOR_USER -e MONGO_CORE_USER -e MONGO_CORE_DB -e MONGO_LOG_USER mongo mongosh --quiet --eval \
  "db.getSiblingDB('admin').auth(process.env.MONGO_INITDB_ROOT_USERNAME, process.env.MONGO_INITDB_ROOT_PASSWORD); $1"; }
repl_count() { dc exec -T postgres-primary \
  psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Atc "SELECT count(*) FROM pg_stat_replication WHERE state = 'streaming'"; }

check "nginx -> pgbouncer SELECT 1" 1 psql_via_nginx 6432
check "nginx -> postgres direct SELECT 1" 1 psql_via_nginx 5432
check "nginx -> redis PING" PONG redis_via_nginx ping
redis_policy() { redis_via_nginx CONFIG GET maxmemory-policy | tail -n 1; }
check "redis maxmemory-policy" noeviction redis_policy

retry_check() { # 준비될 때까지 기다리는 항목: 이름, 기대값, 함수
  name="$1"; want="$2"; fn="$3"
  i=0
  until [ "$($fn 2>/dev/null || true)" = "$want" ]; do
    i=$((i + 1))
    if [ "$i" -ge 30 ]; then echo "FAIL $name"; fail=1; return; fi
    sleep 2
  done
  echo "ok   $name"
}
redis_link() { dc exec -T -e REDISCLI_AUTH redis-replica redis-cli --no-auth-warning info replication | tr -d '\r' | sed -n 's/^master_link_status://p'; }
# primary 에 쓴 키가 복제본에서 읽히는지 (Nginx 경유로 primary 에 쓴다).
redis_propagated() { redis_via_nginx SET smoke:repl "$repl_val" >/dev/null && dc exec -T -e REDISCLI_AUTH redis-replica redis-cli --no-auth-warning GET smoke:repl; }
mongo_ok() { mongo_eval 'rs.status().ok'; }
retry_check "primary has 1 streaming replica" 1 repl_count
retry_check "redis replica link up" up redis_link
retry_check "redis key replicated to replica" "$repl_val" redis_propagated
retry_check "mongo rs.status().ok == 1" 1 mongo_ok

# exporter 는 이미지에 셸이 없고 호스트 포트도 열지 않으므로 nginx 컨테이너 (busybox wget) 에서 이름으로 읽는다.
# 대상이 준비되기 전에는 *_up 이 0 이라 retry_check 로 기다린다.
metric() { # 서비스:포트, 지표 이름 -> 값 (줄 "이름 값" 또는 "이름{...} 값")
  dc exec -T nginx wget -qO- "http://$1/metrics" | awk -v m="$2" '$1 == m || index($1, m "{") == 1 { print $2; exit }'
}
metric_has() { # 서비스:포트, 줄 정규식 -> 있으면 1
  dc exec -T nginx wget -qO- "http://$1/metrics" | grep -Eq "$2" && echo 1 || echo 0
}
exp_check() { retry_check "$1" 1 "$2"; }
pg_up() { metric postgres-exporter:9187 pg_up; }
pg_replica_up() { metric postgres-exporter-replica:9187 pg_up; }
pgb_up() { metric pgbouncer-exporter:9127 pgbouncer_up; }
redis_up() { metric redis-exporter:9121 redis_up; }
mongo_up() { metric mongodb-exporter:9216 mongodb_up; }
nginx_up() { metric nginx-exporter:9113 nginx_up; }
node_build() { metric node-exporter:9100 node_exporter_build_info; }
# pg_stat_replication 은 pg_monitor 권한이 있어야 다른 세션의 행이 보인다 (replica 1개 = 값이 있다).
pg_repl() { metric_has postgres-exporter:9187 '^pg_stat_replication_[a-z_]+(\{| )'; }
mongo_rs() { metric_has mongodb-exporter:9216 '^mongodb_rs_[a-z_]+(\{| )'; }
node_fs() { metric_has node-exporter:9100 '^node_filesystem_size_bytes\{[^}]*mountpoint="/"[^}]*\} '; }
exp_check "postgres_exporter pg_up 1 (primary)" pg_up
exp_check "postgres_exporter pg_stat_replication metric (needs pg_monitor)" pg_repl
exp_check "mongodb_exporter mongodb_rs_* metric" mongo_rs
exp_check "node_exporter filesystem_size mountpoint=/" node_fs
exp_check "postgres_exporter pg_up 1 (replica)" pg_replica_up
exp_check "pgbouncer_exporter pgbouncer_up 1" pgb_up
exp_check "redis_exporter redis_up 1" redis_up
exp_check "mongodb_exporter mongodb_up 1" mongo_up
exp_check "nginx_exporter nginx_up 1" nginx_up
exp_check "node_exporter node_exporter_build_info 1" node_build

# exporter 계정은 superuser 가 아니고 pg_monitor 멤버다. Mongo 는 clusterMonitor 와 local read 만 가진다.
pg_monitor_role() { dc exec -T postgres-primary psql -v mon="$MONITOR_DB_USER" -U "$POSTGRES_USER" -d "$POSTGRES_DB" -At <<'SQL'
SELECT rolsuper, pg_has_role(rolname, 'pg_monitor', 'member') FROM pg_roles WHERE rolname = :'mon'
SQL
}
check "postgres monitor role: not superuser, pg_monitor member" "f|t" pg_monitor_role
mongo_monitor_roles() { mongo_eval "db.getSiblingDB('admin').getUser(process.env.MONGO_MONITOR_USER).roles.map(r => r.role + '@' + r.db).sort().join(',')"; }
check "mongo monitor roles" "clusterMonitor@admin,read@local" mongo_monitor_roles

# 코어 계정은 자기 DB 에만 쓴다 (13 = Unauthorized).
: "${MONGO_CORE_USER:?}" "${MONGO_CORE_PASSWORD:?}" "${MONGO_CORE_DB:?}"
mongo_core_scope() { dc exec -T -e MONGO_CORE_USER -e MONGO_CORE_PASSWORD -e MONGO_CORE_DB mongo mongosh --quiet --eval '
  const core = db.getSiblingDB(process.env.MONGO_CORE_DB);
  core.auth(process.env.MONGO_CORE_USER, process.env.MONGO_CORE_PASSWORD);
  const write = d => { try { return d.smoke.updateOne({_id: 1}, {$set: {ok: 1}}, {upsert: true}).acknowledged; } catch (e) { return e.code; } };
  [core, db.getSiblingDB("smoke_other"), db.getSiblingDB("admin")].map(write).join()'; }
check "mongo core user writes only its own db" "true,13,13" mongo_core_scope

mongo_core_roles() { mongo_eval "db.getSiblingDB(process.env.MONGO_CORE_DB).getUser(process.env.MONGO_CORE_USER).roles.map(r => r.role + '@' + r.db).sort().join(',')"; }
check "mongo core roles" "readWrite@$MONGO_CORE_DB" mongo_core_roles

# 앱 로그: 적재 계정은 Nginx 를 거쳐 app_logs 에 넣기만 한다 (13 = Unauthorized).
: "${MONGO_LOG_USER:?}" "${MONGO_LOG_PASSWORD:?}" "${MONGO_LOG_CAPPED_BYTES:?}"
mongo_log() { # nginx 호스트, 식 (core = MONGO_CORE_DB) -> 값 또는 오류 코드
  dc exec -T -e MONGO_LOG_USER -e MONGO_LOG_PASSWORD -e MONGO_CORE_DB mongo mongosh --quiet --nodb --eval "
    const core = new Mongo('mongodb://$1:27017/?directConnection=true').getDB(process.env.MONGO_CORE_DB);
    core.auth(process.env.MONGO_LOG_USER, process.env.MONGO_LOG_PASSWORD);
    let out; try { out = $2; } catch (e) { out = e.code; } print(out);"; }
log_insert='core.app_logs.insertOne({timestamp: new Date(), level: "INFO", message: "smoke"}).acknowledged'
check "nginx -> mongo log user inserts into app_logs" true mongo_log nginx "$log_insert"
check "mongo log user cannot read app_logs" 13 mongo_log nginx 'core.app_logs.findOne()'
check "mongo log user cannot delete from app_logs" 13 mongo_log nginx 'core.app_logs.deleteOne({})'
check "mongo log user cannot insert elsewhere" 13 mongo_log nginx 'core.smoke.insertOne({})'
check "mongo log user lists collections" true mongo_log nginx 'core.getCollectionNames().includes("app_logs")'

# 상한을 1 MiB 로 줄여 넘치게 넣고 .env 값으로 되돌린다. rs-init.sh 재실행 검사를 겸한다.
reinit_ok() { # -e NAME=값 ... -> 성공하면 ok, 실패하면 출력
  if out=$(dc run --rm --no-deps -T "$@" mongo-init 2>&1); then echo ok; else echo "$out"; fi; }
app_logs() { mongo_eval "const logs = db.getSiblingDB(process.env.MONGO_CORE_DB).app_logs; $1"; }
cap() { app_logs 'logs.stats().maxSize'; }
check "rs-init rerun with a smaller cap" ok reinit_ok -e MONGO_LOG_CAPPED_BYTES=1048576
check "app_logs cap shrunk" 1048576 cap
check "mongo log user inserts 3 MiB" 3001 mongo_log nginx '[{message: "oldest"}, ...Array.from({length: 3000}, (_, i) => ({message: "fill" + i, pad: "x".repeat(1024)}))]
  .map(d => ({timestamp: new Date(), level: "INFO", ...d})).reduce((b, d) => b.insert(d), core.app_logs.initializeOrderedBulkOp()).execute().insertedCount'
check "app_logs stays under the cap, oldest gone, newest kept" "true,0,1" app_logs \
  '[logs.stats().size <= 1048576, ...["oldest", "fill2999"].map(message => logs.countDocuments({message}))].join()'
check "app_logs level + timestamp query uses the index" "true,false" app_logs \
  'const plan = JSON.stringify(logs.find({level: "ERROR", timestamp: {$gte: new Date(0)}}).sort({timestamp: -1}).explain().queryPlanner.winningPlan);
  [plan.includes("level_1_timestamp_-1"), plan.includes("COLLSCAN")].join()'
check "rs-init rerun with the configured cap" ok reinit_ok
check "app_logs cap restored" "$MONGO_LOG_CAPPED_BYTES" cap

partial_log_env() { reinit_ok -e MONGO_LOG_CAPPED_BYTES= | grep -o 'MONGO_LOG_USER / .* together'; }
check "rs-init rejects partial MONGO_LOG_*" "MONGO_LOG_USER / PASSWORD / CAPPED_BYTES must be set together" partial_log_env
# capped 가 아닌 app_logs 는 그대로 두고 실패한다. 별도 DB 에서 보고 지운다.
plain_app_logs() {
  mongo_eval 'db.getSiblingDB("smoke_plain").app_logs.insertOne({_id: 1})' >/dev/null
  reinit_ok -e MONGO_CORE_DB=smoke_plain | grep -o 'app_logs already exists and is not capped' | head -n 1
  mongo_eval 'const d = db.getSiblingDB("smoke_plain"); print([d.app_logs.countDocuments(), d.app_logs.isCapped(), d.getUser(process.env.MONGO_LOG_USER)].join()); d.dropAllUsers(); d.dropDatabase();' | head -n 1
}
check "rs-init refuses a non-capped app_logs" "app_logs already exists and is not capped
1,false," plain_app_logs

# 2번째 멤버: 투표권 없이 합류하고, 정상 종료하면 목록에서 빠지고, 다시 뜨면 다시 합류한다.
mongo_member() { mongo_eval 'const m = rs.conf().members.find(m => m.host === "mongo-replica:27017");
  m ? [m.votes, m.priority, rs.status().members.find(s => s.name === m.host).stateStr].join() : "absent"'; }
retry_check "mongo replica joined as non-voting secondary" "0,0,SECONDARY" mongo_member
dc stop mongo-replica >/dev/null 2>&1
check "mongo replica left on stop" absent mongo_member
dc start mongo-replica >/dev/null 2>&1
retry_check "mongo replica rejoined after restart" "0,0,SECONDARY" mongo_member

# 모니터링. Prometheus · Alertmanager 는 nginx 컨테이너 (busybox wget) 에서 이름으로 읽는다.
# 대상은 prometheus/targets/local 의 7개다. 첫 scrape 가 끝나기 전에는 health 가 비어 있어 retry_check 로 기다린다.
prom_api() { dc exec -T nginx wget -qO- "http://prometheus:9090/api/v1/$1"; }
prom_targets_up() {
  health=$(prom_api 'targets?state=active' | grep -o '"health":"[a-z]*"')
  n=$(printf '%s\n' "$health" | grep -c '"up"' || true)
  bad=$(printf '%s\n' "$health" | grep -vc '"up"' || true)
  if [ "$n" -ge 7 ] && [ "$bad" -eq 0 ]; then echo 1; else echo "up=$n other=$bad"; fi
}
# 로컬에는 WAS 대상이 없어 targets 검사에 안 잡히므로 렌더된 설정에서 was job 을 확인한다.
prom_was_job() {
  job=$(prom_api status/config | sed 's/\\n/\n/g' | awk '/^- job_name:/ { on = ($3 == "was") } on')
  if printf '%s\n' "$job" | grep -qx '  metrics_path: /actuator/prometheus' && printf '%s\n' "$job" | grep -q ' /etc/prometheus/targets/was\.yml$'; then echo 1; else echo 0; fi
}
prom_rules_loaded() {
  rules=$(prom_api rules)
  n=$(printf '%s' "$rules" | grep -o '"type":"alerting"' | wc -l)
  want=$(grep -c '^      - alert:' prometheus/rules/candidates.yml)
  if printf '%s' "$rules" | grep -q '"name":"candidates"' && ! printf '%s' "$rules" | grep -q '"health":"err"' && [ "$n" -eq "$want" ]; then echo 1; else echo "alerting rules=$n want=$want"; fi
}
prom_has_alertmanager() { prom_api alertmanagers | grep -q '"activeAlertmanagers":\[{' && echo 1 || echo 0; }
# 비밀번호는 grafana 컨테이너 안의 환경변수에서 읽고 이 셸 · 출력에는 나오지 않는다.
# 예외: Basic 헤더가 컨테이너 안 wget 인자 (그 컨테이너의 /proc) 에 남는다. 로컬 · CI 전용 smoke 라 허용한다 (운영에서 쓰지 않는다).
grafana_ds_health() {
  dc exec -T grafana sh -c 'wget -qO- --header "Authorization: Basic $(printf "admin:%s" "$GF_SECURITY_ADMIN_PASSWORD" | base64 | tr -d "\n")" http://127.0.0.1:3000/api/datasources/uid/prometheus/health' \
    | grep -q '"status":"OK"' && echo 1 || echo 0
}
retry_check "prometheus file_sd targets all up" 1 prom_targets_up
retry_check "prometheus was job reads was.yml at /actuator/prometheus" 1 prom_was_job
retry_check "prometheus candidates rules loaded" 1 prom_rules_loaded
retry_check "prometheus sees alertmanager" 1 prom_has_alertmanager
retry_check "grafana prometheus datasource health OK" 1 grafana_ds_health

# 읽기 포트 5433: 복제본 우선, 없으면 PgBouncer. 복제본을 멈추므로 복제본을 보는 검사들 뒤에 둔다.
read_recovery() { # nginx 호스트 -> pg_is_in_recovery()
  dc exec -T -e PGPASSWORD -e PGCONNECT_TIMEOUT=2 postgres-primary \
    psql -h "$1" -p 5433 -U "$APP_DB_USER" -d "$POSTGRES_DB" -Atc 'SELECT pg_is_in_recovery()'; }
replica_read() { read_recovery nginx; }
retry_check "nginx 5433 -> replica (pg_is_in_recovery t)" t replica_read
# 1순위 확인. 순번은 worker 마다 따로라 worker 수 + 1 번 물으면 어느 한 worker 는 두 번 받는다.
# PgBouncer 가 backup 이 아니면 그 두 번 중 하나는 f 다.
workers=$(dc exec -T nginx sh -c 'ps | grep -c "[n]ginx: worker"') || workers=0
replica_reads() {
  [ "$workers" -ge 1 ] || { echo "no nginx worker found"; return; }
  dc exec -T -e PGPASSWORD postgres-primary sh -c \
    'i=0; while [ "$i" -le "$1" ]; do psql -h nginx -p 5433 -U "$2" -d "$3" -Atc "SELECT pg_is_in_recovery()"; i=$((i + 1)); done | sort -u' \
    sh "$workers" "$APP_DB_USER" "$POSTGRES_DB"; }
check "nginx 5433 -> replica on every connection" t replica_reads

# 복제본 · MongoDB 주소를 주지 않은 nginx 를 하나 더 띄운다. SHOW VERSION 은 PgBouncer 만 답한다.
# 복제본을 멈추기 전에 띄우고 지운다 (멈춘 복제본의 IP 를 가져가지 않게).
solo="smoke-nginx-solo-$$"
trap 'docker rm -f "$solo" >/dev/null 2>&1 || true' EXIT
# dash 는 신호로 끝나면 EXIT trap 을 실행하지 않는다.
trap 'exit 130' INT
trap 'exit 143' TERM
# compose 는 진행 상황도 stderr 로 내므로 실패했을 때만 보인다.
quiet() { out=$("$@" 2>&1) || { printf '%s\n' "$out" >&2; return 1; }; }
quiet dc run -d --no-deps --name "$solo" -e POSTGRES_REPLICA_UPSTREAM= -e MONGODB_UPSTREAM= nginx
solo_pgbouncer() {
  PGPASSWORD="$PGBOUNCER_STATS_PASSWORD" dc exec -T -e PGPASSWORD postgres-primary \
    psql -h "$solo" -p 5433 -U "$PGBOUNCER_STATS_USER" -d pgbouncer -Atc 'SHOW VERSION' | cut -d' ' -f1; }
retry_check "nginx without replica upstream: 5433 -> pgbouncer" PgBouncer solo_pgbouncer
solo_read() { read_recovery "$solo"; }
check "nginx without replica upstream: 5433 query" f solo_read
# 0.0.0.0 만 본다. 127.0.0.11 은 도커 내장 DNS 다.
solo_ports() { docker exec "$solo" netstat -ltn | sed -n 's/.* 0\.0\.0\.0:\([0-9][0-9]*\) .*/\1/p' | sort -un | paste -sd' ' -; }
check "nginx without mongodb upstream: listening ports" "5432 5433 6379 6432 8081" solo_ports
docker rm -f "$solo" >/dev/null

quiet dc stop postgres-replica
# 재시도 없이 첫 연결이 PGCONNECT_TIMEOUT 안에 넘어가야 한다.
check "nginx 5433 -> pgbouncer after replica stop (pg_is_in_recovery f)" f replica_read
quiet dc start postgres-replica
retry_check "nginx 5433 -> replica again after restart" t replica_read

# MongoDB 가 꺼진 채 nginx 를 띄운다. 다른 포트는 바로 되고, 27017 은 MongoDB 가 돌아오면 재기동 없이 이어진다.
quiet dc stop mongo
quiet dc run -d --no-deps --name "$solo" nginx
retry_check "nginx starts while mongo is down: 5433 query" t solo_read
quiet dc start mongo
solo_log_insert() { mongo_log "$solo" "$log_insert"; }
retry_check "nginx started without mongo: 27017 works once mongo is back" true solo_log_insert
docker rm -f "$solo" >/dev/null
# 임시 nginx 가 가져갔던 IP 를 mongo 에 돌려준다. 비워 두면 다음 실행에서 재시작한 복제본이 그 IP 를 받아, 옛 IP 를 쥔 nginx 의 5433 검사가 실패한다.
quiet dc stop mongo
quiet dc start mongo

[ "$fail" -eq 0 ] && echo "smoke passed"
exit "$fail"
