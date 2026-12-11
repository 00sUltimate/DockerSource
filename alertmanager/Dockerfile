FROM prom/alertmanager:v0.35.1

COPY alertmanager.yml /etc/alertmanager/alertmanager.yml
COPY entrypoint.sh /usr/local/bin/alertmanager-entrypoint.sh

ENTRYPOINT ["alertmanager-entrypoint.sh"]
