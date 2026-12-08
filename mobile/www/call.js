const $ = (s) => document.querySelector(s);
const qs = new URLSearchParams(location.search);
const code = (qs.get('c') || localStorage.getItem('yb_code') || '').replace(/\D/g, '');
if (!code) location.replace('/');

// 打包成 APK / 独立 App 时，接口不在同源，用 meta 指定后端地址
const API_BASE = ((document.querySelector('meta[name="api-base"]') || {}).content || '').replace(/\/$/, '');

const deviceId = (() => {
  let id = localStorage.getItem('yb_device');
  if (!id) {
    id = crypto.randomUUID ? crypto.randomUUID() : String(Date.now()) + Math.random().toString(16).slice(2);
    localStorage.setItem('yb_device', id);
  }
  return id;
})();

const cfg = Object.assign(
  { mode: 'bridge', dsKey: '', mmKey: '', voice: '', persona: '', see: false, sound: true },
  JSON.parse(localStorage.getItem('yb_cfg') || '{}')
);
function saveCfg() { localStorage.setItem('yb_cfg', JSON.stringify(cfg)); }

const st = {
  token: '',
  character: { name: '…', avatar: '' },
  stream: null,
  pending: new Map(),
  history: [],
  sound: cfg.sound,
  see: cfg.see,
  startedAt: 0,
  speaking: false,
  es: null,
  sentAt: 0,
};

const toast = (t) => {
  const el = $('#toast');
  el.textContent = t;
  el.classList.add('on');
  clearTimeout(el._t);
  el._t = setTimeout(() => el.classList.remove('on'), 2600);
};

function setIcon(useId, name) {
  const el = $('#' + useId);
  if (!el) return;
  el.setAttribute('href', '#' + name);
  el.setAttributeNS('http://www.w3.org/1999/xlink', 'xlink:href', '#' + name);
}

/* ---------- net ---------- */
async function api(path, { method = 'POST', body, key } = {}) {
  const headers = { 'Content-Type': 'application/json' };
  if (st.token) headers.Authorization = 'Bearer ' + st.token;
  if (key) Object.assign(headers, key);
  const r = await fetch(API_BASE + path, { method, headers, body: body ? JSON.stringify(body) : undefined });
  const ct = r.headers.get('content-type') || '';
  const data = ct.includes('json') ? await r.json() : null;
  if (!r.ok) throw Object.assign(new Error((data && data.error) || 'HTTP ' + r.status), { status: r.status, data });
  return data;
}

/* ---------- pairing ---------- */
async function pair() {
  const r = await api('/api/pair/claim', { body: { code, deviceId } });
  st.token = r.token;
  localStorage.setItem('yb_tok_' + code, r.token);
  applyCharacter(r.character);
}

function applyCharacter(c) {
  if (!c) return;
  st.character = c;
  $('#name').textContent = c.name || '角色';
  $('#orbName').textContent = c.name || '';
  const orb = $('#orb');
  if (c.avatar && /^data:image\//.test(c.avatar)) {
    orb.innerHTML = '<img alt="">';
    orb.querySelector('img').src = c.avatar;
  } else {
    orb.textContent = (c.name || '·').slice(0, 1);
  }
}

/* ---------- SSE ---------- */
function openSSE() {
  if (st.es) st.es.close();
  const es = new EventSource(`${API_BASE}/api/events?code=${code}&token=${encodeURIComponent(st.token)}`);
  st.es = es;
  es.onmessage = (e) => {
    let m;
    try { m = JSON.parse(e.data); } catch { return; }
    if (m.type === 'hello' || m.type === 'claimed') applyCharacter(m.character);
    if (m.type === 'status') setThinking(m.state === 'thinking');
    if (m.type === 'reply') {
      const p = st.pending.get(m.seq);
      if (p) { clearTimeout(p.t); st.pending.delete(m.seq); p.resolve(m.text || ''); }
    }
    if (m.type === 'error') {
      const p = st.pending.get(m.seq);
      if (p) { clearTimeout(p.t); st.pending.delete(m.seq); p.reject(new Error(m.error || 'ta那边出错了')); }
    }
  };
  es.onerror = () => { $('#sub').textContent = '连接中断，重试中…'; };
}

/* ---------- camera ---------- */
async function startCam() {
  try {
    st.stream = await navigator.mediaDevices.getUserMedia({
      video: { facingMode: 'user', width: { ideal: 1280 }, height: { ideal: 720 } },
      audio: true,
    });
    const v = $('#cam');
    v.srcObject = st.stream;
    v.onloadeddata = () => {
      if (v.videoWidth) $('#pip').classList.add('on');
    };
    setTimeout(() => {
      if (!v.videoWidth) {
        $('#pip').classList.remove('on');
        toast('摄像头没画面，可以只打字');
      }
    }, 1600);
    $('#micBtn').disabled = false;
    return true;
  } catch (e) {
    toast('没拿到摄像头：' + (e.name || e.message) + '（可以只打字）');
    return false;
  }
}

function grab(max = 512) {
  const v = $('#cam');
  if (!v.videoWidth) return '';
  const side = Math.min(v.videoWidth, v.videoHeight);
  const sx = (v.videoWidth - side) / 2;
  const sy = (v.videoHeight - side) / 2;
  const c = document.createElement('canvas');
  c.width = c.height = max;
  c.getContext('2d').drawImage(v, sx, sy, side, side, 0, 0, max, max);
  return c.toDataURL('image/jpeg', 0.72);
}

/* ---------- voice out ---------- */
function browserSpeak(text) {
  if (!('speechSynthesis' in window)) return Promise.resolve();
  return new Promise((resolve) => {
    const u = new SpeechSynthesisUtterance(text);
    u.lang = 'zh-CN';
    u.rate = 1.02;
    u.pitch = 1.05;
    u.onend = u.onerror = () => resolve();
    speechSynthesis.cancel();
    speechSynthesis.speak(u);
  });
}

const audioEl = new Audio();
audioEl.preload = 'auto';

function playAudio(src) {
  return new Promise((resolve) => {
    const done = () => { audioEl.onended = audioEl.onerror = null; resolve(); };
    audioEl.onended = done;
    audioEl.onerror = done;
    audioEl.src = src;
    audioEl.play().catch(done);
  });
}

async function speak(text) {
  if (!st.sound || !text) return;
  setSpeaking(true);
  try {
    const r = await fetch(API_BASE + '/api/tts', {
      method: 'POST',
      headers: Object.assign(
        { 'Content-Type': 'application/json' },
        st.token ? { Authorization: 'Bearer ' + st.token } : {},
        cfg.mmKey ? { 'X-Minimax-Key': cfg.mmKey } : {}
      ),
      body: JSON.stringify({ text, voiceId: cfg.voice || undefined }),
    });
    if (r.ok) {
      const ct = r.headers.get('content-type') || '';
      if (ct.includes('json')) {
        const d = await r.json();
        if (d.url) { await playAudio(d.url); setSpeaking(false); return; }
      } else {
        await playAudio(URL.createObjectURL(await r.blob()));
        setSpeaking(false);
        return;
      }
    }
  } catch {}
  await browserSpeak(text);
  setSpeaking(false);
}

/* ---------- vision ---------- */
async function lookAhead() {
  const img = grab(512);
  if (!img) return '';
  try {
    const r = await api('/api/vision', {
      body: { image: img },
      key: cfg.dsKey ? { 'X-DeepSeek-Key': cfg.dsKey } : {},
    });
    return r.text || '';
  } catch (e) {
    toast('视觉没调通：' + e.message);
    return '';
  }
}

/* ---------- send ---------- */
function addSub(text, who) {
  const box = $('#subs');
  const el = document.createElement('div');
  el.className = 'sub' + (who === 'me' ? ' me' : '');
  el.textContent = text;
  box.appendChild(el);
  while (box.children.length > 3) box.removeChild(box.firstChild);
}

function setThinking(on) {
  const el = $('#orbStatus');
  el.textContent = on ? 'ta在想…' : '通话中';
  el.classList.toggle('thinking', on);
}

function setSpeaking(on) {
  st.speaking = on;
  $('#orbWrap').classList.toggle('speaking', on);
}

async function send(text) {
  text = (text || '').trim();
  if (!text) return;
  addSub(text, 'me');
  $('#text').value = '';
  st.sentAt = performance.now();

  if (cfg.mode === 'bridge') {
    let payload = text;
    if (st.see) {
      const desc = await lookAhead();
      if (desc) payload = `（视频里看到：${desc}）\n${text}`;
    }
    try {
      const r = await api('/api/turn', { body: { text: payload } });
      setThinking(true);
      const reply = await new Promise((resolve, reject) => {
        const t = setTimeout(() => {
          st.pending.delete(r.seq);
          reject(new Error('ta三十秒没回话，看看忆伴插件还在不在前台'));
        }, 30000);
        st.pending.set(r.seq, { resolve, reject, t });
      });
      setThinking(false);
      addSub(reply, 'her');
      await speak(reply);
    } catch (e) {
      setThinking(false);
      if (e.status === 402) {
        toast('试用用完了，回首页激活 9.9');
        setTimeout(() => (location.href = '/'), 1500);
        return;
      }
      toast(e.message);
    }
    return;
  }

  // 自带模型模式
  const content = st.see && grab() ? [{ type: 'text', text }, { type: 'image_url', image_url: { url: grab(512), detail: 'low' } }] : text;
  const messages = st.history.slice(-16).concat([{ role: 'user', content }]);
  try {
    setThinking(true);
    const r = await api('/api/chat', {
      body: { messages, persona: cfg.persona || '你是一个温柔、话不多的女孩，正在和对面视频通话。只用一两句口语回答。' },
      key: cfg.dsKey ? { 'X-DeepSeek-Key': cfg.dsKey } : {},
    });
    setThinking(false);
    st.history.push({ role: 'user', content: text }, { role: 'assistant', content: r.text });
    addSub(r.text, 'her');
    await speak(r.text);
  } catch (e) {
    setThinking(false);
    toast('模型没调通：' + e.message);
  }
}

/* ---------- speech in ---------- */
// 2026-12-08：语音分三层
//   1) 装了壳（Capacitor）→ 用系统本地识别（iOS SFSpeechRecognizer onDevice / 安卓 SpeechRecognizer 离线）
//   2) 浏览器自带（iPhone Safari 走苹果、安卓 Chrome 走 Google 国内基本不通）
//   3) 都没有 → 直接告诉用户这不是「没听清」，是该环境不支持
const SR = window.SpeechRecognition || window.webkitSpeechRecognition;
const NativeSpeech = (window.Capacitor && window.Capacitor.Plugins && window.Capacitor.Plugins.YbSpeech) || null;

let rec = null;
let nativeListening = false;

function speechMode() {
  if (NativeSpeech && NativeSpeech.isAvailable) return 'native';
  if (SR) return 'browser';
  return 'none';
}

async function initSpeech() {
  const $btn = $('#micBtn');
  const mode = speechMode();

  // 原生：问一下系统到底支不支持本地识别
  if (mode === 'native') {
    let ok = false;
    try {
      const r = await NativeSpeech.isAvailable();
      ok = !!(r && (r.available || r.offline));
    } catch (e) {
      ok = false;
    }
    if (!ok) {
      $btn.disabled = true;
      $btn.title = '这个系统没有本地语音识别（安卓需在系统里装离线语音包）';
      return;
    }
  }

  if (mode === 'none') {
    $btn.disabled = true;
    $btn.title = '这个浏览器没有语音识别，直接打字就行';
    return;
  }

  $btn.disabled = false;
  $btn.onclick = async () => {
    if (mode === 'native') {
      if (nativeListening) {
        try { await NativeSpeech.stop(); } catch (e) {}
        nativeListening = false;
        $btn.classList.remove('on');
        return;
      }
      nativeListening = true;
      $btn.classList.add('on');
      try {
        const r = await NativeSpeech.start({ lang: 'zh-CN', preferOffline: true });
        const t = (r && (r.text || '')) || '';
        if (t) send(t);
        else toast('没听到，再说一次');
      } catch (e) {
        toast('语音没启动：' + ((e && e.message) || e));
      } finally {
        nativeListening = false;
        $btn.classList.remove('on');
      }
      return;
    }

    // 浏览器自带
    if (rec) { rec.stop(); rec = null; $btn.classList.remove('on'); return; }
    rec = new SR();
    rec.lang = 'zh-CN';
    rec.interimResults = false;
    rec.maxAlternatives = 1;
    rec.onresult = (e) => {
      const t = e.results[0][0].transcript;
      if (t) send(t);
    };
    rec.onend = () => { rec = null; $btn.classList.remove('on'); };
    rec.onerror = (ev) => {
      const code = (ev && (ev.error || ev.message)) || 'unknown';
      const map = {
        'not-allowed': '没给麦克风权限',
        'service-not-allowed': '浏览器禁用了语音服务',
        'network': '浏览器连不上语音服务（Chrome 靠 Google，国内不通；装忆联 App 可用系统本地识别，或直接打字）',
        'no-speech': '没听到声音，再试一次',
        'audio-capture': '找不到麦克风',
        'aborted': '语音被中断',
      };
      toast(map[code] || ('语音出错：' + code));
      rec = null;
      try { $btn.classList.remove('on'); } catch (e) {}
    };
    try {
      rec.start();
      $btn.classList.add('on');
    } catch (e) {
      toast('语音没启动：' + (e.message || e));
      rec = null;
      $btn.classList.remove('on');
    }
  };
}

/* ---------- boot ---------- */
async function boot() {
  try {
    await pair();
  } catch (e) {
    $('#enterTitle').textContent = '配对码失效了';
    $('#enterText').textContent = '回忆伴插件里重新生成一个 6 位码，再打开这个页面。';
    $('#enterBtn').textContent = '回首页';
    $('#enterBtn').onclick = () => (location.href = '/');
    return;
  }
  openSSE();
  initSpeech();
  $('#sub').textContent = '已配对 · 点下方接通';
}

$('#enterBtn').onclick = async () => {
  $('#enterBtn').disabled = true;
  await startCam();
  $('#enter').classList.add('hide');
  st.startedAt = Date.now();
  setThinking(false);
  tick();
  $('#text').focus();
};

// 2026-12-08：试用每通限时 1 分钟；**已激活/会员不限时**（原来写死 60 秒，会员也被挂断）
const CALL_LIMIT_SEC = 60;

function isUnlimited() {
  return !!(st.licensed || st.plan === 'lifetime');
}

function tick() {
  if (!st.startedAt) return;
  const used = Math.floor((Date.now() - st.startedAt) / 1000);

  if (isUnlimited()) {
    // 会员：只显示已用时长，不倒数、不挂断
    $('#sub').textContent = String(Math.floor(used / 60)).padStart(2, '0') + ':' + String(used % 60).padStart(2, '0');
    setTimeout(tick, 1000);
    return;
  }

  const left = Math.max(0, CALL_LIMIT_SEC - used);
  $('#sub').textContent = String(Math.floor(left / 60)).padStart(2, '0') + ':' + String(left % 60).padStart(2, '0');
  if (used >= CALL_LIMIT_SEC) {
    toast('这通满 1 分钟了。激活后不限时');
    setTimeout(() => {
      try { $('#hangBtn').click(); } catch (e) { location.href = '/'; }
    }, 1600);
    return;
  }
  setTimeout(tick, 1000);
}

$('#send').onclick = () => send($('#text').value);
$('#text').addEventListener('keydown', (e) => { if (e.key === 'Enter') send($('#text').value); });

$('#eyeBtn').onclick = () => {
  st.see = !st.see;
  cfg.see = st.see;
  saveCfg();
  $('#eyeBtn').classList.toggle('on', st.see);
  setIcon('eyeUse', st.see ? 'i-eye-off' : 'i-eye');
  if (st.see) toast(cfg.mode === 'bridge' ? 'ta能看到画面，描述会写进聊天记录' : 'ta能看见画面');
};

$('#spkBtn').onclick = () => {
  st.sound = !st.sound;
  cfg.sound = st.sound;
  saveCfg();
  $('#spkBtn').classList.toggle('on', st.sound);
  setIcon('spkUse', st.sound ? 'i-speaker' : 'i-speaker-off');
  if (!st.sound) { try { audioEl.pause(); speechSynthesis.cancel(); } catch {} }
};

$('#hangBtn').onclick = () => {
  try { st.stream && st.stream.getTracks().forEach((t) => t.stop()); } catch {}
  try { st.es && st.es.close(); } catch {}
  location.href = '/';
};

$('#back').onclick = () => $('#hangBtn').click();

$('#gear').onclick = () => {
  $('#dsKey').value = cfg.dsKey;
  $('#mmKey').value = cfg.mmKey;
  $('#voice').value = cfg.voice;
  $('#persona').value = cfg.persona;
  [...$('#modeSeg').children].forEach((b) => b.classList.toggle('on', b.dataset.mode === cfg.mode));
  $('#sheet').classList.add('on');
};

$('#sheet').addEventListener('click', (e) => {
  if (e.target.id === 'sheet') $('#sheet').classList.remove('on');
});

/* ---------- 音色列表 ---------- */
$('#loadVoices').onclick = async () => {
  const key = $('#mmKey').value.trim() || cfg.mmKey;
  if (!key) return toast('先填 MiniMax Key');
  const btn = $('#loadVoices');
  btn.disabled = true;
  btn.textContent = '读取中';
  try {
    const r = await fetch(API_BASE + '/api/voices', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', 'X-Minimax-Key': key },
      body: '{}',
    });
    const d = await r.json();
    if (!r.ok) throw new Error(d.detail || d.error || '失败');
    const sel = $('#voiceSel');
    sel.innerHTML = '';
    const groups = [
      ['system', '系统音色'],
      ['clone', '我的复刻'],
      ['generated', '文生音色'],
    ];
    for (const [kind, label] of groups) {
      const list = (d.voices || []).filter((v) => v.kind === kind);
      if (!list.length) continue;
      const g = document.createElement('optgroup');
      g.label = label;
      for (const v of list) {
        const o = document.createElement('option');
        o.value = v.id;
        o.textContent = v.desc ? v.name + ' · ' + v.desc.slice(0, 20) : v.name;
        g.appendChild(o);
      }
      sel.appendChild(g);
    }
    sel.hidden = false;
    if (!$('#voice').value && d.voices && d.voices[0]) $('#voice').value = d.voices[0].id;
    btn.textContent = (d.voices || []).length + ' 个';
    toast('拉到 ' + (d.voices || []).length + ' 个音色');
  } catch (e) {
    toast('拉不到音色：' + e.message);
    btn.textContent = '读取';
  } finally {
    btn.disabled = false;
    setTimeout(() => { if (btn.textContent !== '读取') btn.textContent = '读取'; }, 2500);
  }
};

$('#voiceSel').onchange = (e) => {
  if (e.target.value) $('#voice').value = e.target.value;
};

$('#modeSeg').addEventListener('click', (e) => {  const b = e.target.closest('button');
  if (!b) return;
  cfg.mode = b.dataset.mode;
  [...$('#modeSeg').children].forEach((x) => x.classList.toggle('on', x === b));
});

$('#saveSheet').onclick = () => {
  cfg.dsKey = $('#dsKey').value.trim();
  cfg.mmKey = $('#mmKey').value.trim();
  cfg.voice = $('#voice').value.trim();
  cfg.persona = $('#persona').value.trim();
  saveCfg();
  $('#sheet').classList.remove('on');
  toast('保存了');
};

$('#eyeBtn').classList.toggle('on', st.see);
$('#spkBtn').classList.toggle('on', st.sound);
setIcon('eyeUse', st.see ? 'i-eye-off' : 'i-eye');
setIcon('spkUse', st.sound ? 'i-speaker' : 'i-speaker-off');

/* ---------- 全屏 / 主屏 ---------- */
const standalone =
  window.matchMedia('(display-mode: standalone)').matches ||
  window.matchMedia('(display-mode: fullscreen)').matches ||
  navigator.standalone === true;

if (standalone) {
  document.documentElement.classList.add('standalone');
  const fsBtn = $('#fsBtn');
  if (fsBtn) fsBtn.style.display = 'none';
}

$('#fsBtn').onclick = async () => {
  try {
    if (document.fullscreenElement) {
      await document.exitFullscreen();
    } else if (document.documentElement.requestFullscreen) {
      await document.documentElement.requestFullscreen({ navigationUI: 'hide' });
      try { await screen.orientation.lock('portrait'); } catch {}
    } else {
      toast('iOS 不支持网页全屏，用 Safari 的「添加到主屏幕」');
    }
  } catch (e) {
    toast('全屏没成功：' + (e.name || e.message));
  }
};

document.addEventListener('fullscreenchange', () => {
  setIcon('fsUse', document.fullscreenElement ? 'i-shrink' : 'i-expand');
});

if ('serviceWorker' in navigator && (location.protocol === 'https:' || /^(127\.0\.0\.1|localhost)$/.test(location.hostname))) {
  navigator.serviceWorker.register('/sw.js').catch(() => {});
}

boot();
