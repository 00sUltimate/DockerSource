# DockerSource

Endless Trip 데이터 계층 (PostgreSQL · PgBouncer · Redis · MongoDB · Nginx stream) 컨테이너 이미지와 로컬 검증 도구.
각 EC2 는 여기서 만든 이미지를 받아 실행한다. **EC2 를 만드는 Terraform 은 이 저장소 범위가 아니다.**

## 구성요소

| 폴더 | 베이스 | 포트 | 필수 환경변수 | 선택 환경변수 |
|---|---|---|---|---|
| `postgres/` | `postgres:16.16-alpine` | 5432 | `PG_ROLE` (`primary` \| `replica`), `POSTGRES_PASSWORD`, `REPLICATION_PASSWORD`, `APP_DB_USER`, `APP_DB_PASSWORD`; replica 는 `PRIMARY_HOST` 추가 | `REPLICATION_USER` (기본 `replicator`), `PG_HBA_REPLICATION_CIDRS` (기본 사설 대역 3개), `PRIMARY_PORT` |
| `pgbouncer/` | `alpine:3.25` + `apk add pgbouncer` (1.26.1) | 6432 | `PGBOUNCER_DB_HOST`, `PGBOUNCER_DB_NAME`, `PGBOUNCER_DB_USER`, `PGBOUNCER_DB_PASSWORD` | `PGBOUNCER_DB_PORT` |
| `redis/` | `redis:7.4-alpine` | 6379 | `REDIS_PASSWORD` (비우면 기동 실패. 무인증은 `REDIS_AUTH_DISABLED=true` 일 때만) | `REDIS_MAXMEMORY` (기본 256mb) |
| `mongodb/` | `mongo:7.0` | 27017 | `MONGO_REPLSET`, keyFile (`/run/secrets/mongo-keyfile` 에 마운트), `MONGO_INITDB_ROOT_USERNAME` / `PASSWORD` | `MONGO_KEYFILE_SRC` |
| `nginx/` | `nginx:1.28-alpine` | 6432 (PgBouncer) · 5432 (PG 직결) · 6379 (Redis) · 8081 (`/nginx_status`, 사설 대역만) | `PGBOUNCER_UPSTREAM`, `POSTGRES_UPSTREAM`, `REDIS_UPSTREAM` (`host:port`) | |

- PostgreSQL: `max_connections=100`, `wal_level=replica`, scram-sha-256. replica 는 데이터 디렉터리가 비어 있으면 `pg_basebackup -R` 로 받아 스트리밍 복제로 기동한다. WAL 아카이브는 후속 이슈.
- PgBouncer: `transaction` 풀, `max_client_conn=200`, `default_pool_size=40`, `reserve_pool_size=5`, `max_prepared_statements=0` (PgJDBC `prepareThreshold=0` 전제).
- 앱 계정: primary 첫 기동 시 `APP_DB_USER` 를 비-superuser 로 만들고 `POSTGRES_DB` 의 소유자로 둔다 (Flyway 가 테이블 생성 가능). PgBouncer 도 이 계정으로 접속한다. `POSTGRES_USER` 는 관리용이다.
- 역할 강제: replica 볼륨에 `standby.signal` 이 없거나 primary 볼륨에 있으면 기동을 거부한다. 이때는 디렉터리를 비우고 다시 시작한다.
- Nginx `proxy_timeout`: PgBouncer · Redis 1시간, PG 직결 6시간 (Flyway · Batch 장시간 쿼리).
- Redis: 영속화 없음, `noeviction`.
- MongoDB: `mongodb/rs-init.sh` 가 `MONGO_RS_MEMBERS` (쉼표 구분 `host:port`) 로 `rs.initiate` 를 한 번만 실행한다. 이미 초기화됐으면 아무것도 하지 않는다.

## 로컬 실행 · 스모크

```sh
cp .env.example .env                                  # 자리표시 값을 바꾼다
mkdir -p secrets && openssl rand -base64 756 > secrets/mongo-keyfile
docker compose up -d --build --wait
docker compose run --rm mongo-init                    # replica set 초기화 (이미 됐으면 아무것도 안 함)
scripts/smoke.sh                                      # 실패하면 0 이 아닌 종료 코드
docker compose down -v                                # 정리
```

스모크는 Nginx 경유 PgBouncer · PG 직결 `SELECT 1`, Redis `PING` · `maxmemory-policy`, primary 의 streaming replica 1개, Mongo `rs.status().ok` 를 검사한다.

## 운영 메모

- replica 의 `postgresql.auto.conf` (`pg_basebackup -R` 가 만든다) 에 복제 비밀번호가 평문으로 남는다. 볼륨 안에만 있고 이미지에는 없다. 회전: primary 에서 `ALTER ROLE ... PASSWORD` → replica 의 `primary_conninfo` 를 새 값으로 고치고 재시작 (또는 볼륨을 비우고 basebackup 을 다시 받는다).
- EBS 를 `PGDATA` 에 바로 마운트하면 `lost+found` 때문에 initdb 가 실패한다. 마운트 지점 아래 하위 디렉터리를 `PGDATA` 로 쓴다.
- PgBouncer admin · stats 콘솔과 `default_pool_size` 조정 경로는 후속 (L1 워치독) 이다. 지금은 열지 않는다.

## 비밀값

비밀번호 · keyFile 은 이미지에 굽지 않고 실행 시 환경변수 · 마운트 파일로 주입한다. `.env` · `secrets/` 는 커밋하지 않는다 (`.gitignore`).
