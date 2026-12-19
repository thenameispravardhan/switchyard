#!/usr/bin/env node
// Queue helpers. Usage:
//   orch.js check | init | status
//   orch.js add-review <branch> [focus...]
//   orch.js drain on|off
//   orch.js release <engine>        (put an engine's job back in the queue)
'use strict';
const L = require('./lib');
const [cmd, ...args] = process.argv.slice(2);
const c = L.loadConfig();
const errs = L.checkConfig(c);

if (cmd === 'check') {
  if (errs.length) { console.error(errs.join('\n')); process.exit(2); }
  console.log(`ok: ${Object.keys(c.engines).join(', ')}; ${c.levels} levels; ${c.mode} mode`);
  process.exit(0);
}
if (errs.length) { console.error(errs.map(e => `config: ${e}`).join('\n')); process.exit(2); }
if (cmd === 'ensure-state') { console.log(L.ensureState(c)); process.exit(0); }
L.pullState(c);
const s = L.loadState();

switch (cmd) {
  case 'init':
    L.saveState(s);
    L.commitState(c, 'switchyard: init state');
    console.log(`state branch ${c.stateBranch} ready at ${L.STATE_DIR}`);
    break;
  case 'add-review': {
    const [branch, ...focus] = args;
    if (!branch) { console.error('usage: orch.js add-review <branch> [focus]'); process.exit(2); }
    const text = L.render('review', { branch, base: c.integrationBranch, focus: focus.join(' ') || 'correctness, security, regressions' });
    const job = L.newJob(s, 'review', branch, text);
    s.queue.push(job);
    L.saveState(s);
    L.commitState(c, `switchyard: queue ${job.id}`);
    console.log(`queued ${job.id}`);
    break;
  }
  case 'drain':
    s.drain = args[0] === 'on';
    L.saveState(s);
    L.commitState(c, `switchyard: drain ${s.drain ? 'on' : 'off'}`);
    console.log(`drain ${s.drain ? 'on' : 'off'}`);
    break;
  case 'release': {
    const j = s.inflight[args[0]];
    if (!j) { console.error(`${args[0]} has no job in flight`); process.exit(1); }
    delete s.inflight[args[0]];
    if (j.kind === 'fix') (s.chains[j.branch] = s.chains[j.branch] || []).unshift(j); else s.queue.unshift(j);
    L.saveState(s);
    L.commitState(c, `switchyard: release ${args[0]}`);
    console.log(`released ${j.id}`);
    break;
  }
  case 'status': {
    console.log('L1 claude (orchestrator)');
    for (const e of Object.keys(c.engines)) {
      const j = s.inflight[e];
      const tag = e === c.lead && c.levels === 3 ? ' [lead]' : '';
      console.log(`├── ${e}${tag}: ${j ? `${j.kind} ${j.branch} since ${j.startedAt}` : s.parked[e] ? `parked until ${s.parked[e]}` : 'free'}`);
    }
    const chains = Object.entries(s.chains).filter(([, v]) => v.length).map(([b, v]) => `${b}(${v.length})`);
    console.log(`queue ${s.queue.length} | fix chains ${chains.join(' ') || 'none'} | merge-ready ${s.mergeReady.map(m => m.branch).join(' ') || 'none'}${s.drain ? ' | DRAIN on' : ''}`);
    break;
  }
  default:
    console.error('commands: check, init, status, add-review <branch> [focus], drain on|off, release <engine>');
    process.exit(2);
}
