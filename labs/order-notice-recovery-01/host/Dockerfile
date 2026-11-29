# Build from repository root; no HTTP service and no public port.
FROM mcr.microsoft.com/playwright:v1.56.1-noble
ENV NODE_ENV=production PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1
WORKDIR /app
COPY labs/order-notice-recovery-01/host/package.json labs/order-notice-recovery-01/host/package-lock.json ./
RUN npm ci --omit=dev --ignore-scripts --no-audit --no-fund
COPY src/core/delivery-recovery.mjs src/core/order-notice-portrait-options.mjs ./src/core/
COPY src/fixed-ui-invoice-templates.js src/fixed-ui-portrait-order.js ./src/
COPY labs/order-notice-recovery-01/service-host.mjs labs/order-notice-recovery-01/service-runner.mjs labs/order-notice-recovery-01/service-transport.mjs labs/order-notice-recovery-01/server-recovery-worker.mjs labs/order-notice-recovery-01/server-portrait-renderer.mjs ./labs/order-notice-recovery-01/
USER pwuser
ENV ORDER_NOTICE_SERVICE_ENABLED=false
CMD ["node","labs/order-notice-recovery-01/service-host.mjs"]
