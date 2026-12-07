#!/usr/bin/env node
/**
 * Local subpath-aware static server for site/feather/public/ (zero external deps).
 * Simulates GitHub Pages subpath hosting at /dsh-Go/ by default.
 */

import http from 'node:http';
import fs from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
export const DEFAULT_PUBLIC_DIR = path.resolve(__dirname, '..', 'public');

const MIME_TYPES = {
  '.html': 'text/html; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.mjs': 'text/javascript; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.png': 'image/png',
  '.ico': 'image/x-icon',
  '.xml': 'application/xml; charset=utf-8',
  '.txt': 'text/plain; charset=utf-8',
  '.webp': 'image/webp',
};

function normalizeBasePath(basePath) {
  if (!basePath || basePath === '/') return '/';
  const clean = `/${String(basePath).replace(/^\/+|\/+$/g, '')}`;
  return clean;
}

export function createSiteServer({
  rootDir = DEFAULT_PUBLIC_DIR,
  basePath = '/dsh-Go',
} = {}) {
  const resolvedRoot = path.resolve(rootDir);
  const normalizedBase = normalizeBasePath(basePath);

  async function serveNotFound(res) {
    try {
      const html404 = await fs.readFile(path.join(resolvedRoot, '404.html'));
      res.writeHead(404, {
        'Content-Type': 'text/html; charset=utf-8',
        'X-Content-Type-Options': 'nosniff',
      });
      res.end(html404);
    } catch {
      res.writeHead(404, { 'Content-Type': 'text/plain; charset=utf-8' });
      res.end('404 Not Found');
    }
  }

  return http.createServer(async (req, res) => {
    const reqUrl = new URL(req.url || '/', 'http://127.0.0.1');
    let pathname;
    try {
      pathname = decodeURIComponent(reqUrl.pathname);
    } catch {
      res.writeHead(400, { 'Content-Type': 'text/plain; charset=utf-8' });
      res.end('400 Bad Request');
      return;
    }

    if (normalizedBase !== '/') {
      if (pathname === '/' || pathname === normalizedBase) {
        res.writeHead(302, { Location: `${normalizedBase}/` });
        res.end();
        return;
      }
      if (!pathname.startsWith(`${normalizedBase}/`)) {
        await serveNotFound(res);
        return;
      }
      pathname = pathname.slice(normalizedBase.length);
    }

    const relPath = pathname === '/' ? 'index.html' : pathname.replace(/^\/+/, '');
    const candidate = path.resolve(resolvedRoot, relPath);

    // Prevent path traversal outside public root
    if (candidate !== resolvedRoot && !candidate.startsWith(`${resolvedRoot}${path.sep}`)) {
      res.writeHead(403, { 'Content-Type': 'text/plain; charset=utf-8' });
      res.end('403 Forbidden');
      return;
    }

    try {
      let target = candidate;
      const stat = await fs.stat(target);
      if (stat.isDirectory()) {
        target = path.join(target, 'index.html');
      }
      const data = await fs.readFile(target);
      const ext = path.extname(target).toLowerCase();
      res.writeHead(200, {
        'Content-Type': MIME_TYPES[ext] || 'application/octet-stream',
        'Cache-Control': 'no-cache',
        'X-Content-Type-Options': 'nosniff',
      });
      if (req.method === 'HEAD') {
        res.end();
      } else {
        res.end(data);
      }
    } catch {
      await serveNotFound(res);
    }
  });
}

export async function startDevServer({
  port = 4173,
  host = '127.0.0.1',
  basePath = '/dsh-Go',
  rootDir = DEFAULT_PUBLIC_DIR,
} = {}) {
  const server = createSiteServer({ rootDir, basePath });
  await new Promise((resolve, reject) => {
    server.once('error', reject);
    server.listen(port, host, () => {
      server.off('error', reject);
      resolve();
    });
  });
  const addr = server.address();
  const actualPort = typeof addr === 'object' && addr ? addr.port : port;
  const normalizedBase = normalizeBasePath(basePath);
  const url = `http://${host}:${actualPort}${normalizedBase === '/' ? '/' : `${normalizedBase}/`}`;
  return { server, port: actualPort, host, basePath: normalizedBase, url };
}

if (process.argv[1] && path.resolve(process.argv[1]) === __filename) {
  const args = process.argv.slice(2);
  let port = Number(process.env.PORT || 4173);
  let host = process.env.HOST || '127.0.0.1';
  let basePath = process.env.BASE_PATH || '/dsh-Go';

  for (let i = 0; i < args.length; i += 1) {
    if (args[i] === '--port' && args[i + 1]) port = Number(args[++i]);
    else if (args[i] === '--host' && args[i + 1]) host = args[++i];
    else if (args[i] === '--base' && args[i + 1]) basePath = args[++i];
  }

  const started = await startDevServer({ port, host, basePath });
  console.log(`[dsh-feather-site] Serving ${DEFAULT_PUBLIC_DIR} at ${started.url}`);
}
