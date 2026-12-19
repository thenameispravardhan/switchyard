#!/usr/bin/env node
// One planning round: read new results, queue follow-up work, assign free slots.
// Prints report lines; LAUNCH lines are for L1 (or run.sh) to start.
//
// Levels: L1 (Claude) sets teams with `orch.js team <lead> <slots...>`. A branch pinned to a lead (L2) only goes
// to that lead and its team (L3). Unpinned branches are 2-level: L1 split the work itself and any free slot outside
// the teams codes it. Review is a fixed pair per branch: A codes, B (another product) reviews, A fixes, B re-reviews.
'use strict';
const fs = require('fs');
const path = require('path');
const L = require('./lib');

const c = L.loadConfig();
const errs = L.checkConfig(c);
if (errs.length) { console.error(errs.map(e => `config: ${e}`).join('\n')); process.exit(2); }
L.pullState(c);
const s = L.loadState();
const now = Date.now();
const out = [];
const iso = t => new Date(t).toISOString().slice(0, 16) + 'Z';
const MAX_FIX_ROUNDS = 3;

const slotOf = L.slots(c); // slot -> engine
const leads = Object.keys(s.teams);
const inTeam = new Set(Object.values(s.teams).flat());
const workers = Object.keys(slotOf).filter(x => !leads.includes(x));
// Who may work on a branch: its lead's team, else the slots outside every team (all workers if fewer than two).
function pool(branch) {
  const lead = s.branchLead[branch];
  if (lead && s.teams[lead]) return s.teams[lead];
  const loose = workers.filter(x => !inTeam.has(x));
  return loose.length >= 2 ? loose : workers;
}
const pair = b => (s.pairs[b] = s.pairs[b] || {});
const add = (list, x) => [...new Set([...(list || []), x])];

function requeue(job, front = true) {
  if (job.kind === 'fix') (s.chains[job.branch] = s.chains[job.branch] || [])[front ? 'unshift' : 'push'](job);
  else s.queue[front ? 'unshift' : 'push'](job);
}
function queueReview(job, focus) {
  const text = L.render('review', { branch: job.branch, base: c.integrationBranch, focus });
  s.queue.push(L.newJob(s, 'review', job.branch, text, { notBy: [pair(job.branch).author, ...(job.partial || [])], round: job.round || 0, task: job.task }));
}

// 1. Results.
const resDir = path.join(L.STATE_DIR, 'results');
const files = fs.existsSync(resDir) ? fs.readdirSync(resDir).filter(f => f.endsWith('.md')).sort() : [];
for (const f of files) {
  const rel = `results/${f}`;
  if (s.seen.includes(rel)) continue;
  s.seen.push(rel);
  const { head, body } = L.parseResult(path.join(resDir, f));
  const slot = head.slot || head.engine;
  const job = s.inflight[slot] && s.inflight[slot].id === head.job ? s.inflight[slot] : null;
  if (!job) { out.push(`IGNORED ${rel}: no matching job in flight`); continue; }
  delete s.inflight[slot];
  const b = job.branch;
  s.history.push({ id: job.id, slot, status: head.status, verdict: head.verdict || '', result: rel, at: head.finished });

  if (head.status === 'limited') {
    // The whole account is at its limit, so every slot of it parks. Another slot (another product) resumes from the WIP commit.
    const eng = slotOf[slot];
    s.parked[eng] = iso(now + (L.resetMin(body) || c.defaultParkMin) * 60000);
    if (job.kind === 'code' || job.kind === 'fix') job.partial = add(job.partial, slot);
    fs.appendFileSync(path.join(L.STATE_DIR, 'prompts', job.prompt),
      `\n\nResume: ${slot} stopped partway through this job (its account is paused). Its partial work, if any, is the latest WIP commit on ${b}. Continue from it; do not start over.\n`);
    requeue(job);
    out.push(`PARKED ${eng} (all its slots) until ${s.parked[eng]} (usage limit); ${job.id} back in the queue`);
    continue;
  }
  if (head.status !== 'done') {
    job.tries = (job.tries || 0) + 1;
    if (job.tries < 2) { requeue(job); out.push(`FAILED ${slot} ${job.id}: requeued once`); }
    else out.push(`FAILED ${slot} ${job.id}: failed twice, dropped (see ${rel})`);
    continue;
  }
  const v = head.verdict || '';
  const round = job.round || 0;
  if (job.kind === 'review') {
    pair(b).reviewer = slot;
    if (/^CLEAN/.test(v)) {
      s.mergeReady = s.mergeReady.filter(m => m.branch !== b);
      s.mergeReady.push({ branch: b, head: head.head, review: rel });
      out.push(`CLEAN ${b} at ${head.head} (${rel}, coded by ${pair(b).author}, reviewed by ${slot}): ready to merge into ${c.integrationBranch}`);
    } else if (/^BLOCKERS/.test(v)) {
      s.mergeReady = s.mergeReady.filter(m => m.branch !== b);
      if (round >= MAX_FIX_ROUNDS) { out.push(`STUCK ${b}: still ${v} after ${round} fix rounds; L1 should read ${rel}`); continue; }
      const lead = s.branchLead[b];
      if (lead) {
        s.queue.unshift(L.newJob(s, 'write-fix', b, L.render('write-fix', { branch: b, findings: body }), { review: rel, round }));
        out.push(`BLOCKERS ${b} (${v}): lead ${lead} writes the fix prompt`);
      } else {
        requeue(L.newJob(s, 'fix', b, L.render('fix', { branch: b, review: rel, findings: body }), { review: rel, round: round + 1, prefer: pair(b).author }), false);
        out.push(`BLOCKERS ${b} (${v}): fix queued for ${pair(b).author}`);
      }
    } else out.push(`UNCLEAR ${b}: review ${rel} has no VERDICT line; L1 should read it`);
  } else if (job.kind === 'write-fix') {
    const fix = L.newJob(s, 'fix', b, body.trim() + '\n', { review: job.review, round: round + 1, prefer: pair(b).author });
    requeue(fix, false);
    out.push(`FIX PROMPT ${fix.prompt} written by ${slot}; fix goes to ${pair(b).author}`);
  } else if (job.kind === 'split') {
    // L2 split L1's chunk. Each task branch stays with this lead; "@slot" names the team member who codes it.
    const ep = s.epics[job.epic];
    const tasks = [...body.matchAll(/^TASK\s+([a-z0-9][a-z0-9-]{0,29})(?:\s+@([A-Za-z0-9_-]+))?:\s*(.+)$/gm)].slice(0, 20);
    if (!tasks.length) { out.push(`UNCLEAR epic ${job.epic}: split ${rel} has no TASK lines; L1 should read it`); continue; }
    ep.lead = slot;
    for (const [, slug, who, task] of tasks) {
      const branch = `${job.epic}-${slug}`;
      if (ep.tasks.includes(branch)) continue;
      L.ensureBranch(c, branch);
      ep.tasks.push(branch);
      s.branchLead[branch] = slot;
      const team = s.teams[slot] || [];
      const coder = team.includes(who) ? who : undefined;
      // The lead may also name the reviewer ("Reviewer @claude-2"); it becomes B of this branch's pair.
      const rev = (task.match(/review(?:er|ed by)?\s*:?\s*@([A-Za-z0-9_-]+)/i) || [])[1];
      if (team.includes(rev) && rev !== coder) pair(branch).reviewer = rev;
      s.queue.push(L.newJob(s, 'plan', branch, L.render('plan', { branch, base: c.integrationBranch, task }), { task, epic: job.epic, coder }));
    }
    out.push(`SPLIT epic ${job.epic} by ${slot} into ${ep.tasks.length} tasks: ${ep.tasks.join(' ')}`);
  } else if (job.kind === 'plan') {
    s.queue.unshift(L.newJob(s, 'code', b, L.render('code', { branch: b, task: job.task, plan: body.trim() }), { task: job.task, prefer: job.coder }));
    out.push(`PLANNED ${b} by ${slot}; code job queued`);
  } else if (head.build === 'fail') {
    // Code or fix that broke the build goes back to its author before anyone reviews it.
    pair(b).author = slot;
    const fails = (job.buildFails || 0) + 1;
    if (fails > 3) { out.push(`BUILD FAIL ${b} three times in a row; stopped, L1 should read ${rel}`); continue; }
    requeue(L.newJob(s, 'fix', b, L.render('build-fix', { branch: b, findings: body.split('### Build output').pop().trim() }),
      { review: job.review, round, buildFails: fails, prefer: slot, partial: job.partial, task: job.task, after: job.after || job.kind }));
    out.push(`BUILD FAIL ${b} after ${job.kind} by ${slot}; build fix queued (${fails}/3)`);
  } else if (job.kind === 'code' || job.after === 'code') {
    pair(b).author = slot;
    queueReview(job, `New code for: ${job.task}`);
    out.push(`CODED ${b} by ${slot} (build ${head.build || 'skipped'}); review queued for another product`);
  } else if (job.kind === 'fix') {
    pair(b).author = slot;
    queueReview(job, `Re-review after a fix. Confirm the blockers from ${job.review || 'the last review'} are fixed and look for regressions.`);
    out.push(`FIXED ${b} by ${slot} (${v || 'no verdict'}, build ${head.build || 'skipped'}); re-review queued for ${pair(b).reviewer || 'a reviewer'}`);
  }
}

// L2 reports to L1: an epic is done when every task branch is clean or merged.
const clean = new Set([...s.mergeReady.map(m => m.branch), ...s.merged]);
for (const [n, ep] of Object.entries(s.epics))
  if (!ep.done && ep.tasks.length && ep.tasks.every(x => clean.has(x))) {
    ep.done = true;
    out.push(`EPIC DONE ${n} (lead ${ep.lead}): all ${ep.tasks.length} tasks clean; merge each with orch.js merge <branch>`);
  }

// 2. Parked engines whose time has passed come back.
for (const [e, t] of Object.entries(s.parked)) if (Date.parse(t) <= now) { delete s.parked[e]; out.push(`BACK ${e}`); }

// 3. Assign.
const busy = new Set(Object.values(s.inflight).map(j => j.branch));
const up = x => !s.parked[slotOf[x]];
const isFree = x => !s.inflight[x] && up(x);
function pick(job) {
  const lead = s.branchLead[job.branch];
  if (job.kind === 'split' || job.kind === 'write-fix' || (job.kind === 'plan' && lead)) return lead && isFree(lead) ? lead : null;
  const p = pool(job.branch);
  let cands = p.filter(x => c.independentReview === false || !(job.notBy || []).includes(x));
  let want = job.prefer;
  if (job.kind === 'review') {
    // A different product reviews whenever one is available, so the reviewer brings another point of view.
    const authorEng = slotOf[pair(job.branch).author];
    const other = cands.filter(x => slotOf[x] !== authorEng && up(x));
    if (other.length) cands = other;
    want = pair(job.branch).reviewer;
  }
  // Keep the pair: wait while the partner is busy; hand off only when its account is parked or it left the pool.
  if (want && cands.includes(want) && up(want)) return isFree(want) ? want : null;
  return cands.find(isFree) || null;
}
function start(x, job) {
  s.inflight[x] = Object.assign(job, { startedAt: iso(now) });
  busy.add(job.branch);
  out.push(`LAUNCH ${x} ${job.branch} ${job.prompt} ${job.id}`);
}
if (s.drain) out.push('DRAIN on: nothing launched');
else {
  // Fix chains first: one fix at a time per branch.
  for (const [b, chain] of Object.entries(s.chains)) {
    if (!chain.length || busy.has(b)) continue;
    const x = pick(chain[0]);
    if (x) start(x, chain.shift());
  }
  for (let i = 0; i < s.queue.length;) {
    const job = s.queue[i];
    const x = busy.has(job.branch) ? null : pick(job);
    if (!x) { i++; continue; }
    s.queue.splice(i, 1);
    start(x, job);
  }
}

// 4. Stale jobs.
for (const [x, j] of Object.entries(s.inflight))
  if (now - Date.parse(j.startedAt) > (c.jobTimeoutMin + 15) * 60000) out.push(`STALE ${x} ${j.id} since ${j.startedAt}`);
for (const [e, t] of Object.entries(s.parked)) out.push(`PARKED ${e} until ${t}`);

L.saveState(s);
L.commitState(c, `switchyard: plan round ${iso(now)}`);
const waiting = s.queue.length + Object.values(s.chains).reduce((n, ch) => n + ch.length, 0);
out.push(`STATUS inflight ${Object.keys(s.inflight).length}, waiting ${waiting}, mergeReady ${s.mergeReady.length}`);
console.log(out.join('\n'));
