// Run with node --test tests/live_protocol.cjs. Browser-backed tests use the
// explicitly supplied Playwright runtime and a loopback-only synthetic page.
'use strict';
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { spawn } = require('node:child_process');
const { once } = require('node:events');
const { createServer } = require('node:http');
const { createInterface } = require('node:readline');
const { localURL, dimensions, commandName } = require('../lua/compos/support/live/page.cjs');

test('only local editor origins and individual command names', () => {
  assert.equal(localURL('http://localhost:4004/'), 'http://localhost:4004');
  assert.equal(localURL('http://[::1]:4004'), 'http://[::1]:4004');
  for (const url of ['http://other:4004', 'http://localhost:4004/path', 'http://localhost:4004@other:4004',
    'http://localhost:4004?buffer=secret', 'http://127.0.0.1:99999']) {
    assert.throws(() => localURL(url));
  }
  assert.equal(commandName('operations-preview'), 'operations-preview');
  for (const name of ['', 'a\nb', 'x y', 'x'.repeat(241)]) assert.throws(() => commandName(name));
  for (const width of [0, 319, 1024.1, 2561, Infinity]) assert.throws(() => dimensions({width, height: 900}));
});

const runtime = process.env.COMPOS_TEST_PLAYWRIGHT;
for (const graphics of [false, true]) {
  test('repaint unchanged ' + (graphics ? 'PNG' : 'text') + ' after reconnect', {
    skip: !runtime, timeout: 30000
  }, async t => {
    const server = createServer((req, res) => {
      res.writeHead(200, { 'Content-Type': 'text/html' });
      res.end(`<!doctype html><div class="phx-connected"><main id="editor" data-frame="f-test">
        <article class="window active" data-buffer="Demo">Ready
          <button onclick="this.innerText='clicked'" style="position:fixed;left:35%;top:35%;width:30%;height:30%">Go</button>
        </article>
        </main></div>
        <script>
          const p = document.querySelector('.phx-connected');
          addEventListener('keydown', e => {
            if (e.key === 'd') {
              p.className = 'phx-error';
              setTimeout(() => p.className = 'phx-connected', 950);
            }
            if (e.key === 'x') p.innerText = 'unwanted key';
          });
        </script>`);
    });
    server.listen(0, '127.0.0.1');
    await once(server, 'listening');
    t.after(() => { server.closeAllConnections(); server.close(); });
    const child = spawn(process.execPath, [require.resolve('../lua/compos/support/live/client.cjs'), runtime],
      {stdio: ['pipe','pipe','inherit']});
    t.after(() => { if (child.exitCode === null) child.kill(); });
    const send = m => child.stdin.write(JSON.stringify({ epoch: 1, ...m }) + '\n');
    const output = createInterface({ input: child.stdout })[Symbol.asyncIterator]();
    const until = async fn => {
      for (;;) {
        const line = await output.next();
        assert(!line.done, 'worker exited unexpectedly');
        const m = JSON.parse(line.value);
        if (m.type === 'error') throw Error(m.message);
        if (m.type === 'frame') send({ type: 'ack', seq: m.seq });
        if (fn(m)) return m;
      }
    };
    const frame = m => m.type === 'frame' && !m.busy;
    send({ type: 'init', graphics, layout: 'keep', width: 720, height: 400,
      url: 'http://127.0.0.1:' + server.address().port });
    const before = await until(frame);
    assert.match(before.text, /Ready/);
    assert.equal(!!before.png, graphics);
    send({ type: 'key', key: 'd' });
    await until(m => m.type === 'connection' && !m.online);
    send({ type: 'key', key: 'x' });
    await until(m => m.type === 'connection' && m.online);
    const resumed = await until(frame);
    assert.equal(resumed.text, before.text);
    assert(resumed.seq > before.seq);
    send({ type: 'hide', epoch: 2 });
    send({ type: 'key', key: 'x', epoch: 2 });
    send({ type: 'view', epoch: 3, width: 840, height: 480, graphics });
    const resized = await until(m => frame(m) && m.epoch === 3);
    assert.equal(resized.width, 840);
    assert.equal(resized.text, before.text);
    if (graphics) {
      send({ type: 'mouse', action: 'click', x: 0.5, y: 0.5, epoch: 3 });
      await until(m => frame(m) && m.text.includes('clicked'));
    }
    const exit = once(child, 'exit');
    child.stdin.end();
    assert.equal((await exit)[0], 0);
  });
}
