import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';

// The playlist editor page's own channel numbers (di5cord20, Discord
// 2026-12-11: "override or create custom channel numbers", a group laid out
// like his cable lineup without Tuliprox): the No. column, Number… on the
// ticked channels and Channel order's Number from….
const html = fs.readFileSync(new URL('../assets/editor/editor.html', import.meta.url), 'utf8');
const script = html.match(/<script>([\s\S]*?)<\/script>/)[1];

function page({prompts = [], answer = {ok: true, changed: 1}} = {}) {
  const nodes = new Map();
  const posted = [];
  const node = id => {
    if (!nodes.has(id)) nodes.set(id, {value: '', textContent: '', innerHTML: '', className: '', disabled: false,
      checked: false, style: {}, dataset: {}, options: [], children: [], listeners: {},
      addEventListener(type, fn) { (this.listeners[type] ||= []).push(fn); }, setAttribute() {},
      querySelectorAll: () => [], classList: {on: false, toggle(_, on) { this.on = on; }}});
    return nodes.get(id);
  };
  const alerts = [];
  const context = vm.createContext({document: {getElementById: node, querySelectorAll: () => []},
    window: {addEventListener() {}}, location: {hash: ''}, history: {replaceState() {}},
    setTimeout() { return 1; }, clearTimeout() {}, alert: m => alerts.push(m), confirm: () => true,
    prompt: () => prompts.shift() ?? null,
    fetch: async (path, init) => {
      if (init && init.method === 'POST') posted.push({path, body: JSON.parse(init.body)});
      return {status: 200, ok: true, json: async () => answer};
    }});
  const run = source => vm.runInContext(source, context);
  run(script);
  run(`viewer='main'; pl='p'; page=300;
    edits={names:{},logos:{},numbers:{},hidden:[],shown:[],fallbacks:{},rules:[]};
    data={channels:[
      {r:'a', n:'TSN 1', g:'Sports', no: 501},
      {r:'b', n:'TSN 2', g:'Sports', no: 502},
      {r:'c', n:'CBC', g:'News'},
    ]};`);
  return {run, node, alerts, posted};
}

test('numberOf takes whole numbers from 1 to 999999 only', () => {
  const {run} = page();
  assert.equal(run(`numberOf('12')`), 12);
  assert.equal(run(`numberOf(' 7 ')`), 7);
  assert.equal(run(`numberOf('0')`), null);
  assert.equal(run(`numberOf('1.5')`), null);
  assert.equal(run(`numberOf('abc')`), null);
  assert.equal(run(`numberOf('1000000')`), null);
});

test('numberPlan numbers in order; empty = back to the provider; too far = null', () => {
  const {run} = page();
  assert.deepEqual(JSON.parse(run(`JSON.stringify(numberPlan(['a','b','c'], '100'))`)),
    [['a', 100], ['b', 101], ['c', 102]]);
  assert.deepEqual(JSON.parse(run(`JSON.stringify(numberPlan(['a','b'], ''))`)),
    [['a', null], ['b', null]]);
  assert.equal(run(`numberPlan(['a','b'], '999999')`), null);
});

test('typing a number in the No. column sets it; empty clears it; a bad one is refused', () => {
  const {run, node, alerts} = page();
  const change = (r, value) => {
    const target = {dataset: {no: r}, value};
    for (const f of node('rows').listeners.change) f({target});
    return target;
  };
  // The rows are not drawn again (the cursor stays in the box): only marks.
  run(`var draws = 0; renderChannels = () => { draws++; };`);
  change('c', '40');
  assert.equal(run(`edits.numbers.c`), 40);
  assert.equal(run(`dirty`), true);
  const bad = change('c', 'x');
  assert.equal(run(`edits.numbers.c`), 40);
  assert.equal(bad.value, 40, 'the box shows the number kept');
  assert.equal(alerts.length, 1);
  change('c', '');
  assert.equal(run(`edits.numbers.c`), undefined);
  assert.equal(run(`draws`), 0);
});

test('Number… numbers the ticked channels in the order of the list', () => {
  const {run, node} = page({prompts: ['200']});
  run(`shown = data.channels; sel.add('c'); sel.add('a');`);
  node('bNum').onclick();
  assert.equal(run(`edits.numbers.a`), 200);
  assert.equal(run(`edits.numbers.c`), 201);
  assert.equal(run(`edits.numbers.b`), undefined);
  assert.equal(run(`dirty`), true);
});

test('Number… with an empty answer gives the ticked channels back their provider numbers', () => {
  const {run, node} = page({prompts: ['']});
  run(`edits.numbers = {a: 9, b: 10}; shown = data.channels; sel.add('a');`);
  node('bNum').onclick();
  assert.equal(run(`edits.numbers.a`), undefined);
  assert.equal(run(`edits.numbers.b`), 10);
});

test('two channels with one number are counted (the red box)', () => {
  const {run} = page();
  run(`edits.numbers = {c: 501};`);
  assert.equal(run(`numbersUsed().get(501)`), 2);
  assert.equal(run(`numbersUsed().get(502)`), 1);
});

test('Save sends the numbers with the rest of the layer', () => {
  const {run, node} = page();
  run(`edits.numbers = {a: 7};`);
  node('lower').checked = false; node('sep').checked = false;
  assert.deepEqual(JSON.parse(run(`JSON.stringify(payload().numbers)`)), {a: 7});
});

test('Channel order > Number from… posts composite ids and updates the page copy', async () => {
  const {run, node, posted} = page({prompts: ['300'], answer: {ok: true, changed: 3}});
  run(`co.g = 'My lineup'; co.dirty = true; co.list = [
    {id: 'p::b', n: 'TSN 2'}, {id: 'other::x', n: 'ESPN', p: 'Other'}, {id: 'p::a', n: 'TSN 1'}];`);
  await node('coNum').onclick();
  assert.equal(posted.length, 1);
  assert.equal(posted[0].path, '/api/numbers');
  assert.deepEqual(posted[0].body.numbers, {'p::b': 300, 'other::x': 301, 'p::a': 302});
  // Only this playlist's channels go into the page's own layer.
  assert.equal(run(`edits.numbers.b`), 300);
  assert.equal(run(`edits.numbers.a`), 302);
  assert.equal(run(`Object.keys(edits.numbers).length`), 2);
  assert.equal(run(`co.list[1].no`), 301);
  assert.match(node('coMsg').textContent, /Numbered on the TV/);
});

test('Number from… with an empty answer on an unsaved order shows no number on those rows', async () => {
  const {run, node} = page({prompts: [''], answer: {ok: true, changed: 1}});
  run(`co.g = 'My lineup'; co.dirty = true; co.list = [{id: 'p::a', n: 'TSN 1', no: 7}];
    edits.numbers = {a: 7};`);
  await node('coNum').onclick();
  assert.equal(run(`co.list[0].no`), undefined);
  assert.equal(run(`edits.numbers.a`), undefined);
});
