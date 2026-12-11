# DockerSource

Endless Trip 데이터 계층 (PostgreSQL · PgBouncer · Redis · MongoDB · Nginx stream) 컨테이너 이미지와 로컬 검증 도구.
각 EC2 는 여기서 만든 이미지를 받아 실행한다. **EC2 를 만드는 Terraform 은 이 저장소 범위가 아니다.**

## 구성요소

| 폴더 | 베이스 | 포트 | 필수 환경변수 | 선택 환경변수 |
|---|---|---|---|---|
| `postgres/` | `postgres:16.16-alpine` | 5432 | `PG_ROLE` (`primary` \| `replica`), `POSTGRES_PASSWORD`, `REPLICATION_PASSWORD`; replica 는 `PRIMARY_HOST` 추가 | `REPLICATION_USER` (기본 `replicator`), `PG_HBA_REPLICATION_CIDRS` (기본 사설 대역 3개), `PRIMARY_PORT` |
| `pgbouncer/` | `alpine:3.20` + `apk add pgbouncer` | 6432 | `PGBOUNCER_DB_HOST`, `PGBOUNCER_DB_NAME`, `PGBOUNCER_DB_USER`, `PGBOUNCER_DB_PASSWORD` | `PGBOUNCER_DB_PORT` |
| `redis/` | `redis:7.4-alpine` | 6379 | 없음 | `REDIS_PASSWORD` (비우면 인증 끔), `REDIS_MAXMEMORY` (기본 256mb) |
| `mongodb/` | `mongo:7.0` | 27017 | `MONGO_REPLSET`, keyFile (`/run/secrets/mongo-keyfile` 에 마운트), `MONGO_INITDB_ROOT_USERNAME` / `PASSWORD` | `MONGO_KEYFILE_SRC` |
| `nginx/` | `nginx:1.27-alpine` | 6432 (PgBouncer) · 5432 (PG 직결) · 6379 (Redis) · 8081 (`/nginx_status`, 사설 대역만) | `PGBOUNCER_UPSTREAM`, `POSTGRES_UPSTREAM`, `REDIS_UPSTREAM` (`host:port`) | |

- PostgreSQL: `max_connections=100`, `wal_level=replica`, scram-sha-256. replica 는 데이터 디렉터리가 비어 있으면 `pg_basebackup -R` 로 받아 스트리밍 복제로 기동한다. WAL 아카이브는 후속 이슈.
- PgBouncer: `transaction` 풀, `max_client_conn=200`, `default_pool_size=40`, `reserve_pool_size=5`, `max_prepared_statements=0` (PgJDBC `prepareThreshold=0` 전제).
- Redis: 영속화 없음, `noeviction`.
- MongoDB: `mongodb/rs-init.sh` 가 `MONGO_RS_MEMBERS` (쉼표 구분 `host:port`) 로 `rs.initiate` 를 한 번만 실행한다. 이미 초기화됐으면 아무것도 하지 않는다.

## 로컬 실행 · 스모크

```sh
cp .env.example .env                                  # 자리표시 값을 바꾼다
mkdir -p secrets && openssl rand -base64 756 > secrets/mongo-keyfile
docker compose up -d --build --wait
scripts/smoke.sh                                      # 실패하면 0 이 아닌 종료 코드
docker compose down -v                                # 정리
```

스모크는 Nginx 경유 PgBouncer · PG 직결 `SELECT 1`, Redis `PING` · `maxmemory-policy`, primary 의 streaming replica 1개, Mongo `rs.status().ok` 를 검사한다.

## 비밀값

비밀번호 · keyFile 은 이미지에 굽지 않고 실행 시 환경변수 · 마운트 파일로 주입한다. `.env` · `secrets/` 는 커밋하지 않는다 (`.gitignore`).
