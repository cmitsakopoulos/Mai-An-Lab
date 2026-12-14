/// The household jobs carried by the Companion's regular page snapshots.
const uiDownloadJobsJs = r'''
import {app} from '/js/state.js';
import {btn, item, notify, post, progressItem} from '/js/core.js';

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

export function addressedJobRow(job, ...extraActions) {
  const {say} = job;
  const source = {qobuz: 'Qobuz', deezer: 'Deezer', soulseek: 'Soulseek'}[job.source];
  const sub = [source, say.line].filter(Boolean).join(' · ');
  const actions = extraActions.filter(Boolean);
  if (say.action === 'stop') {
    const stop = btn(say.actionLabel, event => stopJob(job, event.currentTarget), 'ghost small');
    stop.disabled = stopping.has(job.jobId);
    actions.unshift(stop);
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
