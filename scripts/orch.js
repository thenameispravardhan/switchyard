#!/usr/bin/env node
// Queue helpers. Usage:
//   orch.js check | init | status
//   orch.js team <lead> [slots...]        (L1 gives a lead its team; no slots = disband, its branches go 2-level)
//   orch.js add-task [--lead <slot>] <branch> <task...>   (plan, code, build, review, fix, re-review)
//   orch.js add-epic --lead <slot> <name> <chunk...>      (the lead splits it into tasks for its team)
//   orch.js add-review <branch> [focus...]
//   orch.js merge <branch>          (merge a clean branch into the integration branch)
//   orch.js unpark <engine>         (bring a parked engine back early)
//   orch.js drain on|off
//   orch.js release <slot>          (put a slot's job back in the queue)
'use strict';
const L = require('./lib');
const [cmd, ...args] = process.argv.slice(2);
const li = args.indexOf('--lead');
const lead = li >= 0 ? args.splice(li, 2)[1] : null;
const c = L.loadConfig();
const errs = L.checkConfig(c);

if (cmd === 'check') {
  if (errs.length) { console.error(errs.join('\n')); process.exit(2); }
  console.log(`ok: slots ${Object.entries(L.slots(c)).map(([x, e]) => `${x}(${e})`).join(' ')}`);
  process.exit(0);
}
if (errs.length) { console.error(errs.map(e => `config: ${e}`).join('\n')); process.exit(2); }
if (cmd === 'ensure-state') { console.log(L.ensureState(c)); process.exit(0); }
L.pullState(c);
const s = L.loadState();
const slotOf = L.slots(c);
if (lead && !s.teams[lead]) { console.error(`${lead} leads no team: run orch.js team ${lead} <slots...> first`); process.exit(1); }

switch (cmd) {
  case 'init':
    L.saveState(s);
    L.commitState(c, 'switchyard: init state');
    console.log(`state branch ${c.stateBranch} ready at ${L.STATE_DIR}`);
    break;
  case 'add-task': {
    const [branch, ...words] = args;
    if (!branch || !words.length) { console.error('usage: orch.js add-task <branch> <task>'); process.exit(2); }
    if (L.ensureBranch(c, branch)) console.log(`created ${branch} from ${c.integrationBranch}`);
    const task = words.join(' ');
    if (lead) s.branchLead[branch] = lead;
    const job = L.newJob(s, 'plan', branch, L.render('plan', { branch, base: c.integrationBranch, task }), { task });
    s.queue.push(job);
    L.saveState(s);
    L.commitState(c, `switchyard: queue ${job.id}`);
    console.log(`queued ${job.id}`);
    break;
  }
  case 'add-epic': {
    // L1 hands a big chunk to an L2 lead, which splits it into tasks for its own team.
    const [name, ...words] = args;
    if (!lead || !/^[a-z0-9][a-z0-9-]{0,30}$/.test(name || '') || !words.length) { console.error('usage: orch.js add-epic --lead <slot> <name: a-z 0-9 -> <chunk of work>'); process.exit(2); }
    if (s.epics[name]) { console.error(`epic ${name} exists`); process.exit(1); }
    L.ensureBranch(c, name); // the split job runs here, so stray edits never land on the integration branch
    const chunk = words.join(' ');
    s.epics[name] = { chunk, tasks: [], lead };
    s.branchLead[name] = lead;
    const team = s.teams[lead].map(x => `${x} (${slotOf[x]})`).join(', ');
    const job = L.newJob(s, 'split', name, L.render('split', { epic: name, base: c.integrationBranch, chunk, team }), { epic: name });
    s.queue.push(job);
    L.saveState(s);
    L.commitState(c, `switchyard: queue ${job.id}`);
    console.log(`queued ${job.id}`);
    break;
  }
  case 'team': {
    // L1 decides how many leads there are and which slots each one gets. A lead reaches only its own team.
    const [ld, ...members] = args;
    const bad = [ld, ...members].filter(x => !slotOf[x]);
    if (!ld || bad.length) { console.error(`usage: orch.js team <lead> [slots...]; unknown slots: ${bad.join(' ') || '-'} (known: ${Object.keys(slotOf).join(' ')})`); process.exit(2); }
    const others = Object.entries(s.teams).filter(([l]) => l !== ld);
    const taken = members.filter(x => x === ld || others.some(([l, t]) => l === x || t.includes(x)));
    if (others.some(([, t]) => t.includes(ld))) taken.push(`${ld} (in another team)`);
    if (taken.length) { console.error(`already a lead or in another team: ${taken.join(' ')}`); process.exit(1); }
    if (!members.length) {
      delete s.teams[ld];
      for (const [b, l] of Object.entries(s.branchLead)) if (l === ld) delete s.branchLead[b];
      console.log(`disbanded ${ld}; its branches go to the 2-level pool`);
    } else {
      s.teams[ld] = [...new Set(members)];
      console.log(`${ld} leads ${s.teams[ld].join(' ')}`);
    }
    L.saveState(s);
    L.commitState(c, `switchyard: team ${ld}`);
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
    s.merged.push(m.branch);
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
  case 'unpark': {
    // Bring a parked engine back early (its limit reset sooner, or the plan was upgraded).
    if (!s.parked[args[0]]) { console.error(`${args[0] || '<engine>'} is not parked (parked: ${Object.keys(s.parked).join(' ') || 'none'})`); process.exit(1); }
    delete s.parked[args[0]];
    L.saveState(s);
    L.commitState(c, `switchyard: unpark ${args[0]}`);
    console.log(`${args[0]} is back`);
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
    const line = x => { const j = s.inflight[x]; return `${x} (${slotOf[x]}): ${j ? `${j.kind} ${j.branch} since ${j.startedAt}` : s.parked[slotOf[x]] ? `parked until ${s.parked[slotOf[x]]}` : 'free'}`; };
    const inTeam = new Set(Object.entries(s.teams).flat(2));
    console.log('L1 claude (orchestrator)');
    for (const [ld, team] of Object.entries(s.teams)) {
      console.log(`├── L2 ${line(ld)}`);
      for (const x of team) console.log(`│   ├── L3 ${line(x)}`);
    }
    for (const x of Object.keys(slotOf).filter(x => !inTeam.has(x))) console.log(`├── ${line(x)}`);
    const chains = Object.entries(s.chains).filter(([, v]) => v.length).map(([b, v]) => `${b}(${v.length})`);
    for (const [n, ep] of Object.entries(s.epics)) console.log(`epic ${n}${ep.lead ? ` (lead ${ep.lead})` : ''}: ${ep.done ? 'done' : ep.tasks.length ? ep.tasks.join(' ') : 'splitting'}`);
    console.log(`queue ${s.queue.length} | fix chains ${chains.join(' ') || 'none'} | merge-ready ${s.mergeReady.map(m => m.branch).join(' ') || 'none'}${s.drain ? ' | DRAIN on' : ''}`);
    break;
  }
  default:
    console.error('commands: check, init, status, team <lead> [slots...], add-task [--lead <slot>] <branch> <task>, add-epic --lead <slot> <name> <chunk>, add-review <branch> [focus], merge <branch>, unpark <engine>, drain on|off, release <slot>');
    process.exit(2);
}
