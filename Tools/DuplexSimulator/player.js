'use strict';
// Display Swift's recorded stacks, faces and comparisons. No planning or paper simulation.
const el = id => document.getElementById(id);
const actions = {pick:'取纸', printFace:'印面', deposit:'出纸', flipStack:'整叠翻面', reload:'重新装纸',
  skip:'跳过白面', lose:'丢纸', duplicate:'重复出纸', stopped:'卡纸停机', resumed:'恢复走纸',
  emptyFeeder:'缺纸', overprint:'重复印面'};
const jumps = ['flipStack','skip','stopped','resumed'];
const filters = ['pages','copies','layout','device','result'];
function metadata(trace) {
  const {input,expected} = trace.scenario, d = input.device;
  const faces = expected.flatMap(p => [p.front,p.back]).filter(Boolean);
  const pages = new Set(faces.flatMap(f => f.cells.filter(Boolean).map(n => f.document+n))).size;
  const device = d.skipWhite ? 'E 跳白' : d.ignoresCollation ? 'F 忽略逐份' :
    d.faceDown ? '朝下' : d.deposit === 'bottom' ? '底部堆叠' :
    (d.pickup === 'top' ? (d.refeedOffset ? 'C 顶取' : 'A 顶取') : (d.refeedOffset ? 'D 底取' : 'B 底取'));
  const layout = input.name.startsWith('booklet') ? '小册子' : input.name === 'repeat' ? '同页重复' :
    input.name === 'fourUp' ? '四合一' : input.mediaEdge === 90 ? '横向' : '普通';
  return {trace, name:input.name, pages:String(pages), copies:String(Math.max(...faces.map(f => f.copy))),
    layout, device, result:trace.difference ? '异常' : '通过'};
}
const samples = JSON.parse(el('data').textContent).map(metadata);
let trace, events, index, timer;
function options(id, values) {
  el(id).replaceChildren(...values.map(v => new Option(v || '全部',v)));
}
function filter(reset = false) {
  let matches = samples;
  for (const key of filters) {
    const value = reset ? '' : el(key).value;
    const values = ['',...new Set(matches.map(s => s[key]))];
    options(key, values);
    el(key).value = values.includes(value) ? value : '';
    if (el(key).value) matches = matches.filter(s => s[key] === value);
  }
  options('sample', matches.map(s => s.name));
  choose();
}
function node(tag, text, cls='') {
  const n = document.createElement(tag);
  n.className = cls;
  n.textContent = text;
  return n;
}
function label(face, angle = 0) {
  if (!face) return '未印';
  const pages = face.cells.map(p => p ?? '□').join(' · ') || '补白';
  return face.document+' #'+face.copy+' ['+pages+'] '+((face.degrees+angle+360)%360)+'°'+
    (face.mark ? ' 微标记' : '')+(face.whiteSource ? ' 原白页' : '');
}
function pair(p) { return p ? label(p.front)+' / '+label(p.back) : '—'; }
function choose() {
  pause();
  trace = samples.find(s => s.name === el('sample').value).trace;
  const {scenario,result,reading,difference:d} = trace;
  events = result.events;
  el('seek').max = events.length-1;
  el('status').className = d ? 'bad' : '';
  el('status').textContent = d ? '最终异常 · 位置 '+d.position : '最终通过 · '+reading.length+' 张';
  el('diff').textContent = d ? '首个差异 · 第 '+d.position+' 张 · ID '+(d.sheetID ?? '—')+'　'+d.expected+' → '+d.actual : '与独立预期逐张一致';
  const rows = [];
  for (let i=0;i<Math.max(reading.length,scenario.expected.length);i++) {
    const tr = node('tr','',d?.position===i+1 ? 'bad':'');
    for (const v of [i+1,result.output[i]?.id ?? '—',pair(scenario.expected[i]),pair(reading[i])]) tr.append(node('td',v));
    rows.push(tr);
  }
  el('rows').replaceChildren(...rows);
  for (const key of jumps) {
    const pos = events.findIndex(e => e.action === key);
    el(key).disabled = pos < 0;
    el(key).onclick = () => seek(pos);
  }
  draw(0);
}
function draw(i) {
  index = i;
  const e = events[i], input = trace.scenario.input;
  const job = e.pass === 1 ? input.first : input.second;
  el('seek').value = i;
  el('step').textContent = '事件 '+(i+1)+' / '+events.length;
  el('progress').textContent = '第 '+e.pass+' 趟　'+e.position+' / '+job.faces.length*job.hardwareCopies+' 面';
  el('prev').disabled = i === 0;
  el('next').disabled = i === events.length-1;
  el('inTitle').textContent = '进纸盒 · '+e.remaining;
  el('outTitle').textContent = '出纸托盘 · '+e.stacked;
  el('pickup').textContent = '从顶到底 · '+(input.device.pickup === 'top' ? '顶取' : '底取');
  for (const key of ['feeder','tray']) {
    el(key).replaceChildren(...e[key].map(s => node('div','№'+s.id+'　'+s.up.toUpperCase()+' ↑　'+label(s[s.up],s.head))));
  }
  const sheet = e.sheet ?? (e.action === 'flipStack' ? e.feeder[0] : null);
  el('action').textContent = actions[e.action]+(sheet ? ' · №'+sheet.id : '');
  const cards = [];
  if (sheet) for (const side of ['a','b']) {
    const up = sheet.up === side, f = sheet[side], angle = up ? sheet.head : -sheet.head;
    const card = node('div',side.toUpperCase()+' 面'+(up?' · 朝上':''),'paper'+(up?' up':''));
    const arrow = node('b',f ? '↑' : '·');
    arrow.style.transform = 'rotate('+((f?.degrees ?? 0)+angle)+'deg)';
    card.append(arrow,node('div',label(f,angle)));
    cards.push(card);
  }
  if (!sheet) cards.push(node('div',e.action === 'skip' ? '跳过白面，未取纸' : '没有可用纸张','paper'));
  el('faces').replaceChildren(...cards);
  const edge = {0:'顶部',90:'左侧',180:'底部',270:'右侧'};
  el('details').textContent = edge[e.pass===1 ? input.mediaEdge : input.reload.edge]+'先进纸 · '+input.name;
  if (el('next').disabled) pause();
}
function pause() { clearInterval(timer); timer = null; el('play').textContent = '播放'; }
function seek(i) { pause(); draw(i); }
el('prev').onclick = () => seek(index-1);
el('next').onclick = () => seek(index+1);
el('seek').oninput = () => seek(Number(el('seek').value));
el('end').onclick = () => seek(events.length-1);
el('play').onclick = () => {
  if (timer) return pause();
  if (index === events.length-1) draw(0);
  el('play').textContent = '暂停';
  timer = setInterval(() => draw(index+1),600);
};
el('sample').onchange = choose;
el('reset').onclick = () => filter(true);
for (const key of filters) el(key).onchange = () => filter();
filter(true);
