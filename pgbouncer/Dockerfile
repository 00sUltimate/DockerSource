FROM alpine:3.25

RUN apk add --no-cache pgbouncer && (id pgbouncer >/dev/null 2>&1 || adduser -S -H -s /sbin/nologin pgbouncer)
COPY entrypoint.sh /usr/local/bin/entrypoint.sh

USER pgbouncer
EXPOSE 6432
ENTRYPOINT ["entrypoint.sh"]
