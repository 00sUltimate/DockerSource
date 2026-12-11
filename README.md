# DockerSource

Endless Trip 데이터 계층 (PostgreSQL · PgBouncer · Redis · MongoDB · Nginx stream) 컨테이너 이미지, exporter 실행 정의, 로컬 검증 도구.
각 EC2 는 여기서 만든 이미지를 받아 실행한다. **EC2 를 만드는 Terraform 은 이 저장소 범위가 아니다.**

## 구성요소

| 폴더 | 베이스 | 포트 | 필수 환경변수 | 선택 환경변수 |
|---|---|---|---|---|
| `postgres/` | `postgres:16.16-alpine` | 5432 | `PG_ROLE` (`primary` \| `replica`), `POSTGRES_PASSWORD`, `REPLICATION_PASSWORD`, `APP_DB_USER`, `APP_DB_PASSWORD`, `MONITOR_DB_USER`, `MONITOR_DB_PASSWORD`; replica 는 `PRIMARY_HOST` 추가 | `REPLICATION_USER` (기본 `replicator`), `PG_HBA_REPLICATION_CIDRS` (기본 사설 대역 3개), `PRIMARY_PORT` |
| `pgbouncer/` | `alpine:3.25` + `apk add pgbouncer` (1.26.1) | 6432 | `PGBOUNCER_DB_HOST`, `PGBOUNCER_DB_NAME`, `PGBOUNCER_DB_USER`, `PGBOUNCER_DB_PASSWORD`, `PGBOUNCER_STATS_USER`, `PGBOUNCER_STATS_PASSWORD` | `PGBOUNCER_DB_PORT` |
| `redis/` | `redis:7.4-alpine` | 6379 | `REDIS_PASSWORD` (비우면 기동 실패. 무인증은 `REDIS_AUTH_DISABLED=true` 일 때만) | `REDIS_MAXMEMORY` (기본 256mb) |
| `mongodb/` | `mongo:7.0` | 27017 | `MONGO_REPLSET`, keyFile (`/run/secrets/mongo-keyfile` 에 마운트), `MONGO_INITDB_ROOT_USERNAME` / `PASSWORD` (`rs-init.sh` 는 `MONGO_MONITOR_USER` / `PASSWORD` 도 필요) | `MONGO_KEYFILE_SRC` |
| `nginx/` | `nginx:1.28-alpine` | 6432 (PgBouncer) · 5432 (PG 직결) · 6379 (Redis) · 8081 (`/nginx_status`, 사설 대역만) | `PGBOUNCER_UPSTREAM`, `POSTGRES_UPSTREAM`, `REDIS_UPSTREAM` (`host:port`) | |

- PostgreSQL: `max_connections=100`, `wal_level=replica`, scram-sha-256. replica 는 데이터 디렉터리가 비어 있으면 `pg_basebackup -R` 로 받아 스트리밍 복제로 기동한다. WAL 아카이브는 후속 이슈.
- PgBouncer: `transaction` 풀, `max_client_conn=200`, `default_pool_size=40`, `reserve_pool_size=5`, `max_prepared_statements=0` (PgJDBC `prepareThreshold=0` 전제).
- 앱 계정: primary 첫 기동 시 `APP_DB_USER` 를 비-superuser 로 만들고 `POSTGRES_DB` 의 소유자로 둔다 (Flyway 가 테이블 생성 가능). PgBouncer 도 이 계정으로 접속한다. `POSTGRES_USER` 는 관리용이다.
- 역할 강제: replica 볼륨에 `standby.signal` 이 없거나 primary 볼륨에 있으면 기동을 거부한다. 이때는 디렉터리를 비우고 다시 시작한다.
- Nginx `proxy_timeout`: PgBouncer · Redis 1시간, PG 직결 6시간 (Flyway · Batch 장시간 쿼리).
- Redis: 영속화 없음, `noeviction`.
- MongoDB: `mongodb/rs-init.sh` 가 `MONGO_RS_MEMBERS` (쉼표 구분 `host:port`) 로 `rs.initiate` 를 한 번만 실행한다. 이미 초기화됐으면 아무것도 하지 않는다.

## Exporter

이미지는 모두 버전 고정이고 이 저장소에서 빌드하지 않는다 (실행 정의만). 비밀번호는 환경변수로만 넘기고 인자 · 연결 문자열에는 쓰지 않는다. node · postgres · pgbouncer exporter 는 busybox `wget` 으로 healthcheck 를 두고, 셸이 없는 redis · mongodb · nginx exporter 는 두지 않는다. 모든 exporter 는 `read_only` · `cap_drop: [ALL]` · `no-new-privileges` 로 뜬다.

**exporter 포트는 모니터링 EC2 보안 그룹에서만 허용한다.** 운영 조각은 host network 라 publish 와 상관없이 호스트 포트가 열린다.

| exporter | 이미지 | 포트 | 대상 · 접속 | 계정 (최소 권한) |
|---|---|---|---|---|
| node | `prom/node-exporter:v1.13.1` | 9100 | 호스트. `network_mode: host`, `pid: host`, `/:/host:ro,rslave`, `--path.rootfs=/host` (`node-exporter/compose.yaml`) | 없음 |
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

## 로컬 실행 · 스모크

```sh
cp .env.example .env                                  # 자리표시 값을 바꾼다
mkdir -p secrets && openssl rand -base64 756 > secrets/mongo-keyfile
docker compose up -d --build --wait
docker compose run --build --rm mongo-init                    # replica set 초기화 (이미 됐으면 아무것도 안 함)
scripts/smoke.sh                                      # 실패하면 0 이 아닌 종료 코드
docker compose down -v                                # 정리
```

스모크는 Nginx 경유 PgBouncer · PG 직결 `SELECT 1`, Redis `PING` · `maxmemory-policy`, primary 의 streaming replica 1개, Mongo `rs.status().ok` 와 모든 exporter 의 `*_up 1`, exporter 계정 권한 (PG `rolsuper` = false · `pg_monitor` 멤버, Mongo 역할 = `clusterMonitor@admin` + `read@local`) 을 검사한다.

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
- MongoDB 다중 멤버: `MONGO_INITDB_ROOT_*` 는 **첫 멤버에만** 주고 나머지 멤버는 빈 데이터로 replSet 에 합류시킨다 (keyFile 은 모두 같은 것). 공식 entrypoint 가 첫 기동 때 `--replSet` 없이 root 를 만들기 때문에, 멤버마다 따로 초기화하면 `rs.initiate` 가 "has data already" 로 거부된다. `rs-init.sh` 는 첫 멤버에서 `rs.initiate` 를 하고 선출된 primary 에 접속해 모니터 계정을 만든다 (failover 뒤 재실행해도 된다). 같은 이름의 기존 계정의 역할이 `clusterMonitor@admin` + `read@local` 이 아니거나 root 와 이름이 같으면 실패한다.

## 비밀값

비밀번호 · keyFile 은 이미지에 굽지 않고 실행 시 환경변수 · 마운트 파일로 주입한다. `.env` · `secrets/` 는 커밋하지 않는다 (`.gitignore`).
