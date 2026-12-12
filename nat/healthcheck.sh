#!/bin/sh
# 점프 규칙 두 개와 MASQUERADE 규칙이 살아 있는지 확인한다.
set -eu
iptables -t nat -C POSTROUTING -j NATINST-POST
iptables -t nat -S NATINST-POST | grep -q -- '-j MASQUERADE'
iptables -S | grep -q -- '^-A .* -j NATINST-FWD'
