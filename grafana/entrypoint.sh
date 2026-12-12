#!/bin/sh
# 기본 admin/admin 으로는 뜨지 않게 하고, 익명 접근 · 회원가입을 끈 뒤 exec 로 grafana 를 PID 1 로 띄운다.
set -eu

die() { echo "$1" >&2; exit 1; }

# 비밀번호는 env 또는 파일 (GF_SECURITY_ADMIN_PASSWORD__FILE, Grafana 가 직접 읽는다) 로 받는다. 검사는 실제로 쓰일 값에 한다.
if [ -n "${GF_SECURITY_ADMIN_PASSWORD__FILE:-}" ]; then
  [ -r "$GF_SECURITY_ADMIN_PASSWORD__FILE" ] || die "GF_SECURITY_ADMIN_PASSWORD__FILE is not readable"
  pw=$(cat "$GF_SECURITY_ADMIN_PASSWORD__FILE")
else
  pw="${GF_SECURITY_ADMIN_PASSWORD:-}"
fi
[ -n "$pw" ] || die "GF_SECURITY_ADMIN_PASSWORD (or GF_SECURITY_ADMIN_PASSWORD__FILE) is required"
[ "$pw" != admin ] || die "the Grafana admin password must not be the default 'admin'"

# provisioning 의 ${PROMETHEUS_URL} 로 들어가는 값이라 http(s)://host[:port] 만 허용한다 (문자 부류 판정, 줄바꿈 거부).
PROMETHEUS_URL="${PROMETHEUS_URL:-http://prometheus:9090}"
case "$PROMETHEUS_URL" in http://?*|https://?*) ;; *) die "PROMETHEUS_URL must be http(s)://host[:port]" ;; esac
case "${PROMETHEUS_URL#*://}" in *[!A-Za-z0-9.:-]*) die "PROMETHEUS_URL must be http(s)://host[:port]" ;; esac
export PROMETHEUS_URL

# 기동 때 외부에서 플러그인을 내려받지 않는다 (기본 preinstall 이 DB 를 붙잡고 기동을 늦춘다).
export GF_AUTH_ANONYMOUS_ENABLED=false GF_USERS_ALLOW_SIGN_UP=false GF_PLUGINS_PREINSTALL_DISABLED=true
exec /run.sh
