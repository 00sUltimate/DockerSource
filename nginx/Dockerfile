FROM nginx:1.28-alpine

RUN rm /etc/nginx/conf.d/default.conf && mkdir /etc/nginx/stream.d
COPY nginx.conf /etc/nginx/nginx.conf
COPY status.conf /etc/nginx/conf.d/status.conf
# 공식 이미지의 envsubst 출력이 http 가 아니라 stream 블록에서 include 되는 위치로 가게 한다.
COPY stream.conf.template /etc/nginx/templates/stream.conf.template
ENV NGINX_ENVSUBST_OUTPUT_DIR=/etc/nginx/stream.d
