#!/usr/bin/env node
// Queue helpers. Usage:
//   orch.js check | init | status
//   orch.js add-task <branch> <task...>   (plan, code, build, review, fix, re-review)
//   orch.js add-review <branch> [focus...]
//   orch.js merge <branch>          (merge a clean branch into the integration branch)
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
  case 'add-task': {
    const [branch, ...words] = args;
    if (!branch || !words.length) { console.error('usage: orch.js add-task <branch> <task>'); process.exit(2); }
    const remote = L.hasRemote(c);
    if (remote) L.git(['fetch', '-q', c.remote], L.ROOT, true);
    const exists = L.git(['rev-parse', '-q', '--verify', remote ? `${c.remote}/${branch}` : `refs/heads/${branch}`], L.ROOT, true);
    if (!exists) {
      const base = remote ? `${c.remote}/${c.integrationBranch}` : c.integrationBranch;
      if (remote) L.git(['push', '-q', c.remote, `${base}:refs/heads/${branch}`]);
      else L.git(['branch', branch, base]);
      console.log(`created ${branch} from ${c.integrationBranch}`);
    }
    const task = words.join(' ');
    const job = L.newJob(s, 'plan', branch, L.render('plan', { branch, base: c.integrationBranch, task }), { task });
    s.queue.push(job);
    L.saveState(s);
    L.commitState(c, `switchyard: queue ${job.id}`);
    console.log(`queued ${job.id}`);
    break;
  }
  case 'merge': {
    const def = (L.git(['symbolic-ref', '-q', '--short', `refs/remotes/${c.remote}/HEAD`], L.ROOT, true) || '').replace(`${c.remote}/`, '');
    if (def && def === c.integrationBranch && !c.allowDefaultBranchMerge) { console.error(`${c.integrationBranch} is the default branch; set "allowDefaultBranchMerge": true in config.json to merge into it`); process.exit(1); }
    const m = s.mergeReady.find(x => x.branch === args[0]);
    if (!m) { console.error(`${args[0]} is not merge-ready`); process.exit(1); }
    const remote = L.hasRemote(c);
    const wt = require('path').join(L.ROOT, '.switchyard', 'wt', 'merge');
    if (!require('fs').existsSync(wt)) L.git(['worktree', 'add', '-q', '--detach', wt]);
    if (remote) L.git(['fetch', '-q', c.remote, c.integrationBranch, m.branch], wt);
    const base = remote ? `${c.remote}/${c.integrationBranch}` : c.integrationBranch;
    const src = remote ? `${c.remote}/${m.branch}` : m.branch;
    const tip = L.git(['rev-parse', '--short=8', src], wt);
    if (!tip.startsWith(m.head.slice(0, 7))) { console.error(`${m.branch} moved since its clean review (${m.head} -> ${tip}); queue a re-review first`); process.exit(1); }
    L.git(['checkout', '-q', '--detach', base], wt);
    const ok = L.git(['-c', 'user.name=switchyard', '-c', 'user.email=switchyard@localhost', 'merge', '--no-ff', '-q', '-m', `Merge ${m.branch} (review ${m.review} clean)`, src], wt, true);
    if (ok === null) { L.git(['merge', '--abort'], wt, true); console.error(`conflict merging ${m.branch}; resolve it on the branch and re-review`); process.exit(1); }
    if (remote) L.git(['push', '-q', c.remote, `HEAD:${c.integrationBranch}`], wt);
    else L.git(['branch', '-f', c.integrationBranch, 'HEAD'], wt);
    s.mergeReady = s.mergeReady.filter(x => x.branch !== m.branch);
    s.history.push({ id: `merge-${m.branch}`, status: 'merged', at: new Date().toISOString() });
    L.saveState(s);
    L.commitState(c, `switchyard: merged ${m.branch}`);
    console.log(`merged ${m.branch} into ${c.integrationBranch}`);
    break;
  }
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
    console.error('commands: check, init, status, add-task <branch> <task>, add-review <branch> [focus], merge <branch>, drain on|off, release <engine>');
    process.exit(2);
}
