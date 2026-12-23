FROM fluent/fluentd:v1.19.4-debian-2.4

# FireLens 가 마운트하는 /var/run 에 소켓을 만들려면 root 여야 한다 (태스크 정의에 user 를 주지 않은 기본 경우).
USER root
# bigdecimal · bson 의 네이티브 확장을 빌드할 때만 컴파일러가 필요하다.
RUN apt-get update \
  && apt-get install -y --no-install-recommends gcc libc6-dev make \
  && gem install fluent-plugin-mongo -v 1.6.3 --no-document \
  && apt-get purge -y --auto-remove gcc libc6-dev make \
  && rm -rf /var/lib/apt/lists/* "$GEM_HOME"/cache/*.gem

# fluent.conf 는 단독 실행용이다. FireLens 는 이 파일을 자기 설정으로 덮고 extra.conf 를 include 한다.
COPY fluent.conf extra.conf /fluentd/etc/
