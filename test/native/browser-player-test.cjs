const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const source = fs.readFileSync(path.join(__dirname, '../../android/app/src/main/assets/lan_share/browser-player.js'), 'utf8');

async function setup(mode, ext='mkv') {
  const elements = Object.fromEntries(['player','status','play','retry','clock'].map(id => [id, {dataset: {}, replaceChildren() {}}]));
  const timers = new Map(), lifecycle = {};
  elements.player.dataset.ext=ext;
  let timerId = 0, instance;
  class Player {
    constructor() { instance = this; this.events = {}; this.stopped = 0; this.destroyed = 0; }
    on(name, callback) { (this.events[name] ||= []).push(callback); }
    emit(name, ...args) { for (const callback of this.events[name] || []) callback(...args); }
    load() { return Promise.resolve(); }
    play() {
      // Real player emits PLAYING before checkUseMSE has finished.
      this.emit('playing');
      this.mse = mode;
      return Promise.resolve();
    }
    isMSE() { return this.mse; }
    getDuration() { return 60000n; }
    getStatus() { return 0; }
    stop() { this.stopped++; return Promise.resolve(); }
    destroy() { this.destroyed++; return Promise.resolve(); }
  }
  vm.runInNewContext(source, {
    document: {getElementById: id => elements[id]},
    location: {href: 'http://192.168.1.2/s/test/', reload() {}}, URL,
    AVPlayer: Player,
    fetch: async () => ({ok: true, json: async () => ({codecs: {}})}),
    window: {addEventListener: (name, callback) => { lifecycle[name] = callback; }},
    setTimeout: (callback, ms) => { const id = ++timerId; timers.set(id, {callback, ms}); return id; },
    clearTimeout: id => timers.delete(id),
  });
  await new Promise(setImmediate);
  await elements.play.onclick();
  return {elements, timers, lifecycle, instance, deadline() {
    for (const [id, timer] of [...timers]) if (timer.ms === 15000) { timers.delete(id); timer.callback(); }
  }};
}

(async () => {
  const mse = await setup(true);
  assert.equal([...mse.timers.values()].filter(t => t.ms === 15000).length, 1);
  mse.deadline();
  assert.equal(mse.instance.stopped, 0, 'late MSE initialization must not stop a playing video');
  assert.notEqual(mse.elements.status.dataset.error, 'true');

  const stalled = await setup(false);
  stalled.deadline();
  assert.equal(stalled.instance.stopped, 1, 'software decode without a frame still times out');
  assert.equal(stalled.elements.status.dataset.error, 'true');

  const rendered = await setup(false);
  rendered.instance.emit('firstVideoRendered');
  rendered.deadline();
  assert.equal(rendered.instance.stopped, 0, 'a software-decoded frame prevents the timeout');

  const closed = await setup(false);
  closed.lifecycle.pagehide();
  assert.equal(closed.timers.size, 0, 'page exit clears all timers');
  assert.equal(closed.instance.destroyed, 1);
  const audio = await setup(false,'flac');
  audio.deadline();
  assert.equal(audio.instance.stopped, 0, 'audio-only software decoding does not wait for a video frame');
  console.log('Browser player: 9 regression assertions passed');
})().catch(error => { console.error(error); process.exitCode = 1; });
