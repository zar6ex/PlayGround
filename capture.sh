#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$PROJECT_DIR"
: "${CAPTURE_URL:?Set CAPTURE_URL to the exact preview URL}"
: "${CAPTURE_DIR:?Set CAPTURE_DIR to the evidence output directory}"
/usr/bin/time -p mkdir -p "$CAPTURE_DIR"

/usr/bin/time -p node <<'NODE'
const { createRequire } = require('node:module');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { performance } = require('node:perf_hooks');
const runtime = join(process.env.HOME, '.local/share/omgithub-playwright');
const requireFromRuntime = createRequire(join(runtime, 'package.json'));
const { chromium } = requireFromRuntime('playwright');
const config = JSON.parse(readFileSync(join(runtime, process.platform === 'darwin' ? 'metal.json' : 'linux.json'), 'utf8'));
if (process.platform === 'linux') process.env.DISPLAY ||= ':' + readFileSync(join(runtime, 'display'), 'utf8').trim();
const url = process.env.CAPTURE_URL;
const output = process.env.CAPTURE_DIR;
const transient = error => Object.assign(error, { exitCode: 75 });
let browser;
(async () => {
  const launchAt = performance.now();
  try { browser = await chromium.launch({ ...config.browser.launchOptions, timeout: 30000 }); }
  catch (error) { throw transient(error); }
  console.log(`timing browser-launch ${(performance.now()-launchAt).toFixed(0)}ms`);
  for (const [name, width, height] of [['desktop', 1280, 800], ['mobile', 390, 844]]) {
    const page = await browser.newPage({ viewport: { width, height }, deviceScaleFactor: 1 });
    page.setDefaultTimeout(30000);
    const defects = [];
    const targetOrigin = new URL(url).origin;
    page.on('pageerror', error => defects.push(`JavaScript error: ${error.message}`));
    page.on('response', response => {
      try { if (response.status() >= 400 && new URL(response.url()).origin === targetOrigin) defects.push(`HTTP ${response.status()} for ${response.url()}`); } catch {}
    });
    const navAt = performance.now();
    let response;
    try { response = await page.goto(url, { waitUntil: 'load', timeout: 45000 }); }
    catch (error) { await page.close().catch(()=>{}); throw transient(error); }
    console.log(`timing ${name}-navigation ${(performance.now()-navAt).toFixed(0)}ms (${response?.status() ?? 'no response'})`);
    if (!response?.ok()) {
      const status = response?.status();
      await page.close().catch(()=>{});
      throw Object.assign(new Error(`Preview returned HTTP ${status ?? 'no response'} at ${url}`), { exitCode: !status || [408,429,500,502,503,504].includes(status) ? 75 : 1 });
    }
    try {
      await page.locator('body').waitFor({ state: 'visible' });
      await page.waitForFunction(() => document.readyState === 'complete' && document.body && document.body.innerText.trim().length > 20);
      await page.waitForFunction(() => document.fonts.status === 'loaded');
      await page.locator('canvas').waitFor({ state: 'visible' });
      await page.waitForTimeout(500);
    } catch (error) {
      await page.close().catch(()=>{});
      throw Object.assign(new Error(`Rendered content did not become ready (${name}): ${error.message}`), { exitCode: 1 });
    }
    if (defects.length) {
      await page.close().catch(()=>{});
      throw new Error(`Rendering defects in ${name}: ${defects.join('; ')}`);
    }
    const shotAt = performance.now();
    try { await page.screenshot({ path: join(output, `final-${name}.png`), fullPage: true, timeout: 30000 }); }
    catch (error) {
      await page.close().catch(()=>{});
      if (!browser.isConnected()) throw transient(error);
      throw error;
    }
    console.log(`timing ${name}-screenshot ${(performance.now()-shotAt).toFixed(0)}ms`);
    await page.close();
  }
})().catch(error => { console.error(error); process.exitCode = error.exitCode || 1; }).finally(async () => {
  if (browser) {
    const closeAt = performance.now();
    try { await browser.close(); console.log(`timing browser-close ${(performance.now()-closeAt).toFixed(0)}ms`); }
    catch (error) { console.error(error); process.exitCode ||= 75; }
  }
});
NODE
