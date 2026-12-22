FROM mongo:7.0

COPY entrypoint.sh /usr/local/bin/mongo-entrypoint.sh
COPY rs-init.sh /usr/local/bin/rs-init.sh
COPY rs-member.js /usr/local/lib/rs-member.js

ENTRYPOINT ["mongo-entrypoint.sh"]
CMD ["mongod"]
