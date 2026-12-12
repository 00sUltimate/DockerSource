#!/bin/sh
# NAT 인스턴스: NAT_SOURCE_CIDRS 출발 트래픽을 NAT_OUT_IFACE 로 MASQUERADE 한다.
# 호스트 netns 의 전용 체인 (nat/NATINST-POST, filter/NATINST-FWD) 만 건드리고, 기동마다 같은 상태로 수렴한다 (멱등).
set -eu

: "${NAT_SOURCE_CIDRS:?}"

# 문자 부류로 판정한다: 줄 단위 grep 은 여러 줄 값으로 우회된다. 개행 · 탭 · 그 밖의 문자는 모두 여기서 걸린다.
case "$NAT_SOURCE_CIDRS" in
  *[!0-9./,\ ]*) echo "NAT_SOURCE_CIDRS may contain only digits, '.', '/', ',' and spaces" >&2; exit 1 ;;
esac
cidrs=$(printf '%s' "$NAT_SOURCE_CIDRS" | tr ',' ' ')
[ -n "$(printf '%s' "$cidrs" | tr -d ' ')" ] || { echo "NAT_SOURCE_CIDRS is empty" >&2; exit 1; }

num_ok() { # 값, 최댓값: 앞자리 0 없는 1~3자리 숫자
  case "$1" in
    ''|*[!0-9]*|0?*) return 1 ;;
  esac
  [ "${#1}" -le 3 ] && [ "$1" -le "$2" ]
}
for c in $cidrs; do
  case "$c" in */*/*|*[!0-9./]*) echo "invalid CIDR: $c" >&2; exit 1 ;; esac
  ip=${c%/*}; prefix=${c#*/}
  [ "$ip" != "$c" ] || { echo "invalid CIDR (no prefix): $c" >&2; exit 1; }
  oldifs=$IFS; IFS=.; set -- $ip; IFS=$oldifs
  [ "$#" -eq 4 ] || { echo "invalid CIDR: $c" >&2; exit 1; }
  for o in "$@"; do num_ok "$o" 255 || { echo "invalid CIDR octet: $c" >&2; exit 1; }; done
  num_ok "$prefix" 32 || { echo "invalid CIDR prefix: $c" >&2; exit 1; }
done

iface=${NAT_OUT_IFACE:-}
if [ -z "$iface" ]; then
  iface=$(ip -4 route show default | awk '/^default/ {for (i = 1; i < NF; i++) if ($i == "dev") {print $(i+1); exit}}')
  [ -n "$iface" ] || { echo "no default route; set NAT_OUT_IFACE" >&2; exit 1; }
fi
case "$iface" in
  -*|*[!A-Za-z0-9_.@-]*) echo "invalid NAT_OUT_IFACE: $iface" >&2; exit 1 ;;
esac
[ "${#iface}" -le 15 ] || { echo "NAT_OUT_IFACE longer than 15 chars: $iface" >&2; exit 1; }

# 컨테이너는 이 값을 쓰지 않는다. 호스트 (Docker 데몬) 가 켜 둔 값만 확인한다.
[ "$(cat /proc/sys/net/ipv4/ip_forward)" = 1 ] || { echo "net.ipv4.ip_forward is not 1 on this host; refusing to start" >&2; exit 1; }

ensure_chain() { iptables -t "$1" -N "$2" 2>/dev/null || iptables -t "$1" -F "$2"; }
# 점프는 -I 로 넣는다: DOCKER-USER · FORWARD 끝에는 RETURN · DROP 이 있어 -A 면 평가되지 않는다.
ensure_jump() { iptables -t "$1" -C "$2" -j "$3" 2>/dev/null || iptables -t "$1" -I "$2" -j "$3"; }

ensure_chain nat NATINST-POST
ensure_chain filter NATINST-FWD
for c in $cidrs; do
  iptables -t nat -A NATINST-POST -s "$c" -o "$iface" -j MASQUERADE
  iptables -A NATINST-FWD -s "$c" -o "$iface" -j ACCEPT
  iptables -A NATINST-FWD -i "$iface" -d "$c" -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
done
ensure_jump nat POSTROUTING NATINST-POST
if iptables -n -L DOCKER-USER >/dev/null 2>&1; then fwd_parent=DOCKER-USER; else fwd_parent=FORWARD; fi
ensure_jump filter "$fwd_parent" NATINST-FWD

echo "NAT ready: sources=[$cidrs] out=$iface forward-parent=$fwd_parent"
iptables -t nat -S NATINST-POST
iptables -S NATINST-FWD

# Fail-Static: 중지 · 재시작 때 규칙을 지우지 않는다. 컨테이너가 잠깐 내려가도 이미 열린 연결과 Private 서브넷의 아웃바운드가 끊기지 않는다.
# 제거는 README 의 수동 절차로 한다.
trap 'exit 0' TERM INT
sleep infinity &
wait
