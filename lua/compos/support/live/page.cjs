// The published Compos UI owns modes, keymaps, effects and layouts. Only
// the M-x affordance is specific to Compos. No Scheme comes from the page.
'use strict';

function localURL(value) {
  if (typeof value !== 'string' ||
      !/^http:\/\/(?:127\.0\.0\.1|localhost|\[::1\]):[1-9][0-9]{0,4}\/?$/.test(value)) {
    throw Error('The Compos editor must use a loopback HTTP endpoint');
  }
  return new URL(value).origin;
}

function dimensions(m) {
  const { width, height } = m;
  if (!Number.isInteger(width) || width < 320 || width > 2560 ||
      !Number.isInteger(height) || height < 200 || height > 1600) {
    throw Error('Invalid Compos viewport');
  }
  return { width, height };
}

function commandName(name) {
  if (typeof name !== 'string' || !name || name.length > 240 || /[\s\u0000-\u001f\u007f]/.test(name)) {
    throw Error('Use an exact Compos command name');
  }
  return name;
}

// Called inside the visible document. Dispatch one native paste atomically.
// Reading or replacing the user's system clipboard is unnecessary.
function paste(element, text) {
  if (!element.isConnected) return false;
  const data = new DataTransfer();
  data.setData('text/plain', text);
  return !element.dispatchEvent(new ClipboardEvent('paste', {
    bubbles: true, cancelable: true, clipboardData: data
  }));
}

async function command(page, name, current) {
  commandName(name);
  if (await page.locator('.mb-panel, .transient-panel, .which-key').count()) {
    throw Error('Finish the current Compos prompt first');
  }
  if (!current()) return;
  await page.keyboard.press('Alt+x');
  const prompt = page.locator('.mb-panel[aria-label^="M-x"]');
  try {
    await prompt.waitFor({ state: 'visible', timeout: 3000 });
  } catch {
    throw Error('Compos did not open M-x. No command was entered');
  }
  if (!current()) return;
  if (!await prompt.evaluate(paste, name)) throw Error('M-x did not accept the command name');
  // Never press Return into a fuzzy match or an editor. Select exactly one
  // matching native row, in this prompt, in a single DOM operation.
  const match = page.locator('.mb-panel[aria-label^="M-x"] [phx-click="mb_pick"]');
  try {
    await page.waitForFunction((value) =>
      [...document.querySelectorAll('.mb-panel[aria-label^="M-x"] [phx-click="mb_pick"]')]
        .some(row => row.getAttribute('phx-value-label') === value && row.getClientRects().length),
      name, { timeout: 3000 });
  } catch {
    throw Error('No exact M-x match. Check the name, package or mode. Escape cancels');
  }
  if (!current()) return;
  const picked = await match.evaluateAll((rows, value) => {
    const targets = rows.filter(row => row.getAttribute('phx-value-label') === value &&
      row.isConnected && row.getClientRects().length);
    if (targets.length !== 1) return false;
    targets[0].click();
    return true;
  }, name);
  if (!picked) throw Error('Compos selection changed. No command sent');
  // Slow Scheme commands can keep the dialog up until their first render.
  // A timeout here is indeterminate, so never reissue the command.
  try {
    await prompt.waitFor({ state: 'hidden', timeout: 15000 });
  } catch {
    throw Error('Command sent. Still waiting on Compos. Check the screen before retrying');
  }
}

const describe = require('./readable.cjs');

async function input(page, m) {
  if (m.type === 'mouse') {
    if (![m.x, m.y].every(x => Number.isFinite(x) && x >= 0 && x <= 1)) return;
    const { width, height } = page.viewportSize();
    const x = Math.min(width - 1, Math.floor(m.x * width));
    const y = Math.min(height - 1, Math.floor(m.y * height));
    const button = ['middle', 'right'].includes(m.button) ? m.button : 'left';
    const clickCount = [2, 3, 4].includes(m.count) ? m.count : 1;
    await page.mouse.move(x, y);
    if (m.action === 'wheel') return page.mouse.wheel(m.dx || 0, m.dy || 0);
    if (m.action === 'down' || m.action === 'click') await page.mouse.down({ button, clickCount });
    if (m.action === 'up' || m.action === 'click') await page.mouse.up({ button, clickCount });
  } else if (m.type === 'key') {
    await page.keyboard.press(m.key);
  } else if (m.type === 'text') {
    await page.keyboard.insertText(m.text);
  } else if (m.type === 'paste') {
    if (!await page.locator('#editor').evaluate(paste, m.text)) {
      throw Error('The active Compos pane did not accept paste');
    }
  }
}

module.exports = { localURL, dimensions, commandName, command, describe, input };
