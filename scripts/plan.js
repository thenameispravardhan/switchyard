#!/usr/bin/env node
// One planning round: read new results, queue follow-up work, assign free engines.
// Prints report lines; LAUNCH lines are for L1 (or run.sh) to start.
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
const engines = Object.keys(c.engines);

function requeue(job, front = true) {
  if (job.kind === 'fix') (s.chains[job.branch] = s.chains[job.branch] || [])[front ? 'unshift' : 'push'](job);
  else s.queue[front ? 'unshift' : 'push'](job);
}

function reReview(job, engine, reviewFile) {
  const notBy = [...new Set([...job.reviewers, ...job.fixers, engine])];
  const text = L.render('review', { branch: job.branch, base: c.integrationBranch,
    focus: `Re-review after a fix. Confirm the blockers from ${reviewFile || 'the last review'} are fixed and look for regressions.` });
  s.queue.push(L.newJob(s, 'review', job.branch, text, { notBy, reviewers: job.reviewers, fixers: [...new Set([...job.fixers, engine])] }));
}

// 1. Results.
const resDir = path.join(L.STATE_DIR, 'results');
const files = fs.existsSync(resDir) ? fs.readdirSync(resDir).filter(f => f.endsWith('.md')).sort() : [];
for (const f of files) {
  const rel = `results/${f}`;
  if (s.seen.includes(rel)) continue;
  s.seen.push(rel);
  const { head, body } = L.parseResult(path.join(resDir, f));
  const engine = head.engine;
  const job = s.inflight[engine] && s.inflight[engine].id === head.job ? s.inflight[engine] : null;
  if (!job) { out.push(`IGNORED ${rel}: no matching job in flight`); continue; }
  delete s.inflight[engine];
  s.history.push({ id: job.id, engine, status: head.status, verdict: head.verdict || '', result: rel, at: head.finished });

  if (head.status === 'limited') {
    s.parked[engine] = iso(now + c.defaultParkMin * 60000);
    requeue(job);
    out.push(`PARKED ${engine} until ${s.parked[engine]} (usage limit); ${job.id} back in the queue`);
    continue;
  }
  if (head.status !== 'done') {
    job.tries += 1;
    if (job.tries < 2) { requeue(job); out.push(`FAILED ${engine} ${job.id}: requeued once`); }
    else out.push(`FAILED ${engine} ${job.id}: failed twice, dropped (see ${rel})`);
    continue;
  }
  const v = head.verdict || '';
  if (job.kind === 'review') {
    const reviewers = [...new Set([...job.reviewers, engine])];
    if (/^CLEAN/.test(v)) {
      s.mergeReady = s.mergeReady.filter(m => m.branch !== job.branch);
      s.mergeReady.push({ branch: job.branch, head: head.head, review: rel });
      out.push(`CLEAN ${job.branch} at ${head.head} (${rel}): ready to merge into ${c.integrationBranch}`);
    } else if (/^BLOCKERS/.test(v)) {
      s.mergeReady = s.mergeReady.filter(m => m.branch !== job.branch);
      const carry = { reviewers, fixers: job.fixers, review: rel };
      if (c.levels === 3) {
        s.queue.unshift(L.newJob(s, 'write-fix', job.branch, L.render('write-fix', { branch: job.branch, findings: body }), carry));
        out.push(`BLOCKERS ${job.branch} (${v}): lead ${c.lead} writes the fix prompt`);
      } else {
        requeue(L.newJob(s, 'fix', job.branch, L.render('fix', { branch: job.branch, review: rel, findings: body }), carry), false);
        out.push(`BLOCKERS ${job.branch} (${v}): fix queued`);
      }
    } else out.push(`UNCLEAR ${job.branch}: review ${rel} has no VERDICT line; L1 should read it`);
  } else if (job.kind === 'write-fix') {
    const fix = L.newJob(s, 'fix', job.branch, body.trim() + '\n', { reviewers: job.reviewers, fixers: job.fixers, review: job.review });
    requeue(fix, false);
    out.push(`FIX PROMPT ${fix.prompt} written by ${engine}; chained on ${job.branch}`);
  } else if (job.kind === 'fix') {
    reReview(job, engine, job.review);
    out.push(`FIXED ${job.branch} by ${engine} (${v || 'no verdict'}); re-review queued`);
  }
}

// 2. Parked engines whose time has passed come back.
for (const [e, t] of Object.entries(s.parked)) if (Date.parse(t) <= now) { delete s.parked[e]; out.push(`BACK ${e}`); }

// 3. Assign.
const busyBranches = new Set(Object.values(s.inflight).map(j => j.branch));
const free = () => engines.filter(e => !s.inflight[e] && !s.parked[e]);
function start(e, job) {
  s.inflight[e] = Object.assign(job, { startedAt: iso(now) });
  busyBranches.add(job.branch);
  out.push(`LAUNCH ${e} ${job.branch} ${job.prompt} ${job.id}`);
}
if (s.drain) out.push('DRAIN on: nothing launched');
else {
  // Fix chains first: one fix at a time per branch.
  for (const [b, chain] of Object.entries(s.chains)) {
    if (!chain.length || busyBranches.has(b)) continue;
    const e = free().find(x => !chain[0].notBy.includes(x));
    if (e) start(e, chain.shift());
  }
  for (let i = 0; i < s.queue.length && free().length;) {
    const job = s.queue[i];
    const cands = job.kind === 'write-fix' ? free().filter(e => e === c.lead) : free().filter(e => !job.notBy.includes(e));
    if (busyBranches.has(job.branch) || !cands.length) { i++; continue; }
    s.queue.splice(i, 1);
    start(cands[0], job);
  }
}

// 4. Stale jobs.
for (const [e, j] of Object.entries(s.inflight))
  if (now - Date.parse(j.startedAt) > (c.jobTimeoutMin + 15) * 60000) out.push(`STALE ${e} ${j.id} since ${j.startedAt}`);
for (const [e, t] of Object.entries(s.parked)) out.push(`PARKED ${e} until ${t}`);

L.saveState(s);
L.commitState(c, `switchyard: plan round ${iso(now)}`);
const waiting = s.queue.length + Object.values(s.chains).reduce((n, ch) => n + ch.length, 0);
out.push(`STATUS inflight ${Object.keys(s.inflight).length}, waiting ${waiting}, mergeReady ${s.mergeReady.length}`);
console.log(out.join('\n'));
