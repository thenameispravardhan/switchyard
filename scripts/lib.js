// Shared helpers: config, the state branch worktree, prompt rendering.
'use strict';
const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');

const ROOT = execFileSync('git', ['rev-parse', '--show-toplevel'], { encoding: 'utf8' }).trim();
const SKILL = path.resolve(__dirname, '..');
const SWITCHYARD = path.join(ROOT, '.switchyard');
const STATE_DIR = path.join(SWITCHYARD, 'state');

function git(args, cwd = ROOT, quiet = false) {
  try {
    return execFileSync('git', args, { cwd, encoding: 'utf8', stdio: ['ignore', 'pipe', quiet ? 'ignore' : 'pipe'] }).trim();
  } catch (e) {
    if (quiet) return null;
    throw new Error(`git ${args.join(' ')} failed: ${(e.stderr || e.message).toString().trim()}`);
  }
}

function loadConfig() {
  const p = process.env.SWITCHYARD_CONFIG || path.join(ROOT, 'config.json');
  if (!fs.existsSync(p)) throw new Error(`no config at ${p}: copy examples/config.example.json to config.json`);
  const c = JSON.parse(fs.readFileSync(p, 'utf8'));
  return Object.assign({ remote: 'origin', stateBranch: 'orch/state',
    integrationBranch: 'integration', jobTimeoutMin: 120, pollMin: 15, defaultParkMin: 300,
    limitPatterns: ['usage limit', 'out of credits', 'quota exceeded', 'rate limit', '429'] }, c);
}

// One account per product (an "engine"). It may run several parallel sessions ("slots"), named
// <engine>-1, <engine>-2... or by its "slots" list. All slots of an engine share that account's usage limit.
function slots(c) {
  const m = {};
  for (const [e, v] of Object.entries(c.engines || {}))
    for (const n of v.slots || Array.from({ length: v.sessions || 1 }, (_, i) => `${e}-${i + 1}`)) m[n] = e;
  return m;
}

function checkConfig(c) {
  const errs = [];
  const names = Object.keys(c.engines || {});
  if (!names.length) errs.push('list at least one engine');
  const bins = {}, seen = {};
  for (const n of names) {
    if (!/^[a-z][a-z0-9]*$/.test(n)) errs.push(`engine "${n}": use the product name only (claude, codex, antigravity, copilot...)`);
    const e = c.engines[n];
    if (!e.cmd) { errs.push(`engine "${n}" has no cmd`); continue; }
    const bin = e.cmd.trim().split(/\s+/)[0];
    if (bins[bin]) errs.push(`engines "${bins[bin]}" and "${n}" use the same CLI (${bin}): one account per product; use "sessions" for parallel runs`);
    bins[bin] = n;
    if (/(_HOME|CONFIG_DIR|HOME)=/.test(`${e.cmd} ${e.setup || ''}`)) errs.push(`engine "${n}": cmd and setup must not switch accounts or profiles`);
    if (e.sessions !== undefined && !(Number.isInteger(e.sessions) && e.sessions >= 1 && e.sessions <= 16)) errs.push(`engine "${n}": sessions must be 1 to 16`);
    for (const sl of e.slots || Array.from({ length: e.sessions || 1 }, (_, i) => `${n}-${i + 1}`)) {
      if (!/^[A-Za-z0-9][A-Za-z0-9_-]{0,30}$/.test(sl)) errs.push(`slot "${sl}": letters, digits, _ and - only`);
      if (seen[sl]) errs.push(`slot "${sl}" is used twice`);
      seen[sl] = n;
    }
  }
  return errs;
}

function hasRemote(c) { return git(['remote', 'get-url', c.remote], ROOT, true) !== null; }

function ensureState(c) {
  if (fs.existsSync(path.join(STATE_DIR, '.git'))) return STATE_DIR;
  fs.mkdirSync(SWITCHYARD, { recursive: true });
  const remote = hasRemote(c);
  if (remote) git(['fetch', '-q', c.remote, c.stateBranch], ROOT, true);
  const remoteHas = remote && git(['rev-parse', '-q', '--verify', `${c.remote}/${c.stateBranch}`], ROOT, true);
  const localHas = git(['rev-parse', '-q', '--verify', `refs/heads/${c.stateBranch}`], ROOT, true);
  if (localHas) git(['worktree', 'add', '-q', STATE_DIR, c.stateBranch]);
  else if (remoteHas) git(['worktree', 'add', '-q', '-b', c.stateBranch, STATE_DIR, `${c.remote}/${c.stateBranch}`]);
  else {
    git(['worktree', 'add', '-q', '--detach', STATE_DIR]);
    git(['checkout', '-q', '--orphan', c.stateBranch], STATE_DIR);
    git(['rm', '-rfq', '.'], STATE_DIR, true);
  }
  return STATE_DIR;
}

// Creates <branch> from the integration branch if it does not exist yet.
function ensureBranch(c, branch) {
  const remote = hasRemote(c);
  if (remote) git(['fetch', '-q', c.remote], ROOT, true);
  if (git(['rev-parse', '-q', '--verify', remote ? `${c.remote}/${branch}` : `refs/heads/${branch}`], ROOT, true)) return false;
  const base = remote ? `${c.remote}/${c.integrationBranch}` : c.integrationBranch;
  if (remote) git(['push', '-q', c.remote, `${base}:refs/heads/${branch}`]);
  else git(['branch', branch, base]);
  return true;
}

function pullState(c) {
  ensureState(c);
  if (hasRemote(c)) git(['pull', '-q', '--rebase', c.remote, c.stateBranch], STATE_DIR, true);
}

function commitState(c, msg) {
  git(['add', '-A'], STATE_DIR);
  if (!git(['status', '--porcelain'], STATE_DIR)) return;
  git(['-c', 'user.name=switchyard', '-c', 'user.email=switchyard@localhost', 'commit', '-qm', msg], STATE_DIR);
  if (!hasRemote(c)) return;
  for (let i = 0; i < 4; i++) {
    if (git(['push', '-q', c.remote, `HEAD:${c.stateBranch}`], STATE_DIR, true) !== null) return;
    git(['pull', '-q', '--rebase', c.remote, c.stateBranch], STATE_DIR, true);
  }
  throw new Error('could not push the state branch');
}

const EMPTY = () => ({ seq: 0, queue: [], chains: {}, inflight: {}, parked: {}, mergeReady: [], seen: [], history: [], drain: false, epics: {}, branchLead: {}, merged: [], teams: {}, pairs: {} });
function loadState() {
  const p = path.join(STATE_DIR, 'state.json');
  return fs.existsSync(p) ? Object.assign(EMPTY(), JSON.parse(fs.readFileSync(p, 'utf8'))) : EMPTY();
}
function saveState(s) {
  s.history = s.history.slice(-500);
  fs.writeFileSync(path.join(STATE_DIR, 'state.json'), JSON.stringify(s, null, 1) + '\n');
}

function render(name, vars) {
  const t = fs.readFileSync(path.join(SKILL, 'templates', `${name}.md`), 'utf8');
  return t.replace(/\{(\w+)\}/g, (m, k) => (k in vars ? String(vars[k]) : m));
}

// Writes a prompt file into the state branch and returns a new job.
function newJob(s, kind, branch, text, extra = {}) {
  s.seq += 1;
  const id = `${String(s.seq).padStart(4, '0')}-${kind}-${branch.replace(/[^A-Za-z0-9._-]/g, '_')}`;
  fs.mkdirSync(path.join(STATE_DIR, 'prompts'), { recursive: true });
  fs.writeFileSync(path.join(STATE_DIR, 'prompts', `${id}.md`), text);
  return Object.assign({ id, kind, branch, prompt: `${id}.md`, notBy: [], reviewers: [], fixers: [], tries: 0 }, extra);
}

// Result files: a header of "key: value" lines, a line "---", then the engine output.
function parseResult(file) {
  const raw = fs.readFileSync(file, 'utf8');
  const i = raw.indexOf('\n---\n');
  const head = {};
  for (const line of raw.slice(0, i < 0 ? raw.length : i).split('\n')) {
    const m = line.match(/^(\w+):\s*(.*)$/);
    if (m) head[m[1]] = m[2];
  }
  return { head, body: i < 0 ? '' : raw.slice(i + 5) };
}

// Minutes until a usage limit resets, read from the engine's message: "Resets in 109h47m0s", "try again in 2 hours
// 13 minutes". 0 when there is none (absolute times like "resets at 5pm" too): the caller then uses defaultParkMin.
function resetMin(text) {
  const m = String(text).match(/(?:resets?|try again)\D{0,12}?\bin\s+((?:\d+\s*(?:days?|hours?|hrs?|minutes?|mins?|seconds?|secs?|d|h|m|s)[\s,]*(?:and\s+)?)+)/i);
  if (!m) return 0;
  let min = 0;
  for (const [, n, u] of m[1].matchAll(/(\d+)\s*([dhms])/gi)) min += +n * { d: 1440, h: 60, m: 1, s: 1 / 60 }[u.toLowerCase()];
  return min > 0 && min <= 8 * 1440 ? Math.ceil(min) : 0;
}

module.exports = { resetMin, ROOT, SKILL, SWITCHYARD, STATE_DIR, git, loadConfig, checkConfig, slots, hasRemote, ensureState, ensureBranch,
  pullState, commitState, loadState, saveState, render, newJob, parseResult };
