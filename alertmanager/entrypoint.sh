#!/bin/sh
# URL · 토큰을 tmpfs 파일로 옮기고 env 에서 지운 뒤 설정을 검증하고 exec 로 alertmanager 를 PID 1 로 띄운다.
# 값은 프로세스 인자 · 로그 · 이미지에 남기지 않는다 (오류 메시지에도 값을 쓰지 않는다).
set -eu

die() { echo "$1" >&2; exit 1; }

[ -n "${AIOPS_WEBHOOK_TOKEN:-}" ] || die "AIOPS_WEBHOOK_TOKEN is required"
[ -n "${AIOPS_WEBHOOK_URL:-}" ] || die "AIOPS_WEBHOOK_URL is required"
# 파일에 그대로 쓰이고 토큰은 헤더 값이 되므로 공백 · 줄바꿈이 있는 값은 거부한다 (case 패턴은 줄바꿈도 걸러낸다).
case "$AIOPS_WEBHOOK_URL" in http://?*|https://?*) ;; *) die "AIOPS_WEBHOOK_URL must be an http(s) URL" ;; esac
case "$AIOPS_WEBHOOK_URL" in *[[:space:]]*) die "AIOPS_WEBHOOK_URL must not contain whitespace" ;; esac
case "$AIOPS_WEBHOOK_TOKEN" in *[[:space:]]*) die "AIOPS_WEBHOOK_TOKEN must not contain whitespace" ;; esac

umask 077
printf '%s' "$AIOPS_WEBHOOK_URL" > /run/alertmanager/url
printf '%s' "$AIOPS_WEBHOOK_TOKEN" > /run/alertmanager/token
unset AIOPS_WEBHOOK_URL AIOPS_WEBHOOK_TOKEN

amtool check-config /etc/alertmanager/alertmanager.yml

# 단일 인스턴스라 클러스터 gossip 을 끈다.
exec alertmanager \
  --config.file=/etc/alertmanager/alertmanager.yml \
  --storage.path=/alertmanager \
  --cluster.listen-address=
