/// The household jobs carried by the Companion's regular page snapshots.
const uiDownloadJobsJs = r'''
import {app} from '/js/state.js';
import {btn, item, notify, post, progressItem} from '/js/core.js';
import {rpcCall} from '/js/rpc.js';
import {confirmPrompt} from '/js/components.js';

/// One account, one login (D22): when the other app is online on Soulseek,
/// the user chooses to use it there or take over. [call] gets
/// `{takeOver}` and is run again with it set once the user takes over.
/// Resolves with the call's data, or null when the user keeps it there.
export async function withTakeOver(call) {
  try {
    return await call({});
  } catch (e) {
    if (e?.details?.block !== 'inUseElsewhere') throw e;
    const take = await confirmPrompt({
      title: 'Soulseek is online elsewhere',
      message: e.message + ' Taking over waits 30 s after it logs out, so the server sees one login at a time.',
      confirm: 'Take over',
      cancel: 'Use it there',
    });
    if (!take) return null;
    notify('Taking over Soulseek: logging in here in about 30 s');
    return await call({takeOver: true});
  }
}

export const addressedJobs = () => app.S?.download_jobs || [];
export const addressedActive = job => ['queued', 'waiting_for_handover', 'transferring', 'paused_in_use'].includes(job.phase);

const stopping = new Set();
async function stopJob(job, button) {
  if (stopping.has(job.jobId)) return;
  stopping.add(job.jobId);
  button.disabled = true;
  try {
    const result = await post('/api/download-jobs/stop', {jobId: job.jobId});
    if (!result._ok) button.disabled = false;
  } catch (error) {
    notify(error.message || 'Could not request Stop', {kind: 'problem'});
    button.disabled = false;
  } finally {
    stopping.delete(job.jobId);
  }
}

const resuming = new Set();
async function resumeJob(job, button) {
  if (resuming.has(job.jobId)) return;
  resuming.add(job.jobId);
  button.disabled = true;
  try {
    const r = await withTakeOver(extra =>
      rpcCall('soulseek.resume_job', {jobId: job.jobId, ...extra}, {timeoutMs: 70000, device: 'this'}));
    if (r) notify('Resumed: ' + job.title);
    else button.disabled = false;
  } catch (error) {
    notify(error.message || 'Could not resume', {kind: 'problem'});
    button.disabled = false;
  } finally {
    resuming.delete(job.jobId);
  }
}

export function addressedJobRow(job, ...extraActions) {
  const {say} = job;
  const source = {qobuz: 'Qobuz', deezer: 'Deezer', soulseek: 'Soulseek', library: 'Library'}[job.source];
  const sub = [source, say.line].filter(Boolean).join(' · ');
  const actions = extraActions.filter(Boolean);
  if (say.action === 'stop') {
    const stop = btn(say.actionLabel, event => stopJob(job, event.currentTarget), 'ghost small');
    stop.disabled = stopping.has(job.jobId);
    actions.unshift(stop);
  } else if (say.action === 'resume') {
    const go = btn(say.actionLabel, event => resumeJob(job, event.currentTarget), 'ghost small');
    go.disabled = resuming.has(job.jobId);
    actions.unshift(go);
  }
  let row;
  if (job.phase === 'transferring' && !job.cancelRequested) {
    const pct = job.percent ?? (job.total > 1 ? Math.round(100 * job.done / job.total) : null);
    row = progressItem('out', 'down', job.title, sub, pct, pct == null, ...actions);
    const bar = row.querySelector('.bar');
    bar.setAttribute('role', 'progressbar');
    bar.setAttribute('aria-label', say.line);
    if (pct != null) bar.setAttribute('aria-valuenow', pct);
  } else {
    const tone = {problem: 'bad', done: 'ok', waiting: 'warn'}[say.tone] || '';
    row = item(tone, say.tone === 'done' ? 'check' : 'down', job.title, sub, ...actions);
  }
  row.dataset.downloadJob = job.jobId;
  return row;
}
''';
