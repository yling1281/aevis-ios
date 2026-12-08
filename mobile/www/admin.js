const $ = (s) => document.querySelector(s);
const META_BASE = ((document.querySelector('meta[name="api-base"]') || {}).content || '');

// 预览面板 / 本地起在别的端口时，自动回落到 8791，避免相对路径打到代理上
const DEV_FALLBACK = (() => {
  const h = location.hostname;
  if ((h === '127.0.0.1' || h === 'localhost') && location.port && location.port !== '8791') {
    return 'http://127.0.0.1:8791';
  }
  return '';
})();

const API_BASE = (META_BASE || DEV_FALLBACK).replace(/\/$/, '');
let token = localStorage.getItem('yb_admin') || '';
let tab = 'codes';

const esc = (s) => String(s == null ? '' : s).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));

const fmt = (t) => {
  if (!t) return '—';
  const d = new Date(t);
  const p = (n) => String(n).padStart(2, '0');
  return `${p(d.getMonth() + 1)}-${p(d.getDate())} ${p(d.getHours())}:${p(d.getMinutes())}`;
};

const toast = (t) => {
  const el = $('#toast');
  el.textContent = t;
  el.classList.add('on');
  clearTimeout(el._t);
  el._t = setTimeout(() => el.classList.remove('on'), 2000);
};

async function api(path, opt = {}) {
  const r = await fetch(API_BASE + path, {
    method: opt.body ? 'POST' : 'GET',
    headers: Object.assign({ 'Content-Type': 'application/json', 'X-Admin-Token': token }, opt.headers || {}),
    body: opt.body ? JSON.stringify(opt.body) : undefined,
  });
  const d = await r.json().catch(() => ({}));
  if (r.status === 401) {
    localStorage.removeItem('yb_admin');
    token = '';
    showLogin();
    throw new Error('unauthorized');
  }
  if (!r.ok) throw new Error(d.error || 'HTTP ' + r.status);
  return d;
}

function showLogin() {
  $('#login').hidden = false;
  $('#app').hidden = true;
}

function showApp() {
  $('#login').hidden = true;
  $('#app').hidden = false;
  refresh();
}

async function refresh() {
  try {
    const o = await api('/api/admin/overview');
    const items = [
      [o.licensed, '已激活'],
      [o.codes, '已发码'],
      [o.trialDevices, '试用设备'],
      [o.callsToday + ' / ' + o.calls, '今日 / 总通话'],
    ];
    $('#stats').innerHTML = items.map(([n, k]) => `<div class="stat"><div class="n">${esc(n)}</div><div class="k">${esc(k)}</div></div>`).join('');
    await loadTab(tab);
  } catch (e) {
    if (e.message !== 'unauthorized') toast(e.message);
  }
}

// 订单与收入
async function renderOrders() {
  try {
    const d = await api('/api/admin/orders');
    const sum = document.getElementById('orderSum');
    if (sum) sum.textContent = '已付 ' + (d.paidCount || 0) + ' 单 · 收入 ¥' + (d.revenue || 0);
    const rows = d.rows || [];
    document.getElementById('orderRows').innerHTML = rows.length
      ? rows.map((r) => {
          const st = r.state === 'paid' ? '已付' : '待付';
          const ch = r.channel === 'wechat' ? '微信' : (r.channel === 'alipay' ? '支付宝' : (r.channel || '—'));
          const t = r.createdAt ? new Date(r.createdAt).toLocaleString('zh-CN', { hour12: false }) : '—';
          return '<div class="row"><div class="grow"><div class="q">' + esc(r.order) + '</div>'
            + '<div class="q" style="font-size:12px">' + esc(t) + ' · ' + esc(ch) + ' · ¥' + esc(r.money) + '</div></div>'
            + '<div class="a">' + (r.state === 'paid' ? esc(r.code || '') : st) + '</div></div>';
        }).join('')
      : '<div class="empty2">还没有订单</div>';
  } catch (e) {
    if (e.message !== 'unauthorized') toast(e.message);
  }
}

// 运行时配置
async function renderConfig() {
  try {
    const c = await api('/api/admin/config');
    document.getElementById('cfgPrice').value = (c.priceCents / 100).toFixed(2);
    document.getElementById('cfgTrial').value = c.trialLimit;
    document.getElementById('cfgCallSec').value = c.callLimitSec;
  } catch (e) {
    if (e.message !== 'unauthorized') toast(e.message);
  }
}

async function loadTab(name) {
  if (name === 'orders') return renderOrders();
  if (name === 'config') return renderConfig();
  tab = name;
  [...$('#tabs').children].forEach((b) => b.classList.toggle('on', b.dataset.tab === name));
  ['codes', 'trials', 'calls', 'sessions', 'app'].forEach((k) => $('#p-' + k).classList.toggle('on', k === name));

  if (name === 'codes') {
    const d = await api('/api/admin/codes');
    $('#codeRows').innerHTML = d.rows.length
      ? d.rows.map((r) => `
        <div class="row-item">
          <div class="top">
            <span class="code">${esc(r.code)}</span>
            ${r.deviceId ? '<span class="pill ok">已绑定</span>' : '<span class="pill">未激活</span>'}
            <span class="grow"></span>
            <button class="mini2 act" data-copy="${esc(r.code)}">复制</button>
            ${r.deviceId ? `<button class="mini2 act" data-revoke="${esc(r.code)}">解绑</button>` : `<button class="mini2 act" data-drop="${esc(r.code)}">删除</button>`}
          </div>
          <div class="meta">${r.deviceId ? '设备 ' + esc(String(r.deviceId).slice(0, 12)) + ' · ' + fmt(r.activatedAt) : '生成于 ' + fmt(r.createdAt)}${r.note ? ' · ' + esc(r.note) : ''}</div>
        </div>`).join('')
      : '<div class="empty2">还没有激活码，上面生成一批</div>';
    return;
  }

  if (name === 'trials') {
    const d = await api('/api/admin/trials');
    $('#trialRows').innerHTML = d.rows.length
      ? d.rows.map((r) => `
        <div class="row-item">
          <div class="top">
            <span class="code">${esc(String(r.deviceId).slice(0, 18))}</span>
            <span class="pill">${esc(r.count)} / ${esc(d.limit)} 通</span>
            <span class="grow"></span>
            <button class="mini2 act" data-trial="${esc(r.deviceId)}">清零</button>
          </div>
        </div>`).join('')
      : '<div class="empty2">还没有试用记录</div>';
    return;
  }

  if (name === 'calls') {
    const d = await api('/api/admin/calls?limit=80');
    $('#callRows').innerHTML = d.rows.length
      ? d.rows.map((r) => `
        <div class="row-item">
          <div class="meta">${fmt(r.at)} · ${esc(r.character || '')}</div>
          <div class="q">问 ${r.qChars != null ? r.qChars : '?'} 字 · 答 ${r.aChars != null ? r.aChars : '?'} 字</div>
          <div class="a" style="font-size:11.5px;color:var(--muted)">内容不落服务器，在忆伴里看</div>
        </div>`).join('')
      : '<div class="empty2">还没有通话记录</div>';
    return;
  }

  if (name === 'devices') {
    const d = await api('/api/admin/devices');
    document.getElementById('deviceRows').innerHTML = d.rows.length
      ? d.rows.map((r) => `
        <div class="row-item">
          <div class="meta">${esc(r.email || '未绑定邮箱')} · ${esc(r.plan || '')}</div>
          <div class="q">设备 ${esc(r.deviceId || '')} · ${esc(r.code || '')}</div>
          <div class="a">${r.active ? '有效' : '已失效'} · ${fmt(r.activatedAt)}</div>
        </div>`).join('')
      : '<div class="empty2">还没有激活设备</div>';
    return;
  }

  if (name === 'sessions') {
    const d = await api('/api/admin/sessions');
    $('#sessionRows').innerHTML = d.rows.length
      ? d.rows.map((r) => `
        <div class="row-item">
          <div class="top">
            <span class="code">${esc(r.code)}</span>
            <span class="pill ${r.online ? 'ok' : ''}">${r.online ? '在线' : '离线'}</span>
            <span class="pill">${r.seq} 轮</span>
            <span class="grow"></span>
            <span class="meta">${esc(r.character || '')}</span>
          </div>
        </div>`).join('')
      : '<div class="empty2">当前没有会话</div>';
    return;
  }

  if (name === 'app') {
    const d = await api('/api/admin/app');
    $('#appVer').value = (d.version && d.version.version) || '0.1.0';
    $('#appNotes').value = (d.version && d.version.notes) || '';
    $('#apkHint').textContent = d.hasApk
      ? '已上传 data/app.apk，首页会显示下载入口。'
      : '还没有 APK：scp 一个到 data/app.apk，再保存版本号。';
  }
}

/* 事件 */
async function doLogin() {
  const err = $('#loginErr');
  err.textContent = '';
  token = $('#token').value.trim();
  if (!token) {
    err.textContent = '先填口令';
    return;
  }
  localStorage.setItem('yb_admin', token);
  try {
    await api('/api/admin/overview');
    showApp();
  } catch (e) {
    if (e.message === 'unauthorized') {
      localStorage.removeItem('yb_admin');
      token = '';
      err.textContent = '口令不对，服务端不认（401）';
    } else {
      err.textContent = '连不上后台：' + e.message + ' · ' + (API_BASE || location.origin);
    }
  }
}

$('#loginForm').onsubmit = (e) => {
  e.preventDefault();
  doLogin();
};

(async () => {
  const where = API_BASE || location.origin;
  try {
    const r = await fetch(API_BASE + '/api/health', { cache: 'no-store' });
    $('#health').textContent = r.ok ? '服务在线 · ' + where : '服务返回 ' + r.status + ' · ' + where;
  } catch (e) {
    $('#health').textContent = '连不上服务：' + where + '（' + e.message + '）';
  }
})();
$('#refreshOrders').onclick = () => renderOrders();
$('#saveCfg').onclick = async () => {
  const priceCents = Math.round(Number(document.getElementById('cfgPrice').value) * 100);
  const trialLimit = Math.round(Number(document.getElementById('cfgTrial').value));
  const callLimitSec = Math.round(Number(document.getElementById('cfgCallSec').value));
  try {
    const r = await fetch(API_BASE + '/api/admin/config', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', 'X-Admin-Token': token },
      body: JSON.stringify({ priceCents, trialLimit, callLimitSec }),
    });
    const d = await r.json();
    if (!r.ok) { toast(d.error || '保存失败'); return; }
    toast('配置已生效：¥' + (d.priceCents / 100).toFixed(2) + ' · 试用 ' + d.trialLimit + ' 次 · 每通 ' + d.callLimitSec + ' 秒');
  } catch (e) {
    toast('保存失败：' + e.message);
  }
};

$('#logout').onclick = () => { localStorage.removeItem('yb_admin'); token = ''; showLogin(); };
$('#refresh').onclick = () => refresh();

$('#tabs').addEventListener('click', (e) => {
  const b = e.target.closest('button');
  if (b) loadTab(b.dataset.tab).catch((err) => toast(err.message));
});

$('#genBtn').onclick = async () => {
  try {
    const d = await api('/api/admin/codes', { body: { count: Number($('#genCount').value || 1), note: $('#genNote').value } });
    await navigator.clipboard.writeText(d.codes.join('\n')).catch(() => {});
    toast('生成了 ' + d.codes.length + ' 个，已复制');
    loadTab('codes');
  } catch (e) { toast(e.message); }
};

$('#codeRows').addEventListener('click', async (e) => {
  const b = e.target.closest('button');
  if (!b) return;
  if (b.dataset.copy) {
    await navigator.clipboard.writeText(b.dataset.copy).catch(() => {});
    toast('已复制');
  }
  if (b.dataset.revoke) {
    await api('/api/admin/codes/revoke', { body: { code: b.dataset.revoke } }).catch((err) => toast(err.message));
    toast('已解绑，可换设备激活');
    loadTab('codes');
  }
  if (b.dataset.drop) {
    await api('/api/admin/codes/revoke', { body: { code: b.dataset.drop, remove: true } }).catch((err) => toast(err.message));
    loadTab('codes');
  }
});

$('#trialRows').addEventListener('click', async (e) => {
  const b = e.target.closest('button');
  if (!b || !b.dataset.trial) return;
  await api('/api/admin/trials/reset', { body: { deviceId: b.dataset.trial } }).catch((err) => toast(err.message));
  toast('已清零');
  loadTab('trials');
});

$('#resetAll').onclick = async () => {
  if (!confirm('把所有设备的试用记录清零？')) return;
  await api('/api/admin/trials/reset', { body: { all: true } }).catch((err) => toast(err.message));
  loadTab('trials');
};

$('#saveApp').onclick = async () => {
  try {
    await api('/api/admin/app', { body: { version: $('#appVer').value, notes: $('#appNotes').value, url: '/app.apk' } });
    toast('保存了');
    loadTab('app');
  } catch (e) { toast(e.message); }
};

if (token) showApp(); else showLogin();
