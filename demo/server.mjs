#!/usr/bin/env node
/**
 * Zero-dependency static server for the Aevum Agent Pay demo page.
 *
 * Serves demo/index.html (+ config.js, agentpay-abi.json) on PORT (default 8080).
 * Used by the Dockerfile; also handy locally:  node demo/server.mjs
 *
 * Only files inside this directory are served; anything else is a 404.
 * No wallet, no keys, no backend — the page talks to the chain from the browser.
 */
import { createServer } from "node:http";
import { readFile } from "node:fs/promises";
import { join, dirname, normalize } from "node:path";
import { fileURLToPath } from "node:url";

const DIR = dirname(fileURLToPath(import.meta.url));
const PORT = Number(process.env.PORT ?? 8080);

const MIME = {
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".mjs": "text/javascript; charset=utf-8",
  ".json": "application/json; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".png": "image/png",
  ".svg": "image/svg+xml",
};

const server = createServer(async (req, res) => {
  try {
    const url = new URL(req.url, "http://localhost");
    let path = decodeURIComponent(url.pathname);
    if (path === "/") path = "/index.html";
    const file = normalize(join(DIR, path));
    if (!file.startsWith(DIR)) {
      res.writeHead(403).end("Forbidden");
      return;
    }
    const ext = file.slice(file.lastIndexOf("."));
    const body = await readFile(file);
    res.writeHead(200, { "Content-Type": MIME[ext] ?? "application/octet-stream" });
    res.end(body);
  } catch {
    res.writeHead(404, { "Content-Type": "text/plain" });
    res.end("Not found. Aevum Agent Pay demo — try /index.html");
  }
});

server.listen(PORT, () => {
  console.log(`Aevum Agent Pay demo at http://localhost:${PORT}/`);
  console.log("Point MetaMask at the QDay Aevum Testnet (chain 44005) — see demo/config.js.");
});
