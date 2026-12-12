#!/bin/sh
# 기대 규칙 (체인 안 규칙 전체 + 점프 두 개) 을 entrypoint 와 같은 env 로 다시 계산해 -C 로 대조한다.
exec entrypoint.sh check
