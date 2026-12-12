FROM prom/prometheus:v3.17.0

COPY prometheus.yml.tmpl /etc/prometheus/prometheus.yml.tmpl
COPY rules/candidates.yml /etc/prometheus/rules/candidates.yml
COPY entrypoint.sh /usr/local/bin/prometheus-entrypoint.sh

ENTRYPOINT ["prometheus-entrypoint.sh"]
