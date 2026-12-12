FROM grafana/grafana:13.4.0

COPY provisioning /etc/grafana/provisioning
COPY dashboards /var/lib/grafana-dashboards
COPY entrypoint.sh /usr/local/bin/grafana-entrypoint.sh

ENTRYPOINT ["grafana-entrypoint.sh"]
