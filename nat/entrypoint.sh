#!/bin/sh
# NAT 인스턴스: NAT_SOURCE_CIDRS 출발 트래픽을 NAT_OUT_IFACE 로 MASQUERADE 한다.
# 호스트 netns 의 전용 체인 (nat/NATINST-POST, filter/NATINST-FWD) 과 상위 체인의 점프 두 개만 건드리고, 기동마다 같은 상태로 수렴한다 (멱등).
# 인자 `check` 면 기대 규칙이 전부 있는지만 확인하고 끝난다 (healthcheck 용).
set -eu

mode=${1:-}
: "${NAT_SOURCE_CIDRS:?}"
parent=${NAT_FORWARD_PARENT:-DOCKER-USER}
recon=${NAT_RECONCILE_SECONDS:-30}

# 문자 부류로 판정한다: 줄 단위 grep 은 여러 줄 값으로 우회된다. 개행 · 탭 · 그 밖의 문자는 모두 여기서 걸린다.
case "$NAT_SOURCE_CIDRS" in
  *[!0-9./,\ ]*) echo "NAT_SOURCE_CIDRS may contain only digits, '.', '/', ',' and spaces" >&2; exit 1 ;;
esac
cidrs=$(printf '%s' "$NAT_SOURCE_CIDRS" | tr ',' ' ')
set -- $cidrs
[ "$#" -gt 0 ] || { echo "NAT_SOURCE_CIDRS is empty" >&2; exit 1; }
cidrs="$*"

num_ok() { # 값, 최댓값: 앞자리 0 없는 1~3자리 숫자
  case "$1" in
    ''|*[!0-9]*|0?*) return 1 ;;
  esac
  [ "${#1}" -le 3 ] && [ "$1" -le "$2" ]
}
for c in $cidrs; do
  case "$c" in */*/*) echo "invalid CIDR: $c" >&2; exit 1 ;; esac
  ip=${c%/*}; prefix=${c#*/}
  [ "$ip" != "$c" ] || { echo "invalid CIDR (no prefix): $c" >&2; exit 1; }
  oldifs=$IFS; IFS=.; set -- $ip; IFS=$oldifs
  [ "$#" -eq 4 ] || { echo "invalid CIDR: $c" >&2; exit 1; }
  for o in "$@"; do num_ok "$o" 255 || { echo "invalid CIDR octet: $c" >&2; exit 1; }; done
  num_ok "$prefix" 32 || { echo "invalid CIDR prefix: $c" >&2; exit 1; }
  # 0.0.0.0/0 같은 넓은 값은 상위 체인 맨 앞에서 모든 포워딩을 허용하게 된다.
  [ "$prefix" -ge 8 ] || { echo "CIDR prefix must be at least 8: $c" >&2; exit 1; }
done

case "$parent" in
  DOCKER-USER|FORWARD) ;;
  *) echo "NAT_FORWARD_PARENT must be DOCKER-USER or FORWARD" >&2; exit 1 ;;
esac
case "$recon" in
  ''|*[!0-9]*|0*) echo "NAT_RECONCILE_SECONDS must be a positive integer" >&2; exit 1 ;;
esac

iface=${NAT_OUT_IFACE:-}
if [ -z "$iface" ]; then
  # 기본 경로 한 줄 ("default via X dev IFACE ...") 에서 dev 다음 단어를 고른다.
  set -- $(ip -4 route show default | head -n 1)
  while [ "$#" -gt 1 ]; do [ "$1" = dev ] && { iface=$2; break; }; shift; done
  [ -n "$iface" ] || { echo "no default route; set NAT_OUT_IFACE" >&2; exit 1; }
fi
case "$iface" in
  -*|*[!A-Za-z0-9_.-]*) echo "invalid NAT_OUT_IFACE: $iface" >&2; exit 1 ;;
esac
[ "${#iface}" -le 15 ] || { echo "NAT_OUT_IFACE longer than 15 chars: $iface" >&2; exit 1; }
ip link show dev "$iface" >/dev/null 2>&1 || { echo "NAT_OUT_IFACE does not exist: $iface" >&2; exit 1; }

# 컨테이너는 이 값을 쓰지 않는다. 호스트 (Docker 데몬) 가 켜 둔 값만 확인한다.
[ "$(cat /proc/sys/net/ipv4/ip_forward)" = 1 ] || { echo "net.ipv4.ip_forward is not 1 on this host; refusing to start" >&2; exit 1; }
# 대체하지 않는다: DOCKER-USER 가 없는 쪽 (예: legacy 백엔드 호스트의 nft 네임스페이스) 에 FORWARD 로 몰래 붙으면 FORWARD DROP 에 버려지는데 healthy 로 보인다.
iptables -n -L "$parent" >/dev/null 2>&1 || { echo "NAT_FORWARD_PARENT chain $parent does not exist" >&2; exit 1; }

rules_nat() { for c in $cidrs; do echo "-A NATINST-POST -s $c -o $iface -j MASQUERADE"; done; }
rules_fwd() {
  for c in $cidrs; do
    echo "-A NATINST-FWD -s $c -o $iface -j ACCEPT"
    echo "-A NATINST-FWD -i $iface -d $c -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT"
  done
}

# 점프는 -C 의 종료 코드를 구분한다: 1 = 없음, 그 밖 = 오류.
ensure_jump() { # 테이블, 상위 체인, 대상 체인
  rc=0; iptables -t "$1" -C "$2" -j "$3" 2>/dev/null || rc=$?
  case "$rc" in
    0) ;;
    1) iptables -t "$1" -I "$2" -j "$3" ;; # -I: 상위 체인 끝의 RETURN · DROP 앞에 와야 평가된다
    *) echo "iptables -C $2 failed (rc=$rc)" >&2; exit 1 ;;
  esac
}
# `:CHAIN - [0:0]` 가 체인을 비우므로 선언과 규칙이 한 번에 (원자적으로) 바뀐다.
apply() {
  { echo '*nat'; echo ':NATINST-POST - [0:0]'; rules_nat; echo COMMIT; } | iptables-restore --noflush
  { echo '*filter'; echo ':NATINST-FWD - [0:0]'; rules_fwd; echo COMMIT; } | iptables-restore --noflush
  ensure_jump nat POSTROUTING NATINST-POST
  ensure_jump filter "$parent" NATINST-FWD
}
check_all() {
  rules_nat | while read -r line; do set -- $line; shift; iptables -t nat -C "$@" 2>/dev/null || exit 1; done || return 1
  rules_fwd | while read -r line; do set -- $line; shift; iptables -t filter -C "$@" 2>/dev/null || exit 1; done || return 1
  iptables -t nat -C POSTROUTING -j NATINST-POST 2>/dev/null && iptables -t filter -C "$parent" -j NATINST-FWD 2>/dev/null
}

if [ "$mode" = check ]; then check_all; exit; fi

apply
echo "NAT ready: sources=[$cidrs] out=$iface forward-parent=$parent"
iptables -t nat -S NATINST-POST
iptables -S NATINST-FWD

# Fail-Static: 중지 · 재시작 때 규칙을 지우지 않는다. 컨테이너가 잠깐 내려가도 이미 열린 연결과 Private 서브넷의 아웃바운드가 끊기지 않는다.
# 제거는 README 의 수동 절차로 한다.
# 대기 중에는 규칙이 지워지면 (다른 도구 · 수동 flush) 다시 채운다. TERM 은 wait 를 깨워 바로 끝낸다.
trap 'exit 0' TERM INT
while :; do
  sleep "$recon" &
  wait $!
  check_all || { echo "reconcile: rules missing or changed, reapplying"; apply; }
done
