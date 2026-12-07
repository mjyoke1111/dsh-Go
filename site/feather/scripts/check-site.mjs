#!/usr/bin/env node
/**
 * Automated validator for the DSH Feather static GitHub Pages website.
 *
 * Checks JS syntax, relative-path safety, strict CSP (including zero inline style
 * attributes), nested 404 <base href="/dsh-Go/">, zero external runtime resources,
 * zero em-dashes in copy, EN/ZH i18n parity (DOM text, aria-label, img alt, and
 * site-data.json), brand SVG byte parity, local asset existence, CSS motion hygiene,
 * and pubspec version sync.
 */

import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { fileURLToPath } from 'node:url';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const SITE_ROOT = path.resolve(__dirname, '..');
const PUBLIC_DIR = path.join(SITE_ROOT, 'public');
const REPO_ROOT = path.resolve(SITE_ROOT, '..', '..');

const args = new Set(process.argv.slice(2));
const skipVersionCheck = args.has('--skip-version-check');

const failures = [];
const warnings = [];
const passes = [];

function pass(label) {
  passes.push(label);
}

function fail(label) {
  failures.push(label);
}

function warn(label) {
  warnings.push(label);
}

function runCheck(fn) {
  const before = failures.length;
  let passMessage = null;
  try {
    passMessage = fn();
  } catch (err) {
    fail(`Unexpected check error: ${err.message}`);
  }
  if (failures.length === before && typeof passMessage === 'string' && passMessage.length > 0) {
    pass(passMessage);
  }
}

function readTextSafe(filePath, label) {
  if (!fs.existsSync(filePath)) {
    fail(`Missing required file: ${label}`);
    return null;
  }
  return fs.readFileSync(filePath, 'utf8');
}

function readBufferSafe(filePath, label) {
  if (!fs.existsSync(filePath)) {
    fail(`Missing required file: ${label}`);
    return null;
  }
  return fs.readFileSync(filePath);
}

// 1. Required public files exist
const requiredFiles = [
  '.nojekyll',
  'index.html',
  '404.html',
  'styles.css',
  'app.js',
  'site-data.json',
  'robots.txt',
  'sitemap.xml',
  'assets/dsh-feather.svg',
  'assets/favicon.svg',
  'assets/apple-touch-icon.png',
  'assets/banner.png',
  'assets/poster.png',
  'assets/logo.png',
  'assets/og-card.png',
  'assets/architecture.png',
];

runCheck(() => {
  for (const rel of requiredFiles) {
    const full = path.join(PUBLIC_DIR, rel);
    if (!fs.existsSync(full)) {
      fail(`Missing required public file: site/feather/public/${rel}`);
    }
  }
  return `All ${requiredFiles.length} required public files exist`;
});

// 2. JS syntax checks via node --check
runCheck(() => {
  const jsFiles = [
    path.join(PUBLIC_DIR, 'app.js'),
    path.join(SITE_ROOT, 'scripts', 'dev-server.mjs'),
    path.join(SITE_ROOT, 'scripts', 'check-site.mjs'),
    path.join(SITE_ROOT, 'tests', 'site.test.mjs'),
  ];
  for (const jsFile of jsFiles) {
    const rel = path.relative(REPO_ROOT, jsFile);
    if (!fs.existsSync(jsFile)) {
      fail(`Missing JS/MJS file for syntax check: ${rel}`);
      continue;
    }
    try {
      execFileSync(process.execPath, ['--check', jsFile], { stdio: 'pipe' });
    } catch (err) {
      fail(`Syntax error in ${rel}: ${err.stderr?.toString() || err.message}`);
    }
  }
  return 'All site JS/MJS files pass node --check';
});

const indexHtml = readTextSafe(path.join(PUBLIC_DIR, 'index.html'), 'site/feather/public/index.html');
const notFoundHtml = readTextSafe(path.join(PUBLIC_DIR, '404.html'), 'site/feather/public/404.html');
const stylesCss = readTextSafe(path.join(PUBLIC_DIR, 'styles.css'), 'site/feather/public/styles.css');
const appJs = readTextSafe(path.join(PUBLIC_DIR, 'app.js'), 'site/feather/public/app.js');
const siteDataRaw = readTextSafe(path.join(PUBLIC_DIR, 'site-data.json'), 'site/feather/public/site-data.json');

// 3. HTML checks (CSP, zero inline script/style/handlers, relative paths, asset existence, 404 <base>)
function auditHtml(name, html) {
  if (html === null) {
    fail(`${name}: unable to audit missing file`);
    return;
  }

  const cspMatch = html.match(/<meta\s+http-equiv="Content-Security-Policy"\s+content="([^"]+)"/i);
  if (!cspMatch) {
    fail(`${name}: missing Content-Security-Policy meta tag`);
  } else {
    const csp = cspMatch[1];
    if (csp.includes('unsafe-inline') || csp.includes('unsafe-eval')) {
      fail(`${name}: CSP must not allow unsafe-inline or unsafe-eval`);
    }
    if (!csp.includes("script-src 'self'") || !csp.includes("style-src 'self'")) {
      fail(`${name}: CSP must restrict script-src and style-src to 'self'`);
    }
    if (!csp.includes("base-uri 'self'")) {
      fail(`${name}: CSP must include base-uri 'self'`);
    }
  }

  // No inline <script> blocks (only <script ... src="./..."></script>)
  const scriptTags = [...html.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)];
  for (const [, attrs, body] of scriptTags) {
    if (body.trim().length > 0) {
      fail(`${name}: inline <script> body is forbidden`);
    }
    const srcMatch = attrs.match(/\bsrc="([^"]+)"/i);
    if (!srcMatch) {
      fail(`${name}: <script> missing src attribute`);
    } else if (!srcMatch[1].startsWith('./')) {
      fail(`${name}: <script src="${srcMatch[1]}"> must use relative ./ path`);
    }
  }

  if (/<style\b/i.test(html)) {
    fail(`${name}: inline <style> block is forbidden`);
  }

  if (/\sstyle\s*=/i.test(html)) {
    fail(`${name}: inline style attribute violates strict style-src 'self' CSP`);
  }

  if (/\son[a-z]+\s*=/i.test(html)) {
    fail(`${name}: inline event handler attribute is forbidden`);
  }

  // Runtime asset URLs must be relative ./ and exist on disk
  const assetRefs = [
    ...html.matchAll(/<link\b[^>]*\bhref="([^"]+)"/gi),
    ...html.matchAll(/<img\b[^>]*\bsrc="([^"]+)"/gi),
    ...html.matchAll(/<script\b[^>]*\bsrc="([^"]+)"/gi),
  ].map((m) => m[1]);

  for (const ref of assetRefs) {
    if (!ref.startsWith('./')) {
      fail(`${name}: asset URL "${ref}" must be relative (starting with ./) for /dsh-Go/ subpath safety`);
      continue;
    }
    const localPath = path.resolve(PUBLIC_DIR, ref);
    if (!fs.existsSync(localPath)) {
      fail(`${name}: referenced asset "${ref}" does not exist on disk`);
    }
  }

  // Zero decorative eyebrow/kicker classes
  if (/\bclass="[^"]*\b(eyebrow|kicker)\b/i.test(html)) {
    fail(`${name}: decorative eyebrow/kicker class found`);
  }
}

runCheck(() => {
  auditHtml('index.html', indexHtml);
  auditHtml('404.html', notFoundHtml);

  if (notFoundHtml !== null) {
    const baseIdx = notFoundHtml.indexOf('<base href="/dsh-Go/">');
    const cssIdx = notFoundHtml.indexOf('./styles.css');
    if (baseIdx === -1) {
      fail('404.html: missing <base href="/dsh-Go/"> for nested subpath recovery');
    } else if (cssIdx !== -1 && baseIdx > cssIdx) {
      fail('404.html: <base href="/dsh-Go/"> must appear before ./styles.css');
    }
  }

  if (indexHtml !== null) {
    const benchSection = indexHtml.match(/<ul\s+class="bench-list"\s+id="bench-bars"[^>]*>([\s\S]*?)<\/ul>/i);
    if (!benchSection || !/<li\s+class="bench-item"/i.test(benchSection[1])) {
      fail('index.html: #bench-bars must pre-render static default benchmark bars');
    }
  }

  return 'index.html and 404.html pass strict CSP, inline-style, base-href, relative-path, and local asset checks';
});

// 4. Generic external runtime resource checks across HTML, CSS, and JS
runCheck(() => {
  const htmlExternalPatterns = [
    { desc: 'external <script src>', re: /<script\b[^>]*\bsrc\s*=\s*["']\s*(?:https?:)?\/\//i },
    { desc: 'external <link href>', re: /<link\b[^>]*\bhref\s*=\s*["']\s*(?:https?:)?\/\//i },
    { desc: 'external <img src>', re: /<img\b[^>]*\bsrc\s*=\s*["']\s*(?:https?:)?\/\//i },
    { desc: 'external <iframe src>', re: /<iframe\b[^>]*\bsrc\s*=\s*["']\s*(?:https?:)?\/\//i },
    { desc: 'external <source src/srcset>', re: /<source\b[^>]*\bsrc(?:set)?\s*=\s*["']\s*(?:https?:)?\/\//i },
  ];

  for (const [label, content] of [
    ['index.html', indexHtml],
    ['404.html', notFoundHtml],
  ]) {
    if (content === null) {
      fail(`${label}: missing file during external resource check`);
      continue;
    }
    for (const { desc, re } of htmlExternalPatterns) {
      if (re.test(content)) {
        fail(`${label}: forbidden ${desc} detected`);
      }
    }
  }

  if (stylesCss === null) {
    fail('styles.css: missing file during external resource check');
  } else {
    if (/url\(\s*["']?\s*(?:https?:)?\/\//i.test(stylesCss)) {
      fail('styles.css: forbidden external url(http...) resource detected');
    }
    if (/@import\b/i.test(stylesCss)) {
      fail('styles.css: forbidden @import rule detected');
    }
  }

  if (appJs === null) {
    fail('app.js: missing file during external resource check');
  }

  const forbiddenCdnPatterns = [
    /fonts\.googleapis\.com/i,
    /fonts\.gstatic\.com/i,
    /cdn\.jsdelivr\.net/i,
    /unpkg\.com/i,
    /cdnjs\.cloudflare\.com/i,
    /googletagmanager\.com/i,
    /google-analytics\.com/i,
  ];
  for (const [label, content] of [
    ['index.html', indexHtml],
    ['404.html', notFoundHtml],
    ['styles.css', stylesCss],
    ['app.js', appJs],
  ]) {
    if (content === null) continue;
    for (const pat of forbiddenCdnPatterns) {
      if (pat.test(content)) {
        fail(`${label}: forbidden external CDN or tracker URL matched ${pat}`);
      }
    }
  }

  return 'Zero external runtime resources, CSS @imports, CDNs, or analytics URLs detected';
});

// 5. Zero em-dashes or spaced en-dashes in copy
runCheck(() => {
  for (const [label, content] of [
    ['index.html', indexHtml],
    ['404.html', notFoundHtml],
    ['app.js', appJs],
    ['site-data.json', siteDataRaw],
  ]) {
    if (content === null) {
      fail(`${label}: missing file during typography check`);
      continue;
    }
    if (content.includes('\u2014')) {
      fail(`${label}: contains forbidden em-dash (U+2014)`);
    }
    if (content.includes(' \u2013 ')) {
      fail(`${label}: contains forbidden spaced en-dash (U+2013)`);
    }
  }
  return 'Zero em-dashes or spaced en-dashes in site copy';
});

// 6. CSS hygiene (zero transition: all, honors prefers-reduced-motion, 320px responsive header rules)
runCheck(() => {
  if (stylesCss === null) {
    fail('styles.css: missing file during CSS hygiene check');
    return null;
  }
  if (/transition\s*:\s*all\b/i.test(stylesCss)) {
    fail('styles.css: transition: all is forbidden');
  }
  if (!stylesCss.includes('prefers-reduced-motion: reduce')) {
    fail('styles.css: missing @media (prefers-reduced-motion: reduce)');
  }
  if (!/@media\s*\(max-width:\s*440px\)/i.test(stylesCss)) {
    fail('styles.css: missing @media (max-width: 440px) responsive header rules');
  }
  return 'styles.css passes transition, reduced-motion, and mobile breakpoint hygiene';
});

// 7. EN/ZH i18n key parity & index.html text/aria/alt coverage
function extractI18nObject(jsSource) {
  const match = jsSource.match(/const I18N = (\{[\s\S]*?\n  \});/);
  if (!match) {
    throw new Error('Could not locate I18N dictionary in app.js');
  }
  return vm.runInNewContext(`(${match[1]})`);
}

function flattenKeys(obj, prefix = '') {
  const out = [];
  for (const [k, v] of Object.entries(obj)) {
    const key = prefix ? `${prefix}.${k}` : k;
    if (v && typeof v === 'object' && !Array.isArray(v)) {
      out.push(...flattenKeys(v, key));
    } else {
      out.push(key);
    }
  }
  return out.sort();
}

runCheck(() => {
  if (appJs === null || indexHtml === null) {
    fail('Cannot audit i18n parity without app.js and index.html');
    return null;
  }

  const i18n = extractI18nObject(appJs);
  const enKeys = flattenKeys(i18n.en || {});
  const zhKeys = flattenKeys(i18n.zh || {});

  const missingInZh = enKeys.filter((k) => !zhKeys.includes(k));
  const missingInEn = zhKeys.filter((k) => !enKeys.includes(k));
  if (missingInZh.length > 0) {
    fail(`app.js I18N missing ZH keys: ${missingInZh.join(', ')}`);
  }
  if (missingInEn.length > 0) {
    fail(`app.js I18N missing EN keys: ${missingInEn.join(', ')}`);
  }

  const textKeys = [...indexHtml.matchAll(/data-i18n="([^"]+)"/g)].map((m) => m[1]);
  const ariaKeys = [...indexHtml.matchAll(/data-i18n-aria="([^"]+)"/g)].map((m) => m[1]);
  const altKeys = [...indexHtml.matchAll(/data-i18n-alt="([^"]+)"/g)].map((m) => m[1]);

  for (const [attr, keys] of [
    ['data-i18n', textKeys],
    ['data-i18n-aria', ariaKeys],
    ['data-i18n-alt', altKeys],
  ]) {
    for (const k of keys) {
      if (typeof i18n.en?.[k] !== 'string' || i18n.en[k].trim().length === 0) {
        fail(`index.html ${attr}="${k}" missing non-empty EN key`);
      }
      if (typeof i18n.zh?.[k] !== 'string' || i18n.zh[k].trim().length === 0) {
        fail(`index.html ${attr}="${k}" missing non-empty ZH key`);
      }
    }
  }

  // Every aria-label attribute in index.html must have a data-i18n-aria binding
  const ariaTags = [...indexHtml.matchAll(/<[a-z][^>]*\baria-label="([^"]+)"[^>]*>/gi)];
  for (const [tag, labelVal] of ariaTags) {
    if (!/\bdata-i18n-aria="[^"]+"/i.test(tag)) {
      fail(`index.html element with aria-label="${labelVal}" is missing data-i18n-aria`);
    }
  }

  // Every non-empty <img alt="..."> in index.html must have a data-i18n-alt binding
  const imgTags = [...indexHtml.matchAll(/<img\b[^>]*>/gi)];
  for (const [tag] of imgTags) {
    const altMatch = tag.match(/\balt="([^"]*)"/i);
    if (!altMatch) {
      fail(`index.html <img> missing alt attribute: ${tag.slice(0, 80)}`);
      continue;
    }
    if (altMatch[1].trim().length > 0 && !/\bdata-i18n-alt="[^"]+"/i.test(tag)) {
      fail(`index.html <img> with non-empty alt is missing data-i18n-alt: "${altMatch[1].slice(0, 60)}"`);
    }
  }

  return `EN/ZH i18n parity verified (${enKeys.length} keys, ${textKeys.length} text, ${ariaKeys.length} aria, ${altKeys.length} alt bindings)`;
});

// 8. Byte-identical parity of dsh-feather.svg with feather/assets/brand/dsh_feather.svg
runCheck(() => {
  const srcBrandSvg = path.join(REPO_ROOT, 'feather', 'assets', 'brand', 'dsh_feather.svg');
  const siteBrandSvg = path.join(PUBLIC_DIR, 'assets', 'dsh-feather.svg');
  const a = readBufferSafe(srcBrandSvg, 'feather/assets/brand/dsh_feather.svg');
  const b = readBufferSafe(siteBrandSvg, 'site/feather/public/assets/dsh-feather.svg');
  if (a === null || b === null) return null;
  if (!a.equals(b)) {
    fail('site/feather/public/assets/dsh-feather.svg is not byte-identical to feather/assets/brand/dsh_feather.svg');
    return null;
  }
  return `dsh-feather.svg byte-identical parity verified (${b.length} B)`;
});

// 9. site-data.json schema, EN/ZH localization parity, & feather/pubspec.yaml version check
function isLocalizedPair(val) {
  return (
    val !== null &&
    typeof val === 'object' &&
    !Array.isArray(val) &&
    typeof val.en === 'string' &&
    val.en.trim().length > 0 &&
    typeof val.zh === 'string' &&
    val.zh.trim().length > 0
  );
}

function auditLocalizedObjects(node, jsonPath) {
  if (!node || typeof node !== 'object') return;
  if (Array.isArray(node)) {
    node.forEach((item, idx) => auditLocalizedObjects(item, `${jsonPath}[${idx}]`));
    return;
  }
  const hasEn = Object.prototype.hasOwnProperty.call(node, 'en');
  const hasZh = Object.prototype.hasOwnProperty.call(node, 'zh');
  if (hasEn || hasZh) {
    if (!isLocalizedPair(node)) {
      fail(`site-data.json ${jsonPath}: incomplete EN/ZH localization object`);
    }
    return;
  }
  for (const [k, v] of Object.entries(node)) {
    auditLocalizedObjects(v, `${jsonPath}.${k}`);
  }
}

runCheck(() => {
  if (siteDataRaw === null) {
    fail('site-data.json: missing file');
    return null;
  }

  let siteData;
  try {
    siteData = JSON.parse(siteDataRaw);
  } catch (err) {
    fail(`Invalid site-data.json: ${err.message}`);
    return null;
  }

  auditLocalizedObjects(siteData, '$');

  const expectedPlatforms = ['android', 'linux', 'macos', 'windows', 'ios'];
  const localizedPlatformFields = [
    'label',
    'arch',
    'ctaLabel',
    'summary',
    'credentialStore',
    'localEngine',
    'cryptoEngine',
  ];
  const sha256HexRe = /^[a-f0-9]{64}$/i;

  for (const id of expectedPlatforms) {
    const p = siteData.platforms?.[id];
    if (!p) {
      fail(`site-data.json missing platform "${id}"`);
      continue;
    }
    for (const field of localizedPlatformFields) {
      if (!isLocalizedPair(p[field])) {
        fail(`site-data.json platforms.${id}.${field} must be a non-empty { en, zh } object`);
      }
    }
    if (p.distribution === 'source') {
      for (const field of ['artifactName', 'sizeLabel', 'sha256']) {
        if (!isLocalizedPair(p[field])) {
          fail(`site-data.json platforms.${id}.${field} (source platform) must be localized { en, zh }`);
        }
      }
    } else {
      if (!(typeof p.artifactName === 'string' && p.artifactName.trim().length > 0) && !isLocalizedPair(p.artifactName)) {
        fail(`site-data.json platforms.${id}.artifactName must be a non-empty string or { en, zh }`);
      }
      if (!(typeof p.sizeLabel === 'string' && p.sizeLabel.trim().length > 0) && !isLocalizedPair(p.sizeLabel)) {
        fail(`site-data.json platforms.${id}.sizeLabel must be a non-empty string or { en, zh }`);
      }
      const isHexDigest = typeof p.sha256 === 'string' && sha256HexRe.test(p.sha256);
      if (!isHexDigest && !isLocalizedPair(p.sha256)) {
        fail(`site-data.json platforms.${id}.sha256 placeholder must be localized { en, zh } until synced with a 64-hex digest`);
      }
    }
  }

  if (!Array.isArray(siteData.benchmarks) || siteData.benchmarks.length < 5) {
    fail('site-data.json must define at least 5 benchmark workloads');
  } else {
    for (const b of siteData.benchmarks) {
      for (const field of ['label', 'headline', 'methodology']) {
        if (!isLocalizedPair(b[field])) {
          fail(`site-data.json benchmark "${b.id || 'unknown'}".${field} must be a non-empty { en, zh } object`);
        }
      }
      if (!Array.isArray(b.entries) || b.entries.length < 2) {
        fail(`site-data.json benchmark "${b.id || 'unknown'}" must have at least 2 entries`);
      } else {
        for (const entry of b.entries) {
          if (!isLocalizedPair(entry.label)) {
            fail(`site-data.json benchmark "${b.id}".entries label must be a non-empty { en, zh } object`);
          }
          if (typeof entry.value !== 'number' || !(entry.value > 0)) {
            fail(`site-data.json benchmark "${b.id}".entries value must be a positive number`);
          }
        }
      }
    }
  }

  const pubspecPath = path.join(REPO_ROOT, 'feather', 'pubspec.yaml');
  const pubspecText = readTextSafe(pubspecPath, 'feather/pubspec.yaml');
  if (pubspecText === null) return null;

  const pubVersionMatch = pubspecText.match(/^version:\s*([0-9]+\.[0-9]+\.[0-9]+)/m);
  const pubspecVersion = pubVersionMatch ? pubVersionMatch[1] : null;

  if (!pubspecVersion) {
    fail('Could not parse version from feather/pubspec.yaml');
  } else if (skipVersionCheck) {
    warn(
      `Skipped version sync check (--skip-version-check): site-data.json=${siteData.version}, feather/pubspec.yaml=${pubspecVersion}`,
    );
  } else if (siteData.version !== pubspecVersion) {
    fail(
      `Version mismatch: site-data.json (${siteData.version}) != feather/pubspec.yaml (${pubspecVersion}). ` +
        'Bump feather/pubspec.yaml or pass --skip-version-check during pre-release staging.',
    );
  }

  return `site-data.json EN/ZH parity, schema, and version sync verified (${siteData.version})`;
});

for (const msg of passes) console.log(`[PASS] ${msg}`);
for (const msg of warnings) console.warn(`[WARN] ${msg}`);
for (const msg of failures) console.error(`[FAIL] ${msg}`);

if (failures.length > 0) {
  console.error(`\nSite check failed with ${failures.length} issue(s).`);
  process.exit(1);
}

console.log(`\nSite check passed (${passes.length} checks, ${warnings.length} warning(s)).`);
