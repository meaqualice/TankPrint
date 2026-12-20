"""Package only this run's Swift fixtures into a network-free development tool."""
import json
from pathlib import Path

here = Path(__file__).resolve().parent
build = here.parents[1] / 'build'
root = build / 'duplex-p0'
names = json.loads((root / 'index.json').read_text())
assert len(set(names)) == len(names)
assert {'jam', 'jamRecovery', 'skipWhite', 'booklet5', 'landscapeRight', 'threeCopies'} <= set(names)
samples = []
for name in names:
    trace = json.loads((root / 'traces' / (name + '.json')).read_text())
    scenario = trace['scenario']
    result = trace['result']
    assert scenario['input']['name'] == name
    assert scenario['shouldPass'] == ('difference' not in trace)
    if scenario['shouldPass']:
        assert trace['reading'] == scenario['expected']
    for event in result['events']:
        assert len(event['feeder']) == event['remaining']
        assert len(event['tray']) == event['stacked']
    assert result['events'][-1]['tray'] == result['output']
    samples.append(trace)

template = (here / 'player.html').read_text()
payload = json.dumps(samples, separators=(',', ':')).replace('<', r'\u003c')
html = template.replace('/*PLAYER*/', (here / 'player.js').read_text()).replace('/*DATA*/', payload)
(build / 'DuplexSimulator.html').write_text(html)
print(f'PASS P7 offline HTML • {len(samples)} Swift traces with stack snapshots and reading order')
