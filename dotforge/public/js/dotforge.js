// DotForge — Frontend SPA v1.0
'use strict';

// ── State ──────────────────────────────────────────────────────────────────
const State = {
  page:          'dashboard',
  logs:          [],
  notifications: [],
  syncHistory:   [],
  tags:          [],
  plugins:       [],
  machines:      [],
  status:        {},
  gitStatus:     {},
  sse:           null,
  logPaused:     false,
  diffContent:   '',
};

// ── API helper ─────────────────────────────────────────────────────────────
const API = {
  async get(path) {
    const r = await fetch(path);
    if (!r.ok) throw new Error(`${r.status} ${r.statusText}`);
    const ct = r.headers.get('content-type') || '';
    return ct.includes('application/json') ? r.json() : r.text();
  },
  async post(path, body = {}) {
    const r = await fetch(path, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(body)
    });
    return r.json();
  },
  async put(path, body) {
    const r = await fetch(path, {
      method: 'PUT',
      headers: { 'Content-Type': 'application/json' },
      body: typeof body === 'string' ? body : JSON.stringify(body)
    });
    return r.json();
  },
  async del(path) {
    const r = await fetch(path, { method: 'DELETE' });
    return r.json();
  }
};

// ── Router ─────────────────────────────────────────────────────────────────
function navigate(page) {
  // Hide all pages (fade out)
  document.querySelectorAll('.page').forEach(p => p.classList.remove('active'));
  document.querySelectorAll('.nav-item').forEach(n => n.classList.remove('active'));

  // Mark nav active
  const navItem = document.querySelector(`[data-page="${page}"]`);
  if (navItem) navItem.classList.add('active');

  // Show page (fade in)
  const pageEl = document.getElementById(`page-${page}`);
  if (pageEl) {
    pageEl.classList.add('active');
    State.page = page;
    loadPage(page);
  }

  // Update URL without reload
  history.pushState({ page }, '', `/?page=${page}`);
}

async function loadPage(page) {
  switch (page) {
    case 'dashboard':     await loadDashboard();     break;
    case 'logs':          await loadLogs();           break;
    case 'sync':          await loadSync();           break;
    case 'bootstrap':     await loadBootstrap();      break;
    case 'tags':          await loadTags();           break;
    case 'config':        await loadConfig();         break;
    case 'webhooks':      await loadWebhooks();       break;
    case 'plugins':       await loadPlugins();        break;
    case 'machines':      await loadMachines();       break;
    case 'features':      await loadFeatures();       break;
    case 'notifications': await loadNotifications();  break;
    case 'rubox':         initRubox();                break;
  }
}

// ── SSE ────────────────────────────────────────────────────────────────────
function connectSSE() {
  if (State.sse) State.sse.close();
  const es = new EventSource('/stream');

  es.addEventListener('connected', () => {
    setStatusIndicator('online');
    toast('DotForge connected', '', 'green');
  });

  es.addEventListener('remote_changed', e => {
    const data = JSON.parse(e.data);
    toast('Remote files changed', data.files?.join(', '), 'amber');
    badgeIncrement('sync');
    if (State.page === 'dashboard') loadDashboard();
    if (State.page === 'sync') loadSync();
  });

  es.addEventListener('local_changed', e => {
    const data = JSON.parse(e.data);
    toast('Local changes detected', data.files?.join(', '), 'blue');
    if (State.page === 'dashboard') loadDashboard();
  });

  es.addEventListener('sync_complete', e => {
    const data = JSON.parse(e.data);
    toast('Sync complete', data.success ? 'Files updated' : 'Sync failed', data.success ? 'green' : 'red');
    if (State.page === 'sync') loadSync();
  });

  es.addEventListener('show_diff', e => {
    const data = JSON.parse(e.data);
    navigate('sync');
    setTimeout(() => fetchDiff(data.files?.[0]), 300);
  });

  es.addEventListener('error', e => {
    const data = JSON.parse(e.data || '{}');
    toast('Error', data.message, 'red');
  });

  es.onerror = () => {
    setStatusIndicator('error');
    // Reconnect after 5s
    setTimeout(connectSSE, 5000);
  };

  State.sse = es;
}

// ── Dashboard ──────────────────────────────────────────────────────────────
async function loadDashboard() {
  const [status, gitStatus, syncHist] = await Promise.allSettled([
    API.get('/api/status'),
    API.get('/api/git/status'),
    API.get('/api/sync/history')
  ]);

  if (status.status === 'fulfilled')   State.status    = status.value;
  if (gitStatus.status === 'fulfilled') State.gitStatus = gitStatus.value;
  if (syncHist.status === 'fulfilled')  State.syncHistory = syncHist.value;

  renderDashboard();
}

function renderDashboard() {
  const git = State.gitStatus;
  const st  = State.status;

  const remoteStatus = git.remote_ahead ?
    `<span class="glow-amber">⬆ Remote ahead</span>` :
    `<span class="glow-green">✓ Up to date</span>`;

  const localStatus = git.local_changed ?
    `<span class="glow-amber">● Local changes</span>` :
    `<span class="glow-green">✓ Clean</span>`;

  const statsHtml = `
    <div class="grid-4 mb-16">
      <div class="stat-tile">
        <div class="stat-value">${State.syncHistory.filter(s => s.direction === 'pull').length}</div>
        <div class="stat-label">Pulls</div>
      </div>
      <div class="stat-tile">
        <div class="stat-value">${State.syncHistory.filter(s => s.direction === 'commit').length}</div>
        <div class="stat-label">Commits</div>
      </div>
      <div class="stat-tile">
        <div class="stat-value">${(git.remote_files || []).length}</div>
        <div class="stat-label">Remote Δ</div>
      </div>
      <div class="stat-tile">
        <div class="stat-value">${(git.local_files || []).length}</div>
        <div class="stat-label">Local Δ</div>
      </div>
    </div>
  `;

  const gitInfoHtml = `
    <div class="grid-2 mb-16">
      <div class="card">
        <div class="card-title">⬢ Git Status</div>
        <table style="width:100%; font-family: var(--font-mono); font-size: 11px;">
          <tr><td class="muted">Branch</td><td>${git.branch || '—'}</td></tr>
          <tr><td class="muted">Remote</td><td>${remoteStatus}</td></tr>
          <tr><td class="muted">Local</td><td>${localStatus}</td></tr>
          <tr><td class="muted">Commit</td><td>${git.last_commit?.sha?.slice(0,8) || '—'}</td></tr>
          <tr><td class="muted">Author</td><td>${git.last_commit?.author || '—'}</td></tr>
          <tr><td class="muted">Message</td><td>${escHtml(git.last_commit?.subject || '—')}</td></tr>
          <tr><td class="muted">When</td><td>${git.last_commit?.relative || '—'}</td></tr>
        </table>
      </div>
      <div class="card">
        <div class="card-title">⬢ Machine</div>
        <table style="width:100%; font-family: var(--font-mono); font-size: 11px;">
          <tr><td class="muted">Hostname</td><td>${st.machine || '—'}</td></tr>
          <tr><td class="muted">OS</td><td>${st.os || '—'}</td></tr>
          <tr><td class="muted">Config</td><td style="word-break:break-all; font-size:10px">${st.config || '—'}</td></tr>
          <tr><td class="muted">DB</td><td style="word-break:break-all; font-size:10px">${st.db_path || '—'}</td></tr>
          <tr><td class="muted">Plugins</td><td>${(st.plugins || []).filter(p => p.enabled).length} enabled</td></tr>
        </table>
      </div>
    </div>
  `;

  const changedFilesHtml = (git.remote_files?.length || git.local_files?.length) ? `
    <div class="card mb-16">
      <div class="card-title">⬢ Pending Changes</div>
      ${git.remote_files?.length ? `
        <div class="mb-8">
          <div class="muted mono" style="font-size:10px; margin-bottom:6px;">REMOTE AHEAD</div>
          <div class="file-list">${git.remote_files.map(f => `<span class="file-pill amber-pill">${escHtml(f)}</span>`).join('')}</div>
        </div>
      ` : ''}
      ${git.local_files?.length ? `
        <div>
          <div class="muted mono" style="font-size:10px; margin-bottom:6px;">LOCAL CHANGES</div>
          <div class="file-list">${git.local_files.map(f => `<span class="file-pill">${escHtml(f)}</span>`).join('')}</div>
        </div>
      ` : ''}
      <div style="display:flex; gap:8px; margin-top:12px;">
        ${git.remote_files?.length ? `<button class="btn btn-primary btn-sm" onclick="pullNow()">⬇ Pull Now</button>` : ''}
        <button class="btn btn-secondary btn-sm" onclick="fetchDiff()">⬡ View Diff</button>
      </div>
    </div>
  ` : '';

  const historyHtml = State.syncHistory.length ? `
    <div class="card">
      <div class="card-title">⬢ Recent Activity</div>
      <div class="timeline">
        ${State.syncHistory.slice(0, 15).map(e => `
          <div class="timeline-item ${e.direction}">
            <div class="timeline-dot"></div>
            <div>
              <div class="timeline-time">${e.time || ''}</div>
              <div class="timeline-text">
                <span class="badge ${dirBadgeClass(e.direction)} badge" style="margin-right:6px">${e.direction}</span>
                ${escHtml(e.file_path || '')} — ${escHtml(e.status)}
              </div>
            </div>
          </div>
        `).join('')}
      </div>
    </div>
  ` : '';

  document.getElementById('dashboard-content').innerHTML =
    statsHtml + gitInfoHtml + changedFilesHtml + historyHtml;
}

// ── Logs ────────────────────────────────────────────────────────────────────
async function loadLogs(filter = {}) {
  try {
    const params = new URLSearchParams({ limit: 300, ...filter });
    State.logs = await API.get(`/api/logs?${params}`);
    renderLogs();
  } catch (e) { showError('logs-content', e); }
}

function renderLogs() {
  const el = document.getElementById('log-stream');
  if (!el) return;
  if (State.logPaused) return;

  el.innerHTML = State.logs.map(log => `
    <div class="log-entry">
      <span class="log-ts">${formatTime(log.time)}</span>
      <span class="log-level ${log.level}">${log.level}</span>
      <span class="log-component">${escHtml(log.component || '')}</span>
      <span class="log-msg">${escHtml(log.message)}</span>
    </div>
  `).join('');

  el.scrollTop = el.scrollHeight;
}

// ── Sync ────────────────────────────────────────────────────────────────────
async function loadSync() {
  const [gitStatus, history] = await Promise.allSettled([
    API.get('/api/git/status'),
    API.get('/api/sync/history')
  ]);
  if (gitStatus.status === 'fulfilled') State.gitStatus = gitStatus.value;
  if (history.status === 'fulfilled')   State.syncHistory = history.value;

  renderSync();
}

function renderSync() {
  const git = State.gitStatus;

  document.getElementById('sync-remote-files').innerHTML =
    (git.remote_files || []).length === 0
      ? '<span class="muted mono" style="font-size:11px">None detected</span>'
      : git.remote_files.map(f => `<span class="file-pill">${escHtml(f)}</span>`).join('');

  document.getElementById('sync-local-files').innerHTML =
    (git.local_files || []).length === 0
      ? '<span class="muted mono" style="font-size:11px">Working tree clean</span>'
      : git.local_files.map(f => `<span class="file-pill">${escHtml(f)}</span>`).join('');
}

async function pullNow(files) {
  toast('Pulling...', '', 'amber');
  const result = await API.post('/api/sync/pull', files ? { files } : {});
  toast(result.success ? 'Pull complete' : 'Pull failed', '', result.success ? 'green' : 'red');
  await loadSync();
}

async function fetchDiff(file) {
  try {
    const params = file ? `?file=${encodeURIComponent(file)}` : '';
    const result = await API.get(`/api/diff${params}`);
    renderDiff(result.diff || '');
    navigate('sync');
  } catch (e) {
    toast('Diff failed', e.message, 'red');
  }
}

function renderDiff(raw) {
  const el = document.getElementById('diff-viewer');
  if (!el) return;
  if (!raw.trim()) {
    el.innerHTML = '<div class="muted mono" style="padding:16px; font-size:11px;">No diff available</div>';
    return;
  }
  el.innerHTML = raw.split('\n').map(line => {
    let cls = '';
    if (line.startsWith('+'))  cls = 'add';
    else if (line.startsWith('-'))  cls = 'remove';
    else if (line.startsWith('@@')) cls = 'hunk';
    else if (line.startsWith('diff') || line.startsWith('index') || line.startsWith('---') || line.startsWith('+++')) cls = 'meta';
    return `<div class="diff-line ${cls}">${escHtml(line)}</div>`;
  }).join('');
}

// ── Bootstrap ───────────────────────────────────────────────────────────────
async function loadBootstrap() {
  try {
    const steps = await API.get('/api/bootstrap/steps');
    renderBootstrapSteps(steps, 'pending');
  } catch (e) { showError('bootstrap-content', e); }
}

function renderBootstrapSteps(steps, status) {
  const el = document.getElementById('bootstrap-steps');
  if (!el) return;
  el.innerHTML = steps.map((step, i) => `
    <div class="step-item ${status}" id="step-${i}">
      <div class="step-icon">${stepIcon(status)}</div>
      <div class="step-content">
        <div class="step-name">${escHtml(step.name || step[:name] || `Step ${i+1}`)}</div>
        <div class="step-output muted">${escHtml(step.type || 'command')} · OS: ${Array.isArray(step.os) ? step.os.join(', ') : step.os || '*'}</div>
      </div>
    </div>
  `).join('');
}

async function runBootstrap(dryRun = false) {
  const btn = document.getElementById('btn-bootstrap-run');
  if (btn) btn.setAttribute('disabled', true);
  toast(dryRun ? 'Dry run starting...' : 'Bootstrap starting...', '', 'amber');

  const stepsEl = document.getElementById('bootstrap-steps');
  if (stepsEl) stepsEl.innerHTML = '';

  try {
    const resp = await fetch('/api/bootstrap/run', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ dry_run: dryRun })
    });

    const reader = resp.body.getReader();
    const decoder = new TextDecoder();

    while (true) {
      const { done, value } = await reader.read();
      if (done) break;

      const text = decoder.decode(value);
      text.split('\n').filter(l => l.startsWith('data: ')).forEach(line => {
        try {
          const result = JSON.parse(line.slice(6));
          if (result.done) {
            toast('Bootstrap complete', `${result.status?.passed || 0} passed`, 'green');
          } else {
            appendBootstrapStep(result);
          }
        } catch(e) {}
      });
    }
  } catch (e) {
    toast('Bootstrap failed', e.message, 'red');
  } finally {
    if (btn) btn.removeAttribute('disabled');
  }
}

function appendBootstrapStep(result) {
  const el = document.getElementById('bootstrap-steps');
  if (!el) return;
  const status = result.status || 'pending';
  const div = document.createElement('div');
  div.className = `step-item ${status}`;
  div.innerHTML = `
    <div class="step-icon">${stepIcon(status)}</div>
    <div class="step-content">
      <div class="step-name">${escHtml(result.name)}</div>
      ${result.output ? `<div class="step-output">${escHtml(result.output)}</div>` : ''}
      ${result.error  ? `<div class="step-output" style="color:var(--red)">${escHtml(result.error)}</div>` : ''}
    </div>
  `;
  el.appendChild(div);
  el.scrollTop = el.scrollHeight;
}

// ── Tags ────────────────────────────────────────────────────────────────────
async function loadTags() {
  try {
    State.tags = await API.get('/api/tags');
    renderTags();
  } catch (e) { showError('tags-content', e); }
}

function renderTags() {
  const el = document.getElementById('tags-list');
  if (!el) return;
  if (!State.tags.length) {
    el.innerHTML = '<div class="empty-state"><div class="empty-state-icon">🏷</div>No tags yet</div>';
    return;
  }
  el.innerHTML = State.tags.map(t => `
    <div class="tag-chip">
      <span>🏷</span>
      <span>${escHtml(t.name)}</span>
      <span class="sha">${t.commit_sha?.slice(0,8) || ''}</span>
      ${t.comment ? `<span class="muted" style="font-size:9px">— ${escHtml(t.comment)}</span>` : ''}
    </div>
  `).join('');
}

async function createTag() {
  const comment = document.getElementById('tag-comment')?.value || '';
  const prefix  = document.getElementById('tag-prefix')?.value  || 'dotforge';
  const result  = await API.post('/api/tags', { comment, prefix });
  if (result.success) {
    toast('Tag created', result.tag_name, 'green');
    await loadTags();
  } else {
    toast('Tag failed', result.error, 'red');
  }
}

async function pushTags() {
  toast('Pushing tags...', '', 'amber');
  const result = await API.post('/api/tags/push');
  toast(result.success ? 'Tags pushed' : 'Push failed', '', result.success ? 'green' : 'red');
}

// ── Config ──────────────────────────────────────────────────────────────────
async function loadConfig() {
  try {
    const yaml = await API.get('/api/config');
    const el = document.getElementById('config-editor');
    if (el && !el._dirty) el.value = yaml;
  } catch (e) { showError('config-content', e); }
}

async function saveConfig() {
  const el = document.getElementById('config-editor');
  if (!el) return;
  try {
    const result = await API.put('/api/config', el.value);
    if (result.success) {
      toast('Config saved', 'Reloaded', 'green');
      el._dirty = false;
    } else {
      toast('Config error', result.error, 'red');
    }
  } catch (e) {
    toast('Save failed', e.message, 'red');
  }
}

// ── Webhooks ────────────────────────────────────────────────────────────────
async function loadWebhooks() {
  try {
    const hooks = await API.get('/api/webhooks');
    renderWebhooks(hooks);
  } catch (e) { showError('webhooks-content', e); }
}

function renderWebhooks(hooks) {
  const el = document.getElementById('webhooks-table');
  if (!el) return;
  if (!hooks.length) {
    el.innerHTML = '<div class="empty-state"><div class="empty-state-icon">🔗</div>No webhooks registered</div>';
    return;
  }
  el.innerHTML = `
    <table class="data-table">
      <thead><tr><th>Name</th><th>URL</th><th>Events</th><th>Active</th><th></th></tr></thead>
      <tbody>
        ${hooks.map(h => {
          let events = [];
          try { events = JSON.parse(h.events || '[]'); } catch(e) {}
          return `
          <tr>
            <td>${escHtml(h.name)}</td>
            <td style="max-width:200px; overflow:hidden; text-overflow:ellipsis">${escHtml(h.url)}</td>
            <td>${events.map(e => `<span class="badge badge-blue">${e}</span>`).join(' ')}</td>
            <td><span class="badge ${h.active ? 'badge-green' : 'badge-muted'}">${h.active ? 'on' : 'off'}</span></td>
            <td><button class="btn btn-danger btn-sm" onclick="deleteWebhook(${h.id})">×</button></td>
          </tr>`;
        }).join('')}
      </tbody>
    </table>
  `;
}

async function addWebhook() {
  const name   = document.getElementById('wh-name')?.value;
  const url    = document.getElementById('wh-url')?.value;
  const events = (document.getElementById('wh-events')?.value || '*').split(',').map(e => e.trim());
  const secret = document.getElementById('wh-secret')?.value;

  if (!name || !url) { toast('Required', 'Name and URL required', 'red'); return; }

  await API.post('/api/webhooks', { name, url, events, secret });
  toast('Webhook added', name, 'green');
  await loadWebhooks();
}

async function deleteWebhook(id) {
  await API.del(`/api/webhooks/${id}`);
  toast('Webhook removed', '', 'amber');
  await loadWebhooks();
}

// ── Plugins ─────────────────────────────────────────────────────────────────
async function loadPlugins() {
  try {
    State.plugins = await API.get('/api/plugins');
    renderPlugins();
  } catch (e) { showError('plugins-content', e); }
}

function renderPlugins() {
  const el = document.getElementById('plugins-list');
  if (!el) return;
  if (!State.plugins.length) {
    el.innerHTML = '<div class="empty-state"><div class="empty-state-icon">🔌</div>No plugins loaded</div>';
    return;
  }
  el.innerHTML = State.plugins.map(p => `
    <div class="card mb-8 flex align-center" style="justify-content:space-between;">
      <div>
        <div class="mono" style="font-size:13px">${p.name}</div>
        <div class="muted mono" style="font-size:10px">${p.class}</div>
      </div>
      <div style="display:flex; gap:8px; align-items:center">
        <span class="badge ${p.enabled ? 'badge-green' : 'badge-muted'}">${p.enabled ? 'enabled' : 'disabled'}</span>
        <button class="btn btn-secondary btn-sm" onclick="togglePlugin('${p.name}')">Toggle</button>
      </div>
    </div>
  `).join('');
}

async function togglePlugin(name) {
  const result = await API.post(`/api/plugins/${name}/toggle`);
  toast(`Plugin ${name}`, result.enabled ? 'enabled' : 'disabled', result.enabled ? 'green' : 'amber');
  await loadPlugins();
}

// ── Machines ─────────────────────────────────────────────────────────────────
async function loadMachines() {
  try {
    State.machines = await API.get('/api/machines');
    renderMachines();
  } catch (e) { showError('machines-content', e); }
}

function renderMachines() {
  const el = document.getElementById('machines-table');
  if (!el) return;
  if (!State.machines.length) {
    el.innerHTML = '<div class="empty-state"><div class="empty-state-icon">🖥</div>No machines registered</div>';
    return;
  }
  el.innerHTML = `
    <table class="data-table">
      <thead><tr><th>Hostname</th><th>OS</th><th>Arch</th><th>Last Seen</th><th>First Seen</th></tr></thead>
      <tbody>
        ${State.machines.map(m => `
          <tr>
            <td class="glow-amber">${escHtml(m.hostname)}</td>
            <td>${escHtml(m.os || '—')}</td>
            <td style="font-size:10px">${escHtml(m.arch || '—')}</td>
            <td>${m.last_seen_human || '—'}</td>
            <td>${m.first_seen ? new Date(m.first_seen * 1000).toLocaleDateString() : '—'}</td>
          </tr>
        `).join('')}
      </tbody>
    </table>
  `;
}

// ── Rubox ───────────────────────────────────────────────────────────────────
function initRubox() {
  const iframe = document.getElementById('rubox-frame');
  const loading = document.getElementById('rubox-loading');
  if (!iframe) return;

  iframe.onload = () => {
    iframe.classList.add('loaded');
    if (loading) loading.style.display = 'none';
  };

  if (!iframe.src || iframe.src === 'about:blank') {
    iframe.src = 'https://rubox.vercel.app/';
  }
}

// ── Toast notifications ───────────────────────────────────────────────────
function toast(title, body, type = 'amber') {
  const container = document.getElementById('toast-container');
  const el = document.createElement('div');
  el.className = `toast ${type}`;
  el.innerHTML = `
    <div class="toast-title">${escHtml(title)}</div>
    ${body ? `<div class="toast-body">${escHtml(body)}</div>` : ''}
  `;
  container.appendChild(el);

  setTimeout(() => {
    el.classList.add('toast-exit');
    setTimeout(() => el.remove(), 300);
  }, 4000);
}

// ── Helpers ─────────────────────────────────────────────────────────────────
function escHtml(str) {
  const d = document.createElement('div');
  d.textContent = str || '';
  return d.innerHTML;
}

function formatTime(iso) {
  if (!iso) return '';
  const d = new Date(iso);
  return d.toTimeString().slice(0, 8);
}

function setStatusIndicator(state) {
  const el = document.getElementById('status-indicator');
  if (el) el.className = `status-indicator ${state}`;
}

function badgeIncrement(page) {
  const el = document.querySelector(`[data-page="${page}"] .nav-badge`);
  if (el) {
    el.classList.add('visible');
    el.textContent = (parseInt(el.textContent) || 0) + 1;
  }
}

function badgeClear(page) {
  const el = document.querySelector(`[data-page="${page}"] .nav-badge`);
  if (el) { el.textContent = '0'; el.classList.remove('visible'); }
}

function showError(containerId, err) {
  const el = document.getElementById(containerId);
  if (el) el.innerHTML = `<div class="empty-state"><div class="empty-state-icon" style="color:var(--red)">✗</div>${escHtml(err.message)}</div>`;
}

function stepIcon(status) {
  const icons = { pending: '○', running: '◌', passed: '✓', failed: '✗', skipped: '—', dry_run: '◈' };
  return icons[status] || '○';
}

function dirBadgeClass(dir) {
  const map = { pull: 'badge-green', commit: 'badge-amber', push: 'badge-blue', error: 'badge-red' };
  return map[dir] || 'badge-muted';
}

// ── Init ─────────────────────────────────────────────────────────────────────
document.addEventListener('DOMContentLoaded', () => {
  // Register service worker
  if ('serviceWorker' in navigator) {
    navigator.serviceWorker.register('/sw.js').catch(e => console.warn('SW:', e));
  }

  // Handle browser back/forward
  window.addEventListener('popstate', e => {
    if (e.state?.page) navigate(e.state.page);
  });

  // Config editor dirty tracking
  document.getElementById('config-editor')?.addEventListener('input', function() {
    this._dirty = true;
  });

  // Determine initial page from URL
  const params = new URLSearchParams(location.search);
  const initialPage = params.get('page') || 'dashboard';

  connectSSE();
  navigate(initialPage);

  // Poll git status every 60s for dashboard freshness
  setInterval(() => {
    if (State.page === 'dashboard') loadDashboard();
    if (State.page === 'logs')      loadLogs();
  }, 60_000);
});

// ── Features page ─────────────────────────────────────────────────────────────
async function loadFeatures() {
  const el = document.getElementById('features-grid');
  if (!el) return;
  el.innerHTML = '<div class="text-muted">Loading…</div>';

  // Also load routes table
  const routesEl = document.getElementById('routes-table');

  try {
    const flags = await api.get('/api/features');

    const grouped = { on: [], off: [] };
    flags.forEach(f => (f.enabled ? grouped.on : grouped.off).push(f));

    el.innerHTML = `
      <div class="row g-3">
        ${flags.map(f => `
          <div class="col-md-6 col-xl-4">
            <div class="card feature-card ${f.enabled ? 'feature-on' : 'feature-off'}" id="feat-card-${f.name}">
              <div class="card-body d-flex align-items-center gap-3">
                <div class="feature-dot ${f.enabled ? 'dot-on' : 'dot-off'}"></div>
                <div class="flex-grow-1">
                  <div class="fw-bold font-mono">${escHtml(f.name)}</div>
                  <small class="text-muted">${escHtml(f.source)}</small>
                  ${!f.known ? '<span class="badge badge-amber ms-1">custom</span>' : ''}
                </div>
                <div class="form-check form-switch mb-0">
                  <input class="form-check-input feature-toggle" type="checkbox"
                    id="ft-${f.name}" data-feature="${f.name}"
                    ${f.enabled ? 'checked' : ''}>
                </div>
              </div>
            </div>
          </div>
        `).join('')}
      </div>
    `;

    // Wire toggles
    el.querySelectorAll('.feature-toggle').forEach(input => {
      input.addEventListener('change', async function() {
        const name    = this.dataset.feature;
        const enable  = this.checked;
        const card    = document.getElementById(`feat-card-${name}`);
        const dot     = card?.querySelector('.feature-dot');

        this.disabled = true;
        try {
          await api.post(`/api/features/${name}/${enable ? 'enable' : 'disable'}`);
          if (card) {
            card.classList.toggle('feature-on', enable);
            card.classList.toggle('feature-off', !enable);
          }
          if (dot) {
            dot.classList.toggle('dot-on', enable);
            dot.classList.toggle('dot-off', !enable);
          }
          showToast(`Feature ${name} ${enable ? 'enabled' : 'disabled'}`, enable ? 'success' : 'warning');
        } catch(e) {
          this.checked = !enable;  // revert
          showToast(`Error: ${e.message}`, 'error');
        } finally {
          this.disabled = false;
        }
      });
    });

    // Load routes table
    if (routesEl) {
      try {
        const st     = await api.get('/api/status');
        const routes = st.routes || [];
        if (routes.length) {
          routesEl.innerHTML = `
            <table class="table table-dark table-hover font-mono mb-0">
              <thead><tr><th>Module</th><th>Feature</th><th>Source</th><th>Status</th></tr></thead>
              <tbody>
                ${routes.map(r => `
                  <tr>
                    <td>${escHtml((r.name || '').split('::').pop())}</td>
                    <td>${r.feature ? `<span class="badge badge-muted">${escHtml(r.feature)}</span>` : '—'}</td>
                    <td><span class="badge ${r.source === 'user' ? 'badge-amber' : 'badge-muted'}">${escHtml(r.source || 'builtin')}</span></td>
                    <td><span class="badge badge-green">loaded</span></td>
                  </tr>
                `).join('')}
              </tbody>
            </table>
          `;
        } else {
          routesEl.innerHTML = '<div class="text-muted text-center py-3">No route info available</div>';
        }
      } catch(e) {
        routesEl.innerHTML = `<div class="text-muted">Could not load routes: ${escHtml(e.message)}</div>`;
      }
    }

  } catch(e) {
    el.innerHTML = `<div class="text-danger">Error: ${escHtml(e.message)}</div>`;
  }
}

// ── Notifications page ────────────────────────────────────────────────────────
async function loadNotifications() {
  const el = document.getElementById('notifications-list');
  if (!el) return;
  el.innerHTML = '<div class="text-muted">Loading…</div>';

  try {
    const items = await api.get('/api/notifications');

    if (!items.length) {
      el.innerHTML = '<div class="text-muted text-center py-4">No notifications</div>';
      return;
    }

    el.innerHTML = `
      <table class="table table-dark table-hover font-mono mb-0">
        <thead><tr>
          <th>Type</th><th>Title</th><th>Status</th><th>Action</th><th>Time</th>
        </tr></thead>
        <tbody>
          ${items.map(n => `
            <tr>
              <td><span class="badge badge-amber">${escHtml(n.type || '?')}</span></td>
              <td>${escHtml(n.title || '')}</td>
              <td>${statusBadge(n.status)}</td>
              <td>${n.action ? `<span class="badge badge-muted">${escHtml(n.action)}</span>` : '—'}</td>
              <td class="text-muted">${formatTime(n.created)}</td>
            </tr>
          `).join('')}
        </tbody>
      </table>
    `;
  } catch(e) {
    el.innerHTML = `<div class="text-danger">Error: ${escHtml(e.message)}</div>`;
  }
}

function statusBadge(s) {
  const map = { pending: 'badge-amber', resolved: 'badge-green', expired: 'badge-muted' };
  return `<span class="badge ${map[s] || 'badge-muted'}">${escHtml(s || '?')}</span>`;
}
