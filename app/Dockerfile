FROM node:24-alpine AS runtime
FROM alpine:3.25
RUN apk upgrade --no-cache && apk add --no-cache libstdc++ ca-certificates
COPY --from=runtime /usr/local/bin/node /usr/local/bin/node
WORKDIR /srv
COPY server.mjs .
USER nobody
CMD ["node", "server.mjs"]
