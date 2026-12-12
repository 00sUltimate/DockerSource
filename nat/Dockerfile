# 호스트 (AL2023) 의 iptables 와 같은 버전 · 같은 nft 백엔드를 쓴다: 호스트가 `dnf install docker` 로 받는 iptables-nft 와 맞춰야 한다.
# 호스트 AL2023 의 iptables 버전과 같게 유지하고, 호스트를 올리면 이미지 (태그 · 패키지 버전) 도 같이 올린다.
FROM amazonlinux:2023.12.20261209.0

RUN dnf install -y iptables-nft-1.8.8-3.amzn2023.0.2 iproute-6.10.0-319.amzn2023.0.1 \
    && dnf clean all && rm -rf /var/cache/dnf \
    && iptables -V | tee /dev/stderr | grep -qF 'v1.8.8 (nf_tables)'
COPY entrypoint.sh healthcheck.sh /usr/local/bin/

# iptables 는 NET_ADMIN 이 필요해 root 로 돈다 (compose 에서 cap_drop ALL 후 NET_ADMIN 만 준다).
ENTRYPOINT ["entrypoint.sh"]
