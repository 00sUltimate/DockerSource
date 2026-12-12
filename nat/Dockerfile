FROM alpine:3.25

# iptables 는 nft 백엔드 (호스트가 iptables-nft 인 Amazon Linux 2023 · Docker 29 와 같은 쪽). iproute2 는 기본 경로 인터페이스 탐지용.
RUN apk add --no-cache iptables=1.8.13-r0 iproute2=7.3.0-r0
COPY entrypoint.sh healthcheck.sh /usr/local/bin/

# iptables 는 NET_ADMIN 이 필요해 root 로 돈다 (compose 에서 cap_drop ALL 후 NET_ADMIN 만 준다).
ENTRYPOINT ["entrypoint.sh"]
