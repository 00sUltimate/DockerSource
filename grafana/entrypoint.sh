#!/bin/sh
# 기본 admin/admin 으로는 뜨지 않게 하고, 익명 접근 · 회원가입을 끈 뒤 exec 로 grafana 를 PID 1 로 띄운다.
set -eu

die() { echo "$1" >&2; exit 1; }

[ -n "${GF_SECURITY_ADMIN_PASSWORD:-}" ] || die "GF_SECURITY_ADMIN_PASSWORD is required"
[ "$GF_SECURITY_ADMIN_PASSWORD" != admin ] || die "GF_SECURITY_ADMIN_PASSWORD must not be the default 'admin'"

# provisioning 의 ${PROMETHEUS_URL} 로 들어가는 값이라 URL 형식만 허용한다.
PROMETHEUS_URL="${PROMETHEUS_URL:-http://prometheus:9090}"
printf '%s' "$PROMETHEUS_URL" | grep -Eq '^https?://[A-Za-z0-9.-]+(:[0-9]+)?$' \
  || die "PROMETHEUS_URL must be http(s)://host[:port]"
export PROMETHEUS_URL

export GF_AUTH_ANONYMOUS_ENABLED=false GF_USERS_ALLOW_SIGN_UP=false
exec /run.sh
