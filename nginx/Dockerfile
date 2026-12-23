FROM nginx:1.28-alpine

RUN rm /etc/nginx/conf.d/default.conf && mkdir /etc/nginx/stream.d
COPY nginx.conf /etc/nginx/nginx.conf
COPY status.conf /etc/nginx/conf.d/status.conf
# 공식 이미지의 envsubst 출력이 http 가 아니라 stream 블록에서 include 되는 위치로 가게 한다.
COPY stream.conf.template /etc/nginx/templates/stream.conf.template
# envsubst (20-) 보다 먼저 source 되어야 한다. 실행 권한이 없으면 entrypoint 가 건너뛴다.
COPY --chmod=755 read-upstream.envsh /docker-entrypoint.d/15-read-upstream.envsh
ENV NGINX_ENVSUBST_OUTPUT_DIR=/etc/nginx/stream.d
# 공식 이미지의 15-local-resolvers.envsh 가 /etc/resolv.conf 로 NGINX_LOCAL_RESOLVERS 를 채운다.
ENV NGINX_ENTRYPOINT_LOCAL_RESOLVERS=1
