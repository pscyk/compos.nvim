// Private session over stdio. No HTTP listener, saved profile or desktop port.
// The browser owns reconnecting its one LiveView. Never replay user actions.
'use strict';
const { createInterface } = require('node:readline');
const { localURL, dimensions, command, describe, input } = require('./page.cjs');

const out = data => process.stdout.write(JSON.stringify(data) + '\n');
const note = message => out({ type: 'notice', message });
const message = e => String(e?.message || e).split('\n')[0].slice(0, 240);
const parent = process.ppid;
let browser, page, cdp, closed = false, started = false, streaming = false;
let visible = false, epoch = 0, graphical = false, ready = false, identity;
let seq = 0, ack = 0, token = 0, pending = 0, tick, latest, previous, status;
let blocking = true, request = 0, connection = 0;
const buttons = new Set();

function connected(online) {
  if (status === online) return;
  status = online;
  if (!online) connection++;
  // An identical view is still the first usable frame after a reconnect.
  previous = latest = null;
  out({ type: 'connection', online, epoch });
}

async function shutdown(reason) {
  if (closed) return;
  closed = true;
  if (reason) out({ type: 'error', message: reason });
  const finish = () => process.exit(reason ? 1 : 0);
  setTimeout(finish, 2000).unref();
  await browser?.close().catch(() => {});
  finish();
}

function link(value) {
  if (typeof value !== 'string' || value.length > 4096 || !/^https?:\/\//i.test(value)) return;
  const u = new URL(value);
  if (!u.username && !u.password) out({ type: 'link', url: u.href });
}

// Each tick sends at most one frame and will not send another until Neovim
// consumes it. Even a busy animation or a blocked editor uses bounded space.
async function render() {
  if (closed || !ready || !visible || streaming || ack) return;
  streaming = true;
  const gen = epoch, serial = token;
  try {
    const state = await page.evaluate(describe);
    if (gen !== epoch || !visible || serial !== token) return;
    if (state.online && state.id !== identity) return shutdown('Compos frame changed. Reopen the app');
    connected(state.online);
    if (!state.online) return;
    let png;
    if (graphical) {
      if (latest === undefined && previous) return;
      png = latest || (await cdp.send('Page.captureScreenshot', { format: 'png' })).data;
      latest = undefined;
    }
    if (gen !== epoch || !visible || closed || serial !== token) return;
    const key = png || state.text;
    if (key === previous) return;
    previous = key;
    const { width, height } = page.viewportSize();
    ack = ++seq;
    out({ type: 'frame', seq, epoch, request, width, height, png, ...state, busy: blocking });
  } catch {
    if (page.isClosed()) return shutdown('Compos page closed');
    if (visible && gen === epoch && serial === token) connected(false);
  } finally {
    streaming = false;
  }
}

async function view(m) {
  const gen = m.epoch;
  if (gen !== epoch || closed) return;
  clearInterval(tick);
  if (graphical) await cdp.send('Page.stopScreencast').catch(() => {});
  graphical = false;
  for (const button of buttons) await page.mouse.up({ button }).catch(() => {});
  buttons.clear();
  if (m.type === 'hide') return;
  const size = dimensions(m);
  await page.setViewportSize(size);
  if (gen !== epoch || closed) return;
  graphical = m.graphics === true;
  if (graphical) {
    await cdp.send('Page.startScreencast', { format: 'png', everyNthFrame: 1 });
  }
  if (gen !== epoch || closed) return;
  visible = true;
  status = undefined;
  latest = null;
  tick = setInterval(render, graphical ? 115 : 250);
  await render();
}

async function launch(m) {
  const origin = localURL(m.url);
  const { chromium } = require(process.argv[2]);
  try {
    browser = await chromium.launch({
      headless: true, chromiumSandbox: true, timeout: 18000,
      ...(m.executable ? { executablePath: m.executable } : {})
    });
  } catch (e) {
    throw Error('Could not start Chromium. See :checkhealth compos and :ComposLiveInstall. ' + message(e));
  }
  if (closed) return browser.close();
  browser.on('disconnected', () => shutdown('Live browser disconnected'));
  const context = await browser.newContext({
    viewport: dimensions(m), colorScheme: m.dark ? 'dark' : 'light',
    acceptDownloads: false, serviceWorkers: 'block'
  });
  page = await context.newPage();
  page.setDefaultTimeout(5000);
  // Only the local editor can be the top-level page. A link in an app is
  // offered to the user in Neovim, never opened in their foreground browser.
  await context.route('**/*', route => {
    const r = route.request();
    if (r.isNavigationRequest()) {
      let frame;
      try { frame = r.frame(); } catch { /* first navigation in a popup */ }
      if (!frame || (frame.parentFrame() === null &&
          (frame !== page.mainFrame() || new URL(r.url()).origin !== origin))) {
        link(r.url());
        return route.abort();
      }
    }
    return route.continue();
  });
  context.on('page', p => { if (p !== page) p.close().catch(() => {}); });
  page.on('close', () => shutdown('Compos page closed'));
  page.on('dialog', dialog => {
    note('Browser dialog dismissed. Use desktop Compos for browser-native dialogs');
    dialog.dismiss().catch(() => {});
  });
  page.on('download', dl => { dl.cancel().catch(() => {}); note('Use desktop Compos to download files'); });
  await page.goto(origin + '/', { waitUntil: 'domcontentloaded', timeout: 12000 });
  await page.waitForSelector('.phx-connected #editor[data-frame]', { timeout: 15000 });
  identity = await page.locator('#editor').getAttribute('data-frame');
  if (!identity || new URL(page.url()).origin !== origin) throw Error('Missing local Compos frame');
  // Outline only the active pane. Keep layout and mouse coordinates unchanged.
  await page.addStyleTag({ content:
    '#editor .window.active { outline: 2px solid var(--accent-fg, currentColor); outline-offset: -2px; }'
  });
  cdp = await context.newCDPSession(page);
  cdp.on('Page.screencastFrame', f => {
    cdp.send('Page.screencastFrameAck', { sessionId: f.sessionId }).catch(() => {});
    if (!visible || !graphical || closed) return;
    const size = page.viewportSize();
    if (f.metadata.deviceWidth === size.width && f.metadata.deviceHeight === size.height) latest = f.data;
  });
  ready = true;
  await view(m);
  const fresh = () => status && visible && m.epoch === epoch && !closed && connection === m.connection;
  try {
    // New, ungrouped frames start as one leaf. Without the second pane a
    // preview can replace its list. Never retile an existing group.
    if (m.layout && m.layout !== 'keep' && fresh() && await page.evaluate(() =>
      !document.querySelector('.ml-group-name') && document.querySelectorAll('.window[data-buffer]').length === 1
    )) {
      await command(page, m.layout === 'columns' ? 'window-layout-columns' : 'window-layout-halves', fresh);
    }
    if (m.name && fresh()) await command(page, m.name, fresh);
  } catch (e) {
    note(message(e));
  } finally {
    blocking = false;
    previous = null;
    latest = null;
    token++;
    await render();
  }
}

async function run(m) {
  if (closed) return;
  if (m.type === 'init') return launch(m);
  if (m.type === 'command') request = m.request;
  if (m.epoch !== epoch) return;
  if (m.type === 'view' || m.type === 'hide') return view(m);
  if (!visible || !ready || !status || m.connection !== connection) {
    previous = latest = null;
    return;
  }
  const current = () => visible && epoch === m.epoch && !closed && status && m.connection === connection;
  const online = await page.evaluate(id =>
    document.querySelector('.phx-connected #editor')?.dataset.frame === id, identity);
  if (!online && current()) connected(false);
  if (!online || !current()) {
    previous = latest = null;
    return note('Input cancelled during a change of frame');
  }
  if (m.type === 'command') {
    blocking = true;
    try {
      await command(page, m.name, current);
    } finally {
      blocking = false;
      token++;
      previous = null;
      latest = null;
    }
  } else {
    if (m.type === 'mouse') {
      if (!graphical) return;
      if (m.action === 'down') buttons.add(m.button);
      if (m.action === 'up') buttons.delete(m.button);
    }
    await input(page, m);
  }
}

let queue = Promise.resolve();
const lines = createInterface({ input: process.stdin, crlfDelay: Infinity });
lines.on('line', line => {
  if (closed) return;
  if (Buffer.byteLength(line) > 1024 * 1024) return note('Input exceeds 1 MiB');
  let m;
  try { m = JSON.parse(line); } catch { return shutdown('Invalid LiveView request'); }
  if (m.type === 'quit') return shutdown();
  if (m.type === 'ack') {
    if (ack === m.seq) ack = 0;
    return;
  }
  if (!started) {
    if (m.type !== 'init') return shutdown('Missing LiveView startup');
    started = true;
    epoch = m.epoch;
  } else if (m.type === 'init') return shutdown('Repeated LiveView startup');
  if (m.type === 'hide' || m.type === 'view') {
    if (m.epoch <= epoch) return;
    epoch = m.epoch;
    visible = false;
    previous = latest = null;
    token++;
    ack = 0;
  } else if (m.type !== 'init' && (blocking || !visible || !status)) {
    if (m.type === 'command') {
      request = m.request;
      previous = latest = null;
      note('Command cancelled while the frame was unavailable');
    }
    return;
  }
  if (pending >= 512) return shutdown('Input queue full. Reopen Compos and check the last action');
  m.connection = connection;
  pending++;
  queue = queue.then(() => run(m)).catch(e => {
    if (['init', 'view', 'hide'].includes(m.type)) return shutdown(message(e));
    note(message(e));
  }).finally(() => { pending--; });
});
lines.on('close', () => shutdown());
process.on('SIGTERM', () => shutdown());
process.on('SIGINT', () => shutdown());
process.stdout.on('error', () => shutdown());
setInterval(() => { if (process.ppid !== parent) shutdown(); }, 1000).unref();
