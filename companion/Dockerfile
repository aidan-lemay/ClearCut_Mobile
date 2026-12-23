FROM node:24-alpine

WORKDIR /app

COPY package.json package-lock.json ./
RUN npm ci --omit=dev

COPY server.js admin.js ./
COPY lib ./lib
COPY public ./public

RUN mkdir -p /data && chown node:node /data

USER node
# Clearcut is behind Cloudflare, which publishes AAAA records. Prefer IPv4
# when the container has no IPv6 route, so Node 24 fetch does not time out.
ENV PORT=8081 \
    HOST=0.0.0.0 \
    DATA_DIR=/data \
    NODE_OPTIONS=--dns-result-order=ipv4first
EXPOSE 8081

HEALTHCHECK --interval=30s --timeout=5s --start-period=5s --retries=3 \
  CMD node -e "fetch('http://127.0.0.1:8081/healthz').then(r => process.exit(r.ok ? 0 : 1)).catch(() => process.exit(1))"

CMD ["node", "server.js"]
