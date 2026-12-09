# Aevum Agent Pay — demo image
#
# Serves the demo page (demo/index.html) with a zero-dependency Node static
# server on port 8080. No build step, no secrets, no wallet: the page talks
# to the Aevum Testnet from the visitor's own browser via MetaMask.
#
# Build:  docker build -t aevum-agent-pay .
# Run:    docker run --rm -p 8080:8080 aevum-agent-pay
# Open:   http://localhost:8080/
#
# Note: the demo reads its contract address from demo/config.js. Until
# AgentPay is deployed on the testnet that file holds the 0x0000…0000
# placeholder and the page says so; rebuild the image (or mount a config)
# after deployment to point the live demo at the real contract.

FROM node:22-alpine

LABEL org.opencontainers.image.title="Aevum Agent Pay demo"
LABEL org.opencontainers.image.description="x402-style agent payment escrow demo for the Aevum Builder Challenge #1"

WORKDIR /app

# Only the demo is needed at runtime — contracts/tests stay out of the image.
COPY demo ./demo

# No npm dependencies: server.mjs uses only Node's standard library.
RUN node --check demo/server.mjs && node --check demo/cli-demo.mjs

USER node
EXPOSE 8080
ENV PORT=8080
CMD ["node", "demo/server.mjs"]
