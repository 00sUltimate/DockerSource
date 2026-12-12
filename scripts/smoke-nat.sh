#!/bin/sh
# NAT 이미지를 격리된 compose 프로젝트 (nat/compose.local.yaml) 에서 검사한다. 호스트 iptables 는 건드리지 않는다.
# 하나라도 실패하면 0 이 아닌 코드로 끝난다. 사용: scripts/smoke-nat.sh
# 검증하지 않는 것: 컨테이너 중지 후 규칙이 남는 Fail-Static (restart 로는 netns 가 유지돼 구분되지 않는다), 실제 호스트 (host network) 경로.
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

NAT_PUBLIC_IP=10.250.20.2
# 접속 성공이면 target 이 본 상대 IP 를, 실패면 FAILED 를 출력한다.
seen_by_target() { dc exec -T client nc -w 3 10.250.20.10 8080 </dev/null 2>/dev/null | grep . || echo FAILED; }
# 접속에 성공했고 target 이 본 IP 가 nat 의 public IP 일 때만 1 (client IP 가 보이거나 실패면 0).
masqueraded() { [ "$(seen_by_target)" = "$NAT_PUBLIC_IP" ] && echo 1 || echo 0; }
rule_count() { dc exec -T nat sh -c 'iptables-save | grep -c NATINST'; }
restart_nat() { dc restart nat >/dev/null 2>&1; dc up -d --wait nat >/dev/null 2>&1; }
# env 검증용 일회성 컨테이너 (기본 bridge netns 라 호스트와 무관). 첫 출력 줄을 돌려준다. 멈춰 있어도 30초 안에 끝낸다.
reject_msg() { # docker run 인자 (sysctl · -e)
  timeout 30 docker run --rm --cap-drop ALL --cap-add NET_ADMIN "$@" nat-instance:local 2>&1 | head -n 1
}
# 정상 기동은 계속 도는 프로세스라 -d 로 띄우고 "NAT ready" 줄이 나오면 그 줄을 돌려준 뒤 지운다. bridge netns 에는 DOCKER-USER 가 없다.
start_msg() {
  id=$(timeout 30 docker run -d --cap-drop ALL --cap-add NET_ADMIN -e NAT_FORWARD_PARENT=FORWARD "$@" nat-instance:local)
  i=0
  until docker logs "$id" 2>&1 | grep -q . || [ "$i" -ge 15 ]; do sleep 1; i=$((i + 1)); done
  docker logs "$id" 2>&1 | head -n 1
  docker rm -f "$id" >/dev/null
}

check "client -> target via nat, target sees nat public IP" 1 masqueraded

before=$(rule_count)
# 같은 netns 에서 다시 실행해도 규칙이 늘지 않는다 (대기 루프 전에 timeout 이 끊는다).
dc exec -T nat timeout 3 entrypoint.sh >/dev/null 2>&1 || true
check "re-run in same netns keeps rule count" "$before" rule_count
restart_nat
check "restart keeps rule count" "$before" rule_count
check "client -> target after restart" 1 masqueraded

# 음성 1: MASQUERADE 를 비우면 접속이 실패하거나 사설 IP 가 보여야 한다 (nat 경로가 판정에 영향이 있다는 증명).
dc exec -T nat iptables -t nat -F NATINST-POST
neg=$(seen_by_target)
if [ "$neg" = "$NAT_PUBLIC_IP" ]; then echo "FAIL without NATINST-POST target still saw nat IP"; fail=1; else echo "ok   without NATINST-POST: $neg"; fi
restart_nat
check "client -> target after NATINST-POST restore" 1 masqueraded

# 음성 2: FORWARD 기본 정책이 DROP 이므로 NATINST-FWD 를 비우면 접속이 실패해야 한다 (filter 경로가 판정에 영향이 있다는 증명).
dc exec -T nat iptables -F NATINST-FWD
check "without NATINST-FWD connection fails" FAILED seen_by_target
restart_nat
check "client -> target after NATINST-FWD restore" 1 masqueraded

# env 거부 (기본 bridge 컨테이너; 사유 문구까지 본다)
check "reject invalid CIDR prefix" "invalid CIDR prefix: 10.0.0.0/33" reject_msg -e NAT_SOURCE_CIDRS=10.0.0.0/33
check "reject prefix 0" "CIDR prefix must be at least 8: 0.0.0.0/0" reject_msg -e NAT_SOURCE_CIDRS=0.0.0.0/0
check "reject no prefix" "invalid CIDR (no prefix): 10.0.0.0" reject_msg -e NAT_SOURCE_CIDRS=10.0.0.0
check "reject bad octet" "invalid CIDR octet: 10.0.256.0/24" reject_msg -e NAT_SOURCE_CIDRS=10.0.256.0/24
check "reject leading zero" "invalid CIDR octet: 10.01.0.0/24" reject_msg -e NAT_SOURCE_CIDRS=10.01.0.0/24
check "reject multi-line value" "NAT_SOURCE_CIDRS may contain only digits, '.', '/', ',' and spaces" reject_msg -e "NAT_SOURCE_CIDRS=10.0.0.0/24
10.0.1.0/24"
check "reject bad interface" "invalid NAT_OUT_IFACE: eth0;x" reject_msg -e NAT_SOURCE_CIDRS=10.0.0.0/24 -e 'NAT_OUT_IFACE=eth0;x'
check "reject @ in interface" "invalid NAT_OUT_IFACE: eth0@x" reject_msg -e NAT_SOURCE_CIDRS=10.0.0.0/24 -e 'NAT_OUT_IFACE=eth0@x'
check "reject missing interface" "NAT_OUT_IFACE does not exist: nope0" reject_msg -e NAT_SOURCE_CIDRS=10.0.0.0/24 -e NAT_OUT_IFACE=nope0
check "reject bad parent" "NAT_FORWARD_PARENT must be DOCKER-USER or FORWARD" reject_msg -e NAT_SOURCE_CIDRS=10.0.0.0/24 -e NAT_FORWARD_PARENT=INPUT
check "reject missing DOCKER-USER (no silent fallback)" "NAT_FORWARD_PARENT chain DOCKER-USER does not exist" reject_msg -e NAT_SOURCE_CIDRS=10.0.0.0/24
check "reject bad reconcile seconds" "NAT_RECONCILE_SECONDS must be a positive integer" reject_msg -e NAT_SOURCE_CIDRS=10.0.0.0/24 -e NAT_RECONCILE_SECONDS=x
check "reject ip_forward=0" "net.ipv4.ip_forward is not 1 on this host; refusing to start" reject_msg --sysctl net.ipv4.ip_forward=0 -e NAT_SOURCE_CIDRS=10.0.0.0/24
# 정상 기동 (다중 CIDR: 쉼표 · 공백, 명시적 인터페이스)
check "start with comma+space CIDRs" "NAT ready: sources=[10.0.0.0/24 10.1.0.0/16 192.168.0.0/24] out=eth0 forward-parent=FORWARD" start_msg -e "NAT_SOURCE_CIDRS=10.0.0.0/24,10.1.0.0/16 192.168.0.0/24"
check "start with explicit NAT_OUT_IFACE" "NAT ready: sources=[10.0.0.0/24] out=eth0 forward-parent=FORWARD" start_msg -e NAT_SOURCE_CIDRS=10.0.0.0/24 -e NAT_OUT_IFACE=eth0

# 복구: reconcile 주기를 짧게 해 nat 을 다시 만들고, netns 에서 NATINST-POST 를 비우면 주기 안에 규칙이 돌아와야 한다.
NAT_RECONCILE_SECONDS=3 dc up -d --force-recreate --wait nat >/dev/null 2>&1
good=$(rule_count)
dc exec -T nat iptables -t nat -F NATINST-POST
i=0
until [ "$(rule_count)" = "$good" ] || [ "$i" -ge 15 ]; do sleep 1; i=$((i + 1)); done
check "reconcile restores flushed NATINST-POST" "$good" rule_count
check "client -> target after reconcile" 1 masqueraded

[ "$fail" -eq 0 ] && echo "smoke-nat passed"
exit "$fail"
