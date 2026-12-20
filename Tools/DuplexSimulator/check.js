// Exercise the generated offline document without a browser or third-party dependencies.
const fs = require('node:fs');
const vm = require('node:vm');
const assert = require('node:assert/strict');
const html = fs.readFileSync('build/DuplexSimulator.html','utf8');
class Element {
  style = {};
  children = [];
  append(...items) { this.children.push(...items); }
  replaceChildren(...items) { this.children = items; this.value = items[0]?.value; }
}
const nodes = Object.fromEntries([...html.matchAll(/ id="(\w+)"/g)].map(m => [m[1],new Element()]));
nodes.data.textContent = html.split('id="data">')[1].split('</script>')[0];
let tick;
vm.runInNewContext(html.split('<script>')[1].split('</script>')[0], {
  document: {getElementById: id => nodes[id], createElement: () => new Element()},
  Option: class { constructor(label,value) { this.value = value; } },
  setInterval: f => (tick = f), clearInterval: () => { tick = null; }
});
const samples = JSON.parse(nodes.data.textContent);
let frames = 0;
for (const {scenario,result,difference} of samples) {
  nodes.sample.value = scenario.input.name;
  nodes.sample.onchange();
  assert.equal(nodes.status.className, difference ? 'bad' : '');
  assert.equal(nodes.rows.children.length, Math.max(result.output.length,scenario.expected.length));
  nodes.next.onclick();
  nodes.prev.onclick();
  assert.equal(nodes.seek.value,0);
  for (const key of ['flipStack','skip','stopped','resumed']) {
    const index = result.events.findIndex(e => e.action === key);
    assert.equal(nodes[key].disabled,index === -1);
    if (index >= 0) { nodes[key].onclick(); assert.equal(nodes.seek.value,index); }
  }
  nodes.end.onclick();
  nodes.play.onclick();
  for (const [i,e] of result.events.entries()) {
    if (i) tick();
    assert.equal(nodes.seek.value,i);
    assert.equal(nodes.feeder.children.length,e.remaining);
    assert.equal(nodes.tray.children.length,e.stacked);
    assert.ok(!nodes.action.textContent.startsWith('undefined'));
    frames++;
  }
  assert.equal(tick,null);
}
nodes.copies.value = '3';
nodes.copies.onchange();
assert.equal(nodes.sample.value,'threeCopies');
nodes.reset.onclick();
assert.equal(nodes.sample.children.length,samples.length);
console.log('PASS P7 player filter, step, timeline, flip, skip, jam, resume and playback •',frames,'frames');
