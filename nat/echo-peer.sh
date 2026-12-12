#!/bin/sh
# 로컬 검증용 target 핸들러: 8080 에 연결된 상대의 IPv4 를 응답한다 (busybox nc -e 는 상대 주소를 환경변수로 주지 않아 /proc/net/tcp 에서 읽는다).
# 상대가 먼저 닫아도 보이게 ESTABLISHED · CLOSE_WAIT 만 보고 (SYN_RECV 잔재는 건너뛴다), healthcheck 의 loopback 접속도 건너뛴다.
hex=$(awk '$2 ~ /:1F90$/ && ($4 == "01" || $4 == "08") && $3 !~ /^0100007F/ {print substr($3, 1, 8); exit}' /proc/net/tcp)
printf '%d.%d.%d.%d\n' $(echo "$hex" | sed 's/\(..\)\(..\)\(..\)\(..\)/0x\4 0x\3 0x\2 0x\1/')
