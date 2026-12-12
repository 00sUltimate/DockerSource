#!/bin/sh
# NAT 이미지를 격리된 compose 프로젝트 (nat/compose.local.yaml) 에서 검사한다. 호스트 iptables 는 건드리지 않는다.
# 하나라도 실패하면 0 이 아닌 코드로 끝난다. 사용: scripts/smoke-nat.sh
set -eu

cd "$(dirname "$0")/.."
dc() { docker compose -f nat/compose.local.yaml "$@"; }
trap 'dc down -v >/dev/null 2>&1 || true' EXIT

fail=0
check() { # 이름, 기대 문자열, 명령...
  name="$1"; want="$2"; shift 2
  got=$("$@" 2>&1) || true
  if [ "$got" = "$want" ]; then echo "ok   $name"; else echo "FAIL $name: expected '$want', got '$got'"; fail=1; fi
}

dc down -v >/dev/null 2>&1 || true
dc up -d --build --wait >/dev/null 2>&1 || { dc logs --no-color; exit 1; }

# 접속 성공이면 target 이 본 상대 IP 를, 실패면 FAILED 를 출력한다.
seen_by_target() { dc exec -T client nc -w 3 10.250.20.10 8080 </dev/null 2>/dev/null | grep . || echo FAILED; }
rule_count() { dc exec -T nat sh -c 'iptables-save | grep -c NATINST'; }
# env 거부: 일회성 컨테이너의 첫 출력 줄 (거부 사유) 을 돌려준다. 기본 bridge netns 라 호스트와 무관하다.
reject_msg() { # docker run 인자 (sysctl · -e)
  docker run --rm --cap-drop ALL --cap-add NET_ADMIN "$@" nat-instance:local 2>&1 | head -n 1
}
not_client_ip() { [ "$(seen_by_target)" != 10.250.10.10 ] && echo 1 || echo 0; }

check "client -> target via nat" 10.250.20.2 seen_by_target
check "target does not see client IP" 1 not_client_ip

before=$(rule_count)
# 같은 netns 에서 다시 실행해도 규칙이 늘지 않는다 (sleep 대기 전에 timeout 이 끊는다).
dc exec -T nat timeout 3 entrypoint.sh >/dev/null 2>&1 || true
check "re-run in same netns keeps rule count" "$before" rule_count
dc restart nat >/dev/null 2>&1
dc up -d --wait nat >/dev/null 2>&1
check "restart keeps rule count" "$before" rule_count
check "client -> target after restart" 10.250.20.2 seen_by_target

# 음성: MASQUERADE 를 비우면 접속이 실패하거나 사설 IP 가 보여야 한다 (판정에 영향이 있다는 증명).
dc exec -T nat iptables -t nat -F NATINST-POST
neg=$(seen_by_target)
if [ "$neg" = 10.250.20.2 ]; then echo "FAIL without MASQUERADE target still saw nat IP"; fail=1; else echo "ok   without MASQUERADE: $neg"; fi
# 복구: 규칙은 restart 로 다시 채워진다.
dc restart nat >/dev/null 2>&1
dc up -d --wait nat >/dev/null 2>&1
check "client -> target after restore" 10.250.20.2 seen_by_target

check "reject invalid CIDR prefix" "invalid CIDR prefix: 10.0.0.0/33" reject_msg -e NAT_SOURCE_CIDRS=10.0.0.0/33
check "reject bad octet" "invalid CIDR octet: 10.0.256.0/24" reject_msg -e NAT_SOURCE_CIDRS=10.0.256.0/24
check "reject multi-line value" "NAT_SOURCE_CIDRS may contain only digits, '.', '/', ',' and spaces" reject_msg -e "NAT_SOURCE_CIDRS=10.0.0.0/24
10.0.1.0/24"
check "reject bad interface" "invalid NAT_OUT_IFACE: eth0;x" reject_msg -e NAT_SOURCE_CIDRS=10.0.0.0/24 -e 'NAT_OUT_IFACE=eth0;x'
check "reject ip_forward=0" "net.ipv4.ip_forward is not 1 on this host; refusing to start" reject_msg --sysctl net.ipv4.ip_forward=0 -e NAT_SOURCE_CIDRS=10.0.0.0/24

[ "$fail" -eq 0 ] && echo "smoke-nat passed"
exit "$fail"
