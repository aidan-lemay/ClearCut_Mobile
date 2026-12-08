FROM node:24-alpine

WORKDIR /app

# No npm dependencies: the server uses only Node built-ins.
COPY package.json server.js admin.js ./
COPY lib ./lib
COPY public ./public

RUN mkdir -p /data && chown node:node /data

USER node
ENV PORT=8081 \
    HOST=0.0.0.0 \
    DATA_DIR=/data
EXPOSE 8081

HEALTHCHECK --interval=30s --timeout=5s --start-period=5s --retries=3 \
  CMD node -e "fetch('http://127.0.0.1:8081/healthz').then(r => process.exit(r.ok ? 0 : 1)).catch(() => process.exit(1))"

CMD ["node", "server.js"]
