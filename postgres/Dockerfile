FROM postgres:16.16-alpine

COPY pg.conf /etc/postgresql/pg.conf
COPY entrypoint.sh /usr/local/bin/pg-entrypoint.sh
COPY init-primary.sh /docker-entrypoint-initdb.d/10-init-primary.sh

ENTRYPOINT ["pg-entrypoint.sh"]
CMD ["postgres"]
