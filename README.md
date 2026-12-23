# DockerSource

Endless Trip 데이터 계층 (PostgreSQL · PgBouncer · Redis · MongoDB · Nginx stream) 컨테이너 이미지, exporter 실행 정의, 로컬 검증 도구.
각 EC2 는 여기서 만든 이미지를 받아 실행한다. **EC2 를 만드는 Terraform 은 이 저장소 범위가 아니다.**

## 구성요소

| 폴더 | 베이스 | 포트 | 필수 환경변수 | 선택 환경변수 |
|---|---|---|---|---|
| `postgres/` | `postgres:16.16-alpine` | 5432 | `PG_ROLE` (`primary` \| `replica`), `POSTGRES_PASSWORD`, `REPLICATION_PASSWORD`, `APP_DB_USER`, `APP_DB_PASSWORD`, `MONITOR_DB_USER`, `MONITOR_DB_PASSWORD`; replica 는 `PRIMARY_HOST` 추가 | `REPLICATION_USER` (기본 `replicator`), `PG_HBA_REPLICATION_CIDRS` (기본 사설 대역 3개), `PRIMARY_PORT` |
| `pgbouncer/` | `alpine:3.25` + `apk add pgbouncer` (1.26.1) | 6432 | `PGBOUNCER_DB_HOST`, `PGBOUNCER_DB_NAME`, `PGBOUNCER_DB_USER`, `PGBOUNCER_DB_PASSWORD`, `PGBOUNCER_STATS_USER`, `PGBOUNCER_STATS_PASSWORD` | `PGBOUNCER_DB_PORT` |
| `redis/` | `redis:7.4-alpine` | 6379 | `REDIS_PASSWORD` (비우면 기동 실패. 무인증은 `REDIS_AUTH_DISABLED=true` 일 때만) | `REDIS_MAXMEMORY` (기본 256mb), `REDIS_PRIMARY_HOST` · `REDIS_PRIMARY_PORT` (기본 6379) — 주면 그 primary 의 읽기 전용 복제본으로 기동 |
| `mongodb/` | `mongo:7.0` | 27017 | `MONGO_REPLSET`, keyFile (`/run/secrets/mongo-keyfile` 에 마운트), `MONGO_INITDB_ROOT_USERNAME` / `PASSWORD` (`rs-init.sh` 는 `MONGO_MONITOR_USER` / `PASSWORD` 도 필요). 2번째 멤버는 `MONGO_INITDB_ROOT_*` 를 주지 않는다 | `MONGO_KEYFILE_SRC`, `MONGO_PRIMARY_ADDR` · `MONGO_MEMBER_ADDR` (`host:port`) — 주면 투표권 없는 멤버로 합류. `rs-init.sh` 용: `MONGO_CORE_USER` · `MONGO_CORE_PASSWORD` · `MONGO_CORE_DB` — 주면 코어 계정 생성, `MONGO_LOG_USER` · `MONGO_LOG_PASSWORD` · `MONGO_LOG_CAPPED_BYTES` — 주면 앱 로그 컬렉션과 적재 계정 생성 |
| `nginx/` | `nginx:1.28-alpine` | 6432 (PgBouncer) · 5432 (PG 직결) · 5433 (PG 읽기) · 6379 (Redis) · 27017 (MongoDB, `MONGODB_UPSTREAM` 을 줄 때만) · 8081 (`/nginx_status`, 사설 대역만) | `PGBOUNCER_UPSTREAM`, `POSTGRES_UPSTREAM`, `REDIS_UPSTREAM` (`host:port`) | `POSTGRES_REPLICA_UPSTREAM` (`host:port`, 5433 의 1순위), `MONGODB_UPSTREAM` (`host:port`, 주면 27017 을 연다) |

- PostgreSQL: `max_connections=100`, `wal_level=replica`, scram-sha-256. replica 는 데이터 디렉터리가 비어 있으면 `pg_basebackup -R` 로 받아 스트리밍 복제로 기동한다. WAL 아카이브는 후속 이슈.
- PgBouncer: `transaction` 풀, `max_client_conn=200`, `default_pool_size=40`, `reserve_pool_size=5`, `max_prepared_statements=0` (PgJDBC `prepareThreshold=0` 전제).
- 앱 계정: primary 첫 기동 시 `APP_DB_USER` 를 비-superuser 로 만들고 `POSTGRES_DB` 의 소유자로 둔다 (Flyway 가 테이블 생성 가능). PgBouncer 도 이 계정으로 접속한다. `POSTGRES_USER` 는 관리용이다.
- 역할 강제: replica 볼륨에 `standby.signal` 이 없거나 primary 볼륨에 있으면 기동을 거부한다. 이때는 디렉터리를 비우고 다시 시작한다.
- Nginx `proxy_timeout`: PgBouncer · Redis · PG 읽기 · MongoDB 1시간, PG 직결 6시간 (Flyway · Batch 장시간 쿼리).
- Nginx 읽기 포트 5433: `POSTGRES_REPLICA_UPSTREAM` 복제본에 직결하고, 300ms 안에 연결되지 않으면 `PGBOUNCER_UPSTREAM` (primary) 으로 넘어간다. 값을 주지 않으면 PgBouncer 로만 간다. 복제 지연은 보지 않는다.
  - 복제본 주소는 **IP 로 준다.** 호스트 이름은 기동 때 한 번만 해석하며, 해석되지 않으면 nginx 전체가 기동에 실패한다 (`host not found in upstream`).
  - 실패한 복제본은 10초 동안 건너뛰고 (nginx 기본값, worker 별) 그 뒤 연결에서 다시 시도한다. 예비 PgBouncer 는 실패해도 제외하지 않는다 (`max_fails=0`).
  - 300ms 제한은 5433 의 PgBouncer 연결에도 걸린다.
  - 넘어가는 것은 TCP 연결이 실패할 때뿐이다. 복제본이 포트를 연 채 거절하면 (기동 중 · 연결 수 초과) 예비로 넘어가지 않는다.
  - 복제본 직결은 풀링이 없어 복제본의 `max_connections` (100) 를 직접 쓴다.
- Nginx 27017: `MONGODB_UPSTREAM` 을 주면 열고, 없으면 듣지 않는다. 다른 업스트림과 달리 이름을 실행 중에 해석하므로 (`resolve`, 컨테이너의 `/etc/resolv.conf` DNS, 10초마다) MongoDB 가 꺼져 있거나 이름이 풀리지 않아도 기동하고, 주소가 바뀌어도 재기동이 필요 없다. 클라이언트는 `directConnection=true` 로 접속한다 (없으면 드라이버가 replica set 멤버 주소로 직접 붙으려 한다).
- Redis: 영속화 없음, `noeviction`. 복제본은 `REDIS_PRIMARY_HOST` 로 켜며 primary 와 같은 `REDIS_PASSWORD` 로 인증한다 (`masterauth`). Sentinel · 자동 승격 없음.
  - 복제본에서는 `REDIS_MAXMEMORY` 가 적용되지 않는다 (`replica-ignore-maxmemory` 기본값). 복제본 호스트는 데이터 크기의 약 2배 메모리가 필요하다 — 전체 재동기화 동안 옛 · 새 데이터를 함께 둔다 (`repl-diskless-load swapdb`).
  - 복제본은 받은 RDB 를 디스크에 남기지 않고, 기동 때 `/data/dump.rdb` 가 있으면 지운다 (primary 도 같다). primary 에 닿지 못해도 기동하며, 새로 띄운 경우와 재시작한 경우는 빈 상태로 응답한다. 동기화한 뒤 링크가 끊기면 마지막으로 받은 데이터를 계속 응답한다 (`replica-serve-stale-data yes`).
  - `REDIS_PRIMARY_HOST` 는 호스트명 또는 IPv4 (IPv6 불가), `REDIS_PRIMARY_PORT` 는 1~65535 이며 `REDIS_PRIMARY_HOST` 없이는 줄 수 없다.
- MongoDB: `mongodb/rs-init.sh` 가 `MONGO_RS_MEMBERS` (쉼표 구분 `host:port`) 로 `rs.initiate` 를 한 번만 실행한다. 이미 초기화됐으면 계정만 맞춘다.
  - 코어 계정: `MONGO_CORE_USER` · `MONGO_CORE_PASSWORD` · `MONGO_CORE_DB` 를 모두 주면 (일부만 주면 실패) `MONGO_CORE_DB` 의 `readWrite` 만 가진 계정을 그 DB 에 만든다. 기존 볼륨에서도 `rs-init.sh` 를 다시 돌리면 생기고, 비밀번호도 같은 방법으로 바꾼다. 접속: `mongodb://<USER>:<PASSWORD>@<host>:27017/<DB>` (`authSource` 불필요, 비밀번호는 percent-encoding).
  - 앱 로그: `MONGO_LOG_USER` · `MONGO_LOG_PASSWORD` · `MONGO_LOG_CAPPED_BYTES` 를 모두 주면 (일부만 주거나 코어 계정 변수가 없으면 실패) `MONGO_CORE_DB` 에 capped 컬렉션 `app_logs`, 인덱스 `{timestamp: -1}` · `{level: 1, timestamp: -1}`, 적재 계정을 만든다. 계정은 `app_logs` 의 `insert` 와 그 DB 의 `listCollections` 만 가진다 (역할 `appLogsWriter`). 접속: `mongodb://<USER>:<PASSWORD>@<nginx>:27017/<DB>?directConnection=true`.
    - 다시 돌리면 상한 (`collMod` 의 `cappedSize`, MongoDB 6.0 이상) 과 비밀번호를 맞춘다. **상한을 줄이면 넘치는 오래된 로그가 지워진다.** capped 가 아닌 `app_logs` 가 이미 있으면 바꾸지 않고 실패한다.
  - 2번째 멤버: `MONGO_PRIMARY_ADDR` (primary 주소) 와 `MONGO_MEMBER_ADDR` (primary 가 이 멤버에 닿는 주소) 를 함께 주면 `votes: 0` · `priority: 0` 멤버로 스스로 합류하고, SIGTERM 을 받으면 멤버 목록에서 빠진 뒤 내려간다. 자동 승격 · arbiter 없음. primary 가 없거나 초기화 전이면 될 때까지 재시도한다.
  - 멤버 목록 변경은 keyFile 의 내부 계정 (`__system`) 으로 한다. 2번째 호스트에 필요한 비밀은 keyFile 뿐이다. 단일 키 keyFile 만 지원한다 (키가 여러 개인 YAML 목록이면 합류 · 이탈이 안 된다).
  - 이탈 (최대 10초) 과 `mongod` 의 종료 대기 (기본 15초) 가 이어지므로 종료 유예를 40초로 준다 (`docker run --stop-timeout 40`). 비정상 종료하거나 primary 에 닿지 못하면 목록에 남지만 투표권이 없어 primary 의 쓰기 · 선출에는 영향이 없다 (첫 멤버의 종료 시간은 늘어난다. 아래). 같은 `MONGO_MEMBER_ADDR` 로 다시 뜨면 이어서 쓴다. 다른 주소로 바꿨으면 primary 에서 `rs.remove("<옛 주소>")` 로 지운다.
  - 멤버 목록에 2번째 멤버가 있으면 (죽어서 남아 있어도) 첫 멤버도 종료에 약 18초가 걸려 `--stop-timeout 40` 이 필요하다. 기본 10초면 SIGKILL 된다.
  - 합류한 뒤 primary 가 이 멤버를 정상으로 보는지 60초까지 확인해 로그에 `joined: <상태>` 또는 `warning: not reachable from the primary` 를 남긴다. 경고가 나와도 컨테이너는 내려가지 않는다. 경고면 `MONGO_MEMBER_ADDR` · `MONGO_REPLSET` 과, 첫 멤버의 `MONGO_RS_MEMBERS` 주소가 이 호스트에서 닿는지 (`STARTUP` 에 머묾) 를 확인한다.

## Exporter

이미지는 모두 버전 고정이고 이 저장소에서 빌드하지 않는다 (실행 정의만). 비밀번호는 환경변수로만 넘기고 인자 · 연결 문자열에는 쓰지 않는다. node · postgres · pgbouncer exporter 는 busybox `wget` 으로 healthcheck 를 두고, 셸이 없는 redis · mongodb · nginx exporter 는 두지 않는다. 모든 exporter 는 `read_only` · `cap_drop: [ALL]` · `no-new-privileges` 로 뜬다.

**exporter 포트는 모니터링 EC2 보안 그룹에서만 허용한다.** 운영 조각은 host network 라 publish 와 상관없이 호스트 포트가 열린다.

| exporter | 이미지 | 포트 | 대상 · 접속 | 계정 (최소 권한) |
|---|---|---|---|---|
| node | `prom/node-exporter:v1.13.1` | 9100 | 호스트. `network_mode: host`, `pid: host`, `/:/host:ro,rslave`, `--path.rootfs=/host` (`node-exporter/compose.yaml`) | 없음 |
| cadvisor | `gcr.io/cadvisor/cadvisor:v0.55.1` | 9101 | 호스트의 컨테이너별 CPU · 메모리. 운영 실행 정의는 인프라 저장소, 대상 파일은 `cadvisor.yml` (라벨은 node 와 같다), 대시보드는 `grafana/dashboards/containers.json` | 없음 |
| postgres | `quay.io/prometheuscommunity/postgres-exporter:v0.21.1` | 9187 | `DATA_SOURCE_URI` · `DATA_SOURCE_USER` · `DATA_SOURCE_PASS` | `MONITOR_DB_USER`: LOGIN + `pg_monitor` (primary 첫 기동 때 생성, replica 는 복제로 따라옴) |
| pgbouncer | `quay.io/prometheuscommunity/pgbouncer-exporter:v0.12.1` | 9127 | `PGBOUNCER_EXPORTER_CONNECTION_STRING` (비밀번호 없음) + `PGPASSWORD` (가상 DB `pgbouncer`) | `PGBOUNCER_STATS_USER`: `stats_users` |
| redis | `oliver006/redis_exporter:v1.99.0` | 9121 | `REDIS_ADDR` · `REDIS_PASSWORD` | Redis 비밀번호 |
| mongodb | `percona/mongodb_exporter:0.55.0` | 9216 | `MONGODB_URI` (호스트만) + `MONGODB_USER` · `MONGODB_PASSWORD` | `MONGO_MONITOR_USER`: `clusterMonitor` + `read` on `local` (`rs-init.sh` 가 멱등하게 생성 · 비밀번호 갱신) |
| nginx | `nginx/nginx-prometheus-exporter:1.5.4` | 9113 | `--nginx.scrape-uri=http://<nginx>:8081/nginx_status` | 없음 (사설 대역만 허용) |

- 운영 실행 정의: `node-exporter/compose.yaml`, `exporters/{postgres,pgbouncer,redis,mongodb,nginx}/compose.yaml`. 모두 `network_mode: host` + `127.0.0.1` 대상이다 — 대상 컨테이너가 호스트에 publish 한 포트를 loopback 으로 읽어 docker 브리지에 의존하지 않기 때문이다. 필요한 환경변수는 각 파일 머리말에 있다. 로컬용은 `compose.yaml` 의 `*-exporter` 서비스.
- PgBouncer stats 계정은 앱 계정과 이름이 달라야 한다 (기동 거부).
- 로컬 compose 의 node exporter 는 포트 충돌 · CI 차이를 피해 일반 네트워크로 뜬다. 네트워크 지표가 호스트 것이 아니다.
- cloudwatch_exporter 는 범위 밖이다.

### 호스트별로 같이 띄우는 것

| EC2 | 컨테이너 |
|---|---|
| PG primary | postgres (`PG_ROLE=primary`) + postgres-exporter + node-exporter |
| PG replica | postgres (`PG_ROLE=replica`) + postgres-exporter (primary 와 같은 `MONITOR_DB_*`) + node-exporter |
| PgBouncer | pgbouncer + pgbouncer-exporter + node-exporter |
| Nginx | nginx (`8081` 을 호스트에 publish) + nginx-exporter + node-exporter |
| Redis | redis + redis-exporter + node-exporter |
| MongoDB 각 멤버 | mongo + mongodb-exporter + node-exporter |
| NAT · Bastion · 모니터링 · AIOps Agent | node-exporter 만 |

## 로그 전달기 (Fluentd)

`fluentd/` 는 WAS 태스크의 FireLens 사이드카다. 컨테이너 로그를 받아 Nginx 27017 을 거쳐 MongoDB `<DB>.app_logs` 에 넣는다. 베이스 `fluent/fluentd:v1.19.4-debian-2.4`, 플러그인 `fluent-plugin-mongo` 1.6.3. 로컬 compose · 스모크에는 없다.

- 필수 환경변수: `MONGO_LOG_HOST` · `MONGO_LOG_PORT` (Nginx 주소), `MONGO_LOG_DB` (`MONGO_CORE_DB` 와 같은 값), `MONGO_LOG_USER` · `MONGO_LOG_PASSWORD` (적재 계정, 특수문자를 인코딩하지 않는다). 하나라도 없으면 기동에 실패한다.
- 태스크 정의: `"firelensConfiguration": {"type": "fluentd", "options": {"config-file-type": "file", "config-file-value": "/fluentd/etc/extra.conf"}}`, WAS 컨테이너는 `"logDriver": "awsfirelens"` (옵션 없음). FireLens 가 `/fluentd/etc/fluent.conf` 를 자기 설정 (unix 소켓 `/var/run/fluent.sock` · TCP 24224 입력, `ecs_task_arn` 등) 으로 덮고 `extra.conf` 를 include 한다 ([AWS 문서](https://docs.aws.amazon.com/AmazonECS/latest/developerguide/firelens-taskdef.html), [생성 코드](https://github.com/aws/amazon-ecs-agent/blob/master/agent/taskresource/firelens/firelensconfig_unix.go)). 이미지의 `fluent.conf` 는 같은 입력을 여는 단독 실행용이다. 실제 ECS 에서는 미확인.
- 저장 형태: `timestamp` (Date, 로그의 `@timestamp`), `level`, `message` (예외면 뒤에 ` | <근본 원인>`, 500자까지), `logger`, `thread`, `stack_trace` (있을 때만), `task` (ECS 태스크 ID). JSON 이 아닌 줄은 `level` 이 `UNKNOWN`, `timestamp` 가 수신 시각이고 `logger` · `thread` 는 null 이다.
- 버퍼는 메모리 64 MiB 까지이고 넘치면 오래된 것부터 버린다. MongoDB 가 꺼져 있어도 기동하고 계속 재시도한다. 태스크가 내려갈 때 MongoDB 에 닿지 못하면 버퍼는 사라진다.
- Docker 는 16 KiB 를 넘는 줄을 나눠 보낸다. 나뉜 조각은 합치지 않으므로 JSON 이 깨져 각각 `UNKNOWN` 으로 저장된다.
- 유휴 메모리: 약 87 MiB (`docker stats`).

## 모니터링

모니터링 EC2 에서 도는 세 이미지. 공식 이미지를 버전 고정으로 감싸 설정만 구워 넣는다 (운영 호스트 IP · 비밀은 이미지에 없다). 컨테이너는 `read_only` · `cap_drop: [ALL]` · `no-new-privileges` 이고 entrypoint 가 PID 1 (`exec`) 이다.

| 폴더 | 베이스 | 포트 | 필수 환경변수 | 선택 환경변수 |
|---|---|---|---|---|
| `prometheus/` | `prom/prometheus:v3.17.0` | 9090 | | `ALERTMANAGER_ADDR` (기본 `alertmanager:9093`), `PROMETHEUS_RETENTION_TIME` (15d), `PROMETHEUS_RETENTION_SIZE` (8GB) |
| `alertmanager/` | `prom/alertmanager:v0.35.1` | 9093 | `AIOPS_WEBHOOK_URL`, `AIOPS_WEBHOOK_TOKEN` | |
| `grafana/` | `grafana/grafana:13.4.0` | 3000 | `GF_SECURITY_ADMIN_PASSWORD` (비우거나 `admin` 이면 기동 실패) | `PROMETHEUS_URL` (기본 `http://prometheus:9090`) |

- 15초 수집 · 평가. 보존은 시간 · 크기 중 먼저 닿는 쪽 (데이터는 `/prometheus` 볼륨). entrypoint 가 설정을 렌더하고 `promtool check config` (Alertmanager 는 `amtool check-config`) 를 통과해야 `exec` 한다. env 값은 호스트명 · 포트 형식만 허용하고 아니면 종료한다.
- **대상 파일**: job 별 `file_sd` 파일을 `/etc/prometheus/targets/` 에 마운트한다 — `was.yml` · `node.yml` · `postgres.yml` · `pgbouncer.yml` · `redis.yml` · `mongodb.yml` · `nginx.yml` (없으면 그 job 은 대상 0개). 형식과 로컬 예시는 `prometheus/targets/local/`:
  ```yaml
  - targets: ["10.0.2.10:8081"]                 # was.yml. /actuator/prometheus 를 수집한다
    labels: {target: "ecs:was-api"}
  - targets: ["10.0.1.10:9187"]
    labels: {target: "postgres:main"}          # postgres:main · pgbouncer:main · redis:main · nginx:db-proxy · mongodb:main
  - targets: ["10.0.1.10:9100"]                 # node 는 역할 라벨 role 도 둔다
    labels: {target: "node:postgres", role: postgres}
  ```
  `role` 허용 값은 `postgres` · `pgbouncer` · `redis` · `mongodb` · `nginx` (규칙은 `postgres` · `redis` · `mongodb` · `nginx` 만 읽는다. 호스트가 둘 이상의 역할이면 가장 중요한 하나). `target` 은 알림 규칙 · Alertmanager `group_by` 가 쓴다. postgres primary · replica 는 같은 `postgres:main` 이고 `instance` 로 구분한다.
- **대상 파일 갱신**: 같은 디렉터리에서 임시 파일에 쓴 뒤 rename 해 교체하고, 컨테이너에는 파일이 아니라 디렉터리를 마운트한다 (파일 마운트는 교체한 새 파일이 보이지 않는다). 파일은 컨테이너 사용자 (uid 65534) 가 읽을 수 있어야 한다. `mktemp` 는 0600 이므로 rename 전에 0644 로 바꾼다. 실행 중에 깨진 파일이 들어오면 직전 대상을 유지하지만, 깨진 파일이 있는 채로 재시작하면 설정 검사가 실패해 기동하지 않는다.
- **WAS**: 다른 job 과 같은 파일 방식이다. 로컬 compose 에는 WAS 가 없어 `was.yml` 을 두지 않는다 (WAS 지표 규칙은 발화하지 않고, `TargetsAbsent` 만 5분 뒤 발화한다).
- **알림 규칙** `prometheus/rules/candidates.yml`: 명세 1-8 감지 표의 후보 감지 규칙 (정책 기본값보다 낮은 값 · 짧은 `for`, 파일 머리말에 기준). 모든 규칙에 `target` · `severity` 가 있고 Redis 메모리 (`RedisMemoryHigh`) · Nginx · `TargetDown` · `TargetsAbsent` 는 `notify_only="true"` 다. Redis · MongoDB 의 노드 추가 판단은 호스트 CPU 알림 (`RedisHostCpuHigh` · `MongodbHostCpuHigh`) 이 맡는다. 축소 후보 4종 (`WasScaleInCandidate` · `PostgresScaleInCandidate` · `RedisScaleInCandidate` · `MongodbScaleInCandidate`) 은 `scale_in="true"` 라벨을 달고, 줄일 것이 있을 때 (WAS 태스크 · 데이터 노드 2개 이상) 만 발화한다. 대상 파일이 비어 있거나 없으면 `up` 시리즈가 없어 `TargetDown` 이 나가지 않으므로 job 별 `TargetsAbsent` (`absent(up{job=...})`, 5m) 가 대신 알린다. 태스크당 요청률 규칙은 처리량 미확정이라 없다. 단위 테스트: `promtool test rules` (아래).
- **Alertmanager**: 수신자는 AIOps Agent 웹훅 (`POST /internal/v1/alerts`, `Authorization: Bearer`). 기본은 `aiops-agent`, `notify_only="true"` 는 같은 URL · 토큰의 `aiops-agent-notify` (재알림 12h). `send_resolved: true`. URL · 토큰은 entrypoint 가 tmpfs (`/run/alertmanager`, 0600) 에 쓰고 env 에서 지운 뒤 `url_file` · `credentials_file` 로 참조한다 — 이미지 · 프로세스 인자 · 로그에 남지 않는다 (컨테이너 정의의 env 는 compose 가 전달한 그대로 남는다). 토큰이 없으면 기동 실패.
- **Grafana**: 익명 접근 · 회원가입 끔. 관리자 비밀번호는 `GF_SECURITY_ADMIN_PASSWORD` 또는 파일 `GF_SECURITY_ADMIN_PASSWORD__FILE` 중 하나 (필수, 값이 `admin` 이면 기동 실패). **env 를 바꿔도 기존 볼륨 (`grafana.db`) 의 비밀번호는 바뀌지 않는다** — 교체는 `docker compose exec grafana grafana cli admin reset-admin-password '<새 비밀번호>'` 후 env 도 같은 값으로 맞춘다. Prometheus 데이터소스 (uid `prometheus`) 와 대시보드 1개 (`grafana/dashboards/overview.json`: job up, PG 커넥션 비율, PgBouncer `cl_waiting`, Redis 메모리, node CPU, WAS p95 · 5xx) 를 provisioning 한다. 첫 기동은 SQLite 마이그레이션으로 느린 디스크에서 수 분 걸린다.
- **운영 조각** `monitoring/compose.yaml`: `docker compose -f monitoring/compose.yaml up -d --build`. 대상 파일 디렉터리는 `MONITORING_TARGETS_DIR` (기본 `/etc/monitoring/targets`). 세 서비스가 compose 네트워크에서 이름으로 서로를 찾는다. Alertmanager · Grafana 는 호스트에 `127.0.0.1` 로만 publish 한다 (Grafana 는 SSM 포트 포워딩 등으로 접속). Prometheus 9090 은 AIOps Agent 가 PromQL 로 조회하므로 `PROMETHEUS_BIND_ADDR` (기본 `0.0.0.0`) 로 publish 한다 — **Prometheus 자체는 인증이 없으니 9090 은 보안 그룹으로 AIOps Agent EC2 (와 필요 시 Bastion) 에서만 허용한다.** 필수 env (`GF_SECURITY_ADMIN_PASSWORD` · `AIOPS_WEBHOOK_URL` · `AIOPS_WEBHOOK_TOKEN`) 는 `${NAME:?}` 라 비어 있으면 config 단계에서 실패하고, 값은 실행하는 셸 · env 파일에서 받는다. 대상 디렉터리가 없으면 (빈 디렉터리를 만들지 않고) 기동이 실패한다. 세 서비스 모두 루트 compose 와 같은 healthcheck 가 있다.
- **보안 그룹**: exporter 포트 (9100 · 9187 · 9127 · 9121 · 9216 · 9113) 는 모니터링 EC2 에서만, Agent 웹훅 포트는 모니터링 EC2 에서 온 요청만 허용한다. Agent 는 ALB 에 노출하지 않는다.
- 규칙 검증 (이미지 없이): `docker run --rm -v "$PWD/prometheus/rules:/rules:ro" -w /rules --entrypoint promtool prom/prometheus:v3.17.0 test rules candidates_test.yml` (`check rules candidates.yml` 도 같은 방식).

## NAT 인스턴스 (Terraform user_data 인계 요구사항)

NAT Gateway 대신 EC2 한 대에서 Private subnet 의 아웃바운드를 MASQUERADE 한다 (관리형 NAT Gateway 로 바꾸지 않는다). 이 저장소는 NAT 이미지를 만들지 않는다 — NAT 동작은 이 저장소 밖의 Terraform 이 NAT EC2 의 user_data 로 구성한다. 예전 `dockersource/nat` ECR 리포는 더 이상 갱신되지 않는다 (리포 삭제는 Terraform 쪽). 운영에서 받지 않는다. 아래는 user_data 가 보장해야 하는 요구사항이다.

- Terraform 리소스 몫: EC2 소스/대상 확인 해제, Private 라우팅 테이블의 `0.0.0.0/0` -> 이 인스턴스, 자동 복구 (ASG · 재시작).
- `net.ipv4.ip_forward=1` 을 영속 설정한다 (`/etc/sysctl.d/`).
- Private 서브넷 CIDR 만 MASQUERADE 한다 (`nat` 테이블 POSTROUTING, 출구 인터페이스는 기본 경로의 인터페이스). ENI 가 여럿이면 출구 인터페이스를 명시 지정하고, 없는 인터페이스면 실패한다.
- FORWARD 정책이 DROP 일 때 (Docker 가 있으면 보통 그렇다) 그 CIDR 의 나가는 트래픽과 `ESTABLISHED,RELATED` 응답이 통과하도록 허용한다.
- CIDR 은 IPv4 형식, 접두사 8 이상이다 (`0.0.0.0/0` 같은 넓은 값 금지) — Terraform variable validation 등으로 막는다.
- 멱등 · 재적용: cloud-init user_data 는 첫 부팅에만 돈다. 그래서 user_data 는 스크립트 · systemd oneshot 서비스 · timer 를 깔고 `systemctl enable --now` 만 한다. 재부팅 · 자동 복구 뒤에는 서비스가, 외부 요인으로 규칙이 지워지면 timer 가 (멱등이라 중복 없이) 다시 채운다.
- Fail-Static: 서비스를 중지해도 규칙을 지우지 않는다 (`ExecStop` 없음. 열린 연결 유지). `iptables-services` 의 save/restore 는 쓰지 않는다 (stop 시 flush 로 위반되고, restore 가 Docker 체인을 덮을 수 있다).
- 전제 (`DOCKER-USER` · 기본 경로 · `ip_forward=1`) 가 깨지면 실패하고 성공으로 보이지 않는다 (`FORWARD` 로 몰래 대체하지 않는다). 유닛 실패는 감시 대상이다.
- CIDR · 스크립트 변경은 인스턴스 교체로 반영한다 (예: `user_data_replace_on_change = true` 또는 ASG 인스턴스 교체). 실행 중인 인스턴스에서 스크립트를 고치지 않는다 — 예시는 규칙을 더하기만 한다. 수동 제거: `iptables -t nat -D POSTROUTING -s <CIDR> -o <IF> -j MASQUERADE`, `DOCKER-USER` 의 두 규칙도 같은 식으로 `-D`.
- NAT EC2 에 Docker 가 있으면 (node-exporter 를 띄우므로 보통 있다) Docker 가 `FORWARD` 기본 정책을 DROP 으로 바꿀 수 있다. 허용은 `DOCKER-USER` 에 두고, 이 체인은 Docker 기동 뒤에 생기므로 `After=docker.service`. iptables 백엔드 (nft · legacy) 도 Docker 와 같아야 한다.

참고용 최소 예시 (예시. AL2023 · iptables-nft 기준, CIDR 은 예. 스크립트와 서비스 · timer 를 systemd 가 도는 격리 컨테이너 (가짜 docker.service) 에서 확인했다. 실제 EC2 · cloud-init · Docker 데몬에서는 확인 안 함):

`/usr/local/sbin/nat-apply.sh` (실행 권한):

```sh
#!/bin/bash
# 멱등: 몇 번 돌려도 규칙이 중복되지 않는다. 전제가 깨지면 실패한다 (FORWARD 로 몰래 대체하지 않음).
set -eu
CIDRS="10.0.10.0/24 10.0.11.0/24"
IF=${NAT_OUT_IFACE:-$(ip route show default | awk '{print $5; exit}')}
ip link show "${IF:?no default route}" >/dev/null
[ "$(sysctl -n net.ipv4.ip_forward)" = 1 ] || { echo "ip_forward != 1" >&2; exit 1; }
iptables -n -L DOCKER-USER >/dev/null || { echo "DOCKER-USER chain missing" >&2; exit 1; }
ensure() { t=$1; shift; iptables -t "$t" -C "$@" 2>/dev/null || iptables -t "$t" -I "$@"; }
for CIDR in $CIDRS; do
  ensure nat POSTROUTING -s "$CIDR" -o "$IF" -j MASQUERADE
  ensure filter DOCKER-USER -s "$CIDR" -o "$IF" -j ACCEPT
  ensure filter DOCKER-USER -i "$IF" -d "$CIDR" -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
done
```

`/etc/systemd/system/nat-apply.service` 와 `nat-apply.timer`:

```ini
# nat-apply.service
[Unit]
After=docker.service network-online.target
Wants=network-online.target
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/nat-apply.sh
# ENI 가 여럿이면: Environment=NAT_OUT_IFACE=ens6
# ExecStop 없음 — 규칙을 지우는 단계가 없다 (Fail-Static). RemainAfterExit 는 쓰지 않는다: active 로 남으면 timer 의 재실행이 무시된다
[Install]
WantedBy=multi-user.target

# nat-apply.timer
[Timer]
OnBootSec=1min
OnUnitActiveSec=30s
AccuracySec=1s
[Install]
WantedBy=timers.target
```

user_data (Docker 설치 · 기동 뒤에): `echo 'net.ipv4.ip_forward=1' > /etc/sysctl.d/90-nat.conf && sysctl --system`, 위 파일들을 쓴 뒤 `systemctl daemon-reload && systemctl enable --now nat-apply.service nat-apply.timer`.

## 로컬 실행 · 스모크

```sh
cp .env.example .env                                  # 자리표시 값을 바꾼다
mkdir -p secrets && openssl rand -base64 756 > secrets/mongo-keyfile
docker compose up -d --build --wait
docker compose run --build --rm mongo-init                    # replica set 초기화 (이미 됐으면 계정만 맞춘다)
scripts/smoke.sh                                      # 실패하면 0 이 아닌 종료 코드
docker compose down -v                                # 정리
```

스모크는 Nginx 경유 PgBouncer · PG 직결 `SELECT 1`, 읽기 포트 5433 (복제본 `pg_is_in_recovery()` = `t` · 복제본 정지 때 `f` · 복제본 주소 없는 nginx 는 PgBouncer), Redis `PING` · `maxmemory-policy`, primary 의 streaming replica 1개, Mongo `rs.status().ok` 와 모든 exporter 의 `*_up 1`, exporter 계정 권한 (PG `rolsuper` = false · `pg_monitor` 멤버, Mongo 역할 = `clusterMonitor@admin` + `read@local`), Mongo 코어 계정의 역할 (`readWrite@<DB>`) 과 쓰기 범위 (자기 DB 만), Mongo 적재 계정 (Nginx 27017 경유 삽입 · 조회 / 삭제 / 다른 컬렉션 거부) 과 `app_logs` 의 상한 · 인덱스 · `rs-init.sh` 재실행, `MONGODB_UPSTREAM` 이 없거나 MongoDB 가 꺼졌을 때의 Nginx 기동, Mongo 2번째 멤버의 비투표 합류 · 정지 때 이탈 · 재합류, 모니터링 (Prometheus file_sd 대상 7개 전부 `up`, `candidates` 규칙 그룹 로드, Alertmanager 연결, Grafana 데이터소스 헬스) 을 검사한다. 로컬 웹훅 수신 서버는 두지 않아 Alertmanager → Agent 전달은 검사하지 않는다. Grafana 첫 기동은 수 분 걸린다. `app_logs` 상한을 잠시 1 MiB 로 줄여 채우므로 **로컬에 쌓인 앱 로그는 지워진다.**

호스트 포트 (`127.0.0.1`): Prometheus 9090 · Alertmanager 9093 · Grafana 3000 (`HOST_*_PORT` 로 바꾼다).

## 운영 메모

- replica 의 `postgresql.auto.conf` (`pg_basebackup -R` 가 만든다) 에 복제 비밀번호가 평문으로 남는다. 볼륨 안에만 있고 이미지에는 없다. 회전: primary 에서 `ALTER ROLE ... PASSWORD` → replica 의 `primary_conninfo` 를 새 값으로 고치고 재시작 (또는 볼륨을 비우고 basebackup 을 다시 받는다).
- EBS 를 `PGDATA` 에 바로 마운트하면 `lost+found` 때문에 initdb 가 실패한다. 마운트 지점 아래 하위 디렉터리를 `PGDATA` 로 쓴다.
- PgBouncer admin 콘솔과 `default_pool_size` 조정 경로는 후속 (L1 워치독) 이다. 지금은 열지 않는다. `stats_users` (exporter 계정) 만 `SHOW` 를 읽을 수 있다.

- PG 모니터 계정은 initdb 때만 만들어진다 (`init-primary.sh`). 기존 볼륨이거나 비밀번호를 바꿀 때는 primary 에서 수동으로 한다 (replica 는 복제로 따라간다). 비밀번호는 `\getenv` 로 환경변수에서 읽는다:
  ```sh
  docker exec -i -e MONITOR_DB_USER -e MONITOR_DB_PASSWORD <primary> psql -U "$POSTGRES_USER" -d postgres <<'SQL'
  \getenv u MONITOR_DB_USER
  \getenv p MONITOR_DB_PASSWORD
  CREATE ROLE :"u" WITH LOGIN PASSWORD :'p';   -- 이미 있으면 ALTER ROLE :"u" WITH PASSWORD :'p';
  GRANT pg_monitor TO :"u";
  SQL
  ```
- MongoDB 다중 멤버: 2번째 멤버는 위 `MONGO_PRIMARY_ADDR` 로 붙인다. `MONGO_RS_MEMBERS` 에는 첫 멤버만, 2번째 호스트에서도 닿는 주소로 적는다. `MONGO_INITDB_ROOT_*` 는 **첫 멤버에만** 주고 나머지 멤버는 빈 데이터로 replSet 에 합류시킨다 (keyFile 은 모두 같은 것). 공식 entrypoint 가 첫 기동 때 `--replSet` 없이 root 를 만들기 때문에, 멤버마다 따로 초기화하면 `rs.initiate` 가 "has data already" 로 거부된다. `rs-init.sh` 는 첫 멤버에서 `rs.initiate` 를 하고 선출된 primary 에 접속해 모니터 계정을 만든다 (failover 뒤 재실행해도 된다). 같은 이름의 기존 계정의 역할이 `clusterMonitor@admin` + `read@local` 이 아니거나 root 와 이름이 같으면 실패한다.

## ECR 배포 (CD)

`.github/workflows/cd-ecr.yml`은 `main` 푸시 전후의 Git 트리를 비교해 변경된 이미지 디렉터리만 `./<이미지>` 컨텍스트로 빌드하고 Amazon ECR에 게시한다. 예를 들어 `redis/`만 바뀌면 `tripadvisor/redis`만 갱신된다. 이미지 디렉터리 변경이 없는 푸시는 감지만 실행한다. 이미지별 잡은 직렬화되며 한 이미지가 실패해도 다른 이미지의 잡은 계속 실행된다.

- **secret 3개** (저장소 Settings › Secrets): `AWS_ACCESS_KEY_ID` · `AWS_SECRET_ACCESS_KEY` · `AWS_REGION`. 하나라도 비면 첫 단계에서 `::error::` 로 실패한다.
- **리포 이름**은 `tripadvisor/<이미지>`다. 아래 9개 프라이빗 ECR 리포를 배포 전에 `AWS_REGION` 리전에 준비한다. 이미지 URI는 `<계정>.dkr.ecr.<리전>.amazonaws.com/tripadvisor/<이미지>:<태그>`이며 커밋 SHA와 `latest`를 게시한다.
  - `tripadvisor/alertmanager`
  - `tripadvisor/fluentd`
  - `tripadvisor/grafana`
  - `tripadvisor/mongodb`
  - `tripadvisor/nginx`
  - `tripadvisor/pgbouncer`
  - `tripadvisor/postgres`
  - `tripadvisor/prometheus`
  - `tripadvisor/redis`
- **리포 태그 불변성은 MUTABLE** 이어야 한다. `latest` 를 매번 덮어쓰기 때문이다.
- **IAM 최소 권한** (`sts:GetCallerIdentity` 는 권한이 필요 없다):
  - `ecr:GetAuthorizationToken` — 리소스 `*`
  - `ecr:BatchCheckLayerAvailability` · `ecr:InitiateLayerUpload` · `ecr:UploadLayerPart` · `ecr:CompleteLayerUpload` · `ecr:PutImage` · `ecr:BatchGetImage` — 위 9개 리포의 ARN 각각에 부여한다. ARN 형식은 `arn:aws:ecr:<region>:<account>:repository/tripadvisor/<이미지>`다.
- **main에서만 실행한다.** 수동 실행은 **Actions → CD ECR → Run workflow**에서 `main`을 선택하고 게시할 이미지의 체크박스를 켠다. 선택한 이미지는 변경 여부와 관계없이 현재 `main`에서 빌드한다. 모든 체크박스의 기본값은 꺼짐이며 선택 없이 실행하면 안내만 표시한다. 최초 게시에는 9개를 모두 선택할 수 있다. 실패한 푸시의 게시 잡은 GitHub Actions에서 다시 실행할 수 있다.
- **`latest`는 게시한 이미지 디렉터리가 현재 main의 같은 디렉터리와 일치할 때 갱신한다.** 다른 디렉터리만 바뀐 후속 푸시는 갱신을 막지 않는다. 연속 푸시로 중간 대기 실행이 취소되면 일부 SHA 태그는 생기지 않을 수 있다.
- 어떤 커밋의 run 이 실패하거나 (`[skip ci]` 등으로) 생기지 않으면 `latest` 는 그 전 커밋에 머문다. 실패한 run 을 재실행하거나 다음 머지로 갱신된다.
- 이미지는 러너 아키텍처 (linux/amd64) 로 빌드된다.
- 레지스트리 주소의 계정 ID 가 공개 저장소의 Actions 로그에 보인다. AWS 는 계정 ID 를 비밀로 보지 않는다.
- **이미지를 추가할 때** 워크플로의 matrix `image` 목록과 Terraform 의 ECR 리포를 같이 늘린다.

## 비밀값

비밀번호 · keyFile 은 이미지에 굽지 않고 실행 시 환경변수 · 마운트 파일로 주입한다. `.env` · `secrets/` 는 커밋하지 않는다 (`.gitignore`).
