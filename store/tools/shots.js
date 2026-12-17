// Store screenshots from the web build of the app, through headless Chrome
// (CDP, no npm dependencies; Node 22+).
//
//   cd app && flutter build web --release --dart-define=AUTO_DEMO=true
//   node store/tools/shots.js <width> <height> <scale> <outDir> <steps.json> [ios|ipad|none]
//
// The script serves app/build/web itself, opens it at <width>x<height> CSS
// pixels with device scale <scale> (430x932 @3 = 1290x2796, the 6.9" iPhone;
// 1032x1376 @2 = 2064x2752, the 13" iPad), turns on Flutter's semantics tree
// so that controls are found by their label, and runs the steps:
//
//   "wait 1500"            pause, ms
//   "tap Panel"            tap the control whose label is exactly "Panel"
//   "tap~ Speed Setpoint"  … whose label contains the text
//   "tapxy 200 300"        tap at CSS pixels
//   "type 75"              type text into the focused field
//   "scroll 600"           scroll the page content down by CSS pixels (wheel)
//   "shot 01-dashboard"    save <outDir>/01-dashboard.png
//   "waitfor~ 120 Jam"     wait up to 120 s for a label that contains the text
//   "waitgone~ 30 Jam"     … for it to go
//   "dump"                 print every label with its rectangle (for writing steps)
const { spawn } = require('node:child_process');
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');

const [w, h, scale, outDir, stepsFile, device = 'ios'] = process.argv.slice(2);
if (!stepsFile) {
  console.error('usage: node shots.js <width> <height> <scale> <outDir> <steps.json> [ios|ipad|none]');
  process.exit(2);
}
const WEB = path.resolve(__dirname, '../../app/build/web');
const CHROME = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
const TYPES = { '.html': 'text/html', '.js': 'text/javascript', '.mjs': 'text/javascript', '.json': 'application/json', '.wasm': 'application/wasm', '.png': 'image/png', '.ttf': 'font/ttf', '.otf': 'font/otf', '.svg': 'image/svg+xml', '.ico': 'image/x-icon', '.bin': 'application/octet-stream' };
const UA = {
  ios: ['Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1', 'iPhone'],
  ipad: ['Mozilla/5.0 (iPad; CPU OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1', 'iPad'],
};
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

const server = http.createServer((req, res) => {
  let file = path.join(WEB, decodeURIComponent(req.url.split('?')[0]));
  if (!file.startsWith(WEB)) { res.writeHead(403).end(); return; }
  if (fs.existsSync(file) && fs.statSync(file).isDirectory()) file = path.join(file, 'index.html');
  if (!fs.existsSync(file)) { res.writeHead(404).end(); return; }
  res.writeHead(200, { 'Content-Type': TYPES[path.extname(file)] || 'application/octet-stream' });
  fs.createReadStream(file).pipe(res);
});

(async () => {
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  const url = `http://127.0.0.1:${server.address().port}/`;
  const port = 9300 + Math.floor(Math.random() * 500);
  const profile = fs.mkdtempSync(path.join(os.tmpdir(), 'lkgo-shots-'));
  const chrome = spawn(CHROME, ['--headless=new', '--no-first-run', '--no-default-browser-check', '--hide-scrollbars',
    `--remote-debugging-port=${port}`, `--user-data-dir=${profile}`, `--window-size=${w},${h}`, 'about:blank'], { stdio: 'ignore' });
  const done = async (code) => {
    const gone = new Promise((r) => chrome.once('exit', r));
    chrome.kill();
    await gone;
    server.close();
    fs.rmSync(profile, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
    process.exit(code);
  };
  let onFail;
  try {
    let target;
    for (let i = 0; i < 80 && !target; i++) {
      try { target = (await (await fetch(`http://127.0.0.1:${port}/json`)).json()).find((t) => t.type === 'page'); } catch { await sleep(100); }
    }
    if (!target) throw new Error('Chrome did not start');
    const ws = new WebSocket(target.webSocketDebuggerUrl);
    await new Promise((res, rej) => { ws.onopen = res; ws.onerror = rej; });
    let id = 0; const pending = new Map();
    ws.onmessage = (e) => {
      const m = JSON.parse(e.data);
      if (m.id && pending.has(m.id)) { const p = pending.get(m.id); pending.delete(m.id); m.error ? p.rej(new Error(JSON.stringify(m.error))) : p.res(m.result); }
    };
    const send = (method, params = {}) => new Promise((res, rej) => { pending.set(++id, { res, rej }); ws.send(JSON.stringify({ id, method, params })); });
    const evaluate = async (expression) => (await send('Runtime.evaluate', { expression, returnByValue: true, awaitPromise: true })).result.value;

    await send('Emulation.setDeviceMetricsOverride', { width: +w, height: +h, deviceScaleFactor: +scale, mobile: device !== 'none' });
    if (UA[device]) await send('Emulation.setUserAgentOverride', { userAgent: UA[device][0], platform: UA[device][1] });
    await send('Page.enable');
    await send('Page.navigate', { url });
    // The engine is up when it has put its view into the page.
    for (let i = 0; i < 300; i++) {
      if (await evaluate("!!document.querySelector('flutter-view, flt-glass-pane')")) break;
      await sleep(200);
    }
    await sleep(2500);
    await evaluate("(() => { const p = document.querySelector('flt-semantics-placeholder'); if (p) p.click(); return !!p; })()");
    await sleep(800);

    const nodes = () => evaluate(`(() => {
      const out = [];
      for (const el of document.querySelectorAll('flt-semantics')) {
        const label = (el.getAttribute('aria-label') || [...el.childNodes].filter((n) => n.nodeType === 3 || n.nodeName === 'SPAN').map((n) => n.textContent).join('') || '').trim();
        if (!label) continue;
        const r = el.getBoundingClientRect();
        if (r.width < 1 || r.height < 1) continue;
        out.push({ label, role: el.getAttribute('role') || '', x: Math.round(r.x), y: Math.round(r.y), w: Math.round(r.width), h: Math.round(r.height) });
      }
      return out;
    })()`);
    const click = async (x, y) => {
      for (const type of ['mousePressed', 'mouseReleased']) {
        await send('Input.dispatchMouseEvent', { type, x, y, button: 'left', clickCount: 1 });
        await sleep(60);
      }
    };
    const find = async (text, contains) => {
      for (let i = 0; i < 40; i++) {
        const all = (await nodes()).filter((n) => (contains ? n.label.includes(text) : n.label === text) && n.y >= 0 && n.y < +h);
        // The smallest match is the control itself, not a group around it.
        if (all.length) return all.sort((a, b) => a.w * a.h - b.w * b.h)[0];
        await sleep(250);
      }
      throw new Error(`no control labelled "${text}"`);
    };

    fs.mkdirSync(outDir, { recursive: true });
    // A failed step leaves what the screen showed: fail.png and the labels.
    onFail = async () => {
      const png = (await send('Page.captureScreenshot', { format: 'png' })).data;
      fs.writeFileSync(path.join(outDir, 'fail.png'), Buffer.from(png, 'base64'));
      for (const n of await nodes()) console.error(`  ${n.x},${n.y} ${n.w}x${n.h} ${n.label.replace(/\n/g, ' | ').slice(0, 80)}`);
    };
    for (const step of JSON.parse(fs.readFileSync(stepsFile, 'utf8'))) {
      const [verb, ...rest] = step.split(' ');
      const arg = rest.join(' ');
      if (verb === 'wait') await sleep(+arg);
      else if (verb === 'tap' || verb === 'tap~') { const n = await find(arg, verb === 'tap~'); await click(n.x + n.w / 2, n.y + n.h / 2); await sleep(900); }
      else if (verb === 'tapxy') { await click(+rest[0], +rest[1]); await sleep(900); }
      else if (verb === 'type') { await send('Input.insertText', { text: arg }); await sleep(400); }
      else if (verb === 'scroll') { await send('Input.dispatchMouseEvent', { type: 'mouseWheel', x: +w / 2, y: +h / 2, deltaX: 0, deltaY: +arg }); await sleep(700); }
      else if (verb === 'shot') {
        // The pointer rests where it last tapped and would leave a hover mark.
        await send('Input.dispatchMouseEvent', { type: 'mouseMoved', x: 1, y: +h / 2 });
        await sleep(250);
        const png = (await send('Page.captureScreenshot', { format: 'png' })).data;
        fs.writeFileSync(path.join(outDir, `${arg}.png`), Buffer.from(png, 'base64'));
        console.log('shot', arg);
      } else if (verb === 'dump') { for (const n of await nodes()) console.log(`${n.x},${n.y} ${n.w}x${n.h} [${n.role}] ${n.label.replace(/\n/g, ' | ').slice(0, 90)}`); }
      else if (verb === 'waitfor~' || verb === 'waitgone~') {
        // "waitfor~ 120 Packager jam": up to 120 s for a label that contains the text.
        const want = verb === 'waitfor~';
        const text = rest.slice(1).join(' ');
        let ok = false;
        for (let i = 0; i < +rest[0] * 2 && !ok; i++) {
          ok = (await nodes()).some((n) => n.label.includes(text)) === want;
          if (!ok) await sleep(500);
        }
        if (!ok) throw new Error(`"${text}" did not ${want ? 'appear' : 'go'} in ${rest[0]} s`);
      }
      else if (verb === 'eval') console.log(JSON.stringify(await evaluate(arg)));
      else throw new Error(`unknown step "${step}"`);
    }
    await done(0);
  } catch (e) {
    console.error(String(e));
    if (onFail) await onFail().catch(() => {});
    await done(1);
  }
})();
