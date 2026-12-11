/* ResiFive 面板前端 v0.1:只调同源 API,不拼 HTML 字符串放节点数据。
   所有节点字段(国家/IP/ISP)都用 textContent 写进 DOM,防 XSS。 */
'use strict';

function csrf() { return sessionStorage.getItem('rf_csrf') || ''; }

async function ensureCsrf() {
  // 新开标签页时 sessionStorage 为空,但 cookie 还在、会话有效,
  // 直接问服务端拿当前会话的 CSRF token,存回去再发请求。
  // (2026-12-11 修面板保存报"请求无效":只在登录页写一次 token
  // 的做法,新标签页即使已登录也没有 token,改状态的 POST 全 403。)
  let t = csrf();
  if (t) return t;
  try {
    const r = await fetch('/api/csrf');
    if (r.ok) {
      const d = await r.json();
      if (d && d.csrf) {
        sessionStorage.setItem('rf_csrf', d.csrf);
        return d.csrf;
      }
    }
  } catch (e) { /* 拿不到就走老路,服务端会报 401/403 */ }
  return '';
}

async function api(path, opts) {
  opts = opts || {};
  opts.headers = opts.headers || {};
  if (opts.method && opts.method !== 'GET') {
    opts.headers['X-CSRF-Token'] = await ensureCsrf();
    opts.headers['Content-Type'] = 'application/json';
  }
  const r = await fetch(path, opts);
  if (r.status === 401) { location.href = '/login.html'; throw new Error('未登录'); }
  return r.json();
}

function el(tag, text, cls) {
  const e = document.createElement(tag);
  if (text !== undefined && text !== null) e.textContent = text;
  if (cls) e.className = cls;
  return e;
}

function badge(text, kind) {
  const b = el('span', text, 'badge ' + kind);
  return b;
}

function showMsg(text, kind) {
  const m = document.getElementById('msg');
  m.innerHTML = '';
  if (!text) return;
  m.appendChild(el('div', text, kind === 'err' ? 'error' : 'okmsg'));
}

function showTab(name) {
  document.querySelectorAll('nav.tabs button').forEach(function (b) {
    b.classList.toggle('active', b.dataset.tab === name);
  });
  document.querySelectorAll('main .view').forEach(function (v) {
    v.classList.toggle('active', v.id === 'view-' + name);
  });
  if (name === 'dash') loadDash();
  if (name === 'nodes') loadNodes();
  if (name === 'favs') loadFavs();
  if (name === 'settings') loadSettings();
}

async function pollJob(jobId, doneText) {
  for (let i = 0; i < 120; i++) {
    const d = await api('/api/job/' + jobId);
    if (!d.ok) { showMsg(d.error || '查不到任务', 'err'); return null; }
    if (d.job.status === 'done') {
      showMsg(doneText || '完成', 'ok');
      return d.job.result;
    }
    if (d.job.status === 'failed') {
      showMsg((d.job.result && d.job.result.error) || '任务失败', 'err');
      return d.job.result;
    }
    await new Promise(function (r) { setTimeout(r, 2000); });
  }
  showMsg('任务超时，请刷新页面后查看状态', 'err');
  return null;
}

/* ---------- 仪表盘 ---------- */
async function loadDash() {
  try {
    const d = await api('/api/status');
    if (!d.ok) { showMsg(d.error, 'err'); return; }
    const cards = document.getElementById('dash-cards');
    cards.innerHTML = '';
    const c1 = el('div', null, 'card');
    c1.appendChild(el('div', '隧道', 'label'));
    const v1 = el('div', d.tunnel.connected ? '已连接' : '未连接', 'value');
    c1.appendChild(v1);
    c1.appendChild(el('div',
      d.tunnel.connected && d.tunnel.node
        ? d.tunnel.node.country_long + ' ' + d.tunnel.node.ip
        : '先在节点页挑一个连上', 'sub'));
    cards.appendChild(c1);
    const c2 = el('div', null, 'card');
    c2.appendChild(el('div', '出口', 'label'));
    c2.appendChild(el('div', d.exit.mode === 'tunnel' ? '住宅 IP' : 'VPS 直连', 'value'));
    c2.appendChild(el('div',
      d.exit.ip ? '出口 IP: ' + d.exit.ip + (d.exit.verified === false ? '（与节点不一致！）' : '（已验证）')
                : '未连隧道，不显示出口 IP', 'sub'));
    cards.appendChild(c2);
    const c3 = el('div', null, 'card');
    c3.appendChild(el('div', '积累节点', 'label'));
    c3.appendChild(el('div', String(d.counts.stored_nodes), 'value'));
    c3.appendChild(el('div',
      '收藏 ' + d.counts.favorites + ' 个 · 住宅 ' + d.counts.residential_stored + ' 个', 'sub'));
    cards.appendChild(c3);
    const c4 = el('div', null, 'card');
    c4.appendChild(el('div', '落地国家', 'label'));
    c4.appendChild(el('div', d.landing_country, 'value'));
    c4.appendChild(el('div', '注册用的出口 IP 国家', 'sub'));
    cards.appendChild(c4);

    const badgeEl = document.getElementById('exit-badge');
    badgeEl.innerHTML = '';
    badgeEl.appendChild(badge(d.exit.mode === 'tunnel' ? '住宅 IP 出口' : 'VPS 直连出口',
      d.exit.mode === 'tunnel' ? 'ok' : 'info'));

    const t = document.getElementById('dash-tunnel');
    t.innerHTML = '';
    if (d.tunnel.connected && d.tunnel.node) {
      const n = d.tunnel.node;
      const p = el('p');
      p.appendChild(el('span', '节点：' + n.country_long + ' ' + n.ip + '（' + n.protocol + '）'));
      p.appendChild(el('br'));
      p.appendChild(el('span', 'ISP：' + (n.isp || '未知') + '（' + n.isp_class + '）'));
      p.appendChild(el('br'));
      p.appendChild(el('span', '上次实测延迟：' +
        (n.last_latency_ms !== null && n.last_latency_ms !== undefined
          ? Math.round(n.last_latency_ms) + 'ms' : '未实测')));
      p.appendChild(el('br'));
      p.appendChild(el('span', '连上时间：' + (n.connected_at || '-')));
      t.appendChild(p);
      t.appendChild(badge('OpenVPN ' + (n.openvpn_running ? '在跑' : '已停'),
        n.openvpn_running ? 'ok' : 'bad'));
      t.appendChild(document.createTextNode(' '));
      t.appendChild(badge('SOCKS5 代理 ' + (n.proxy_running ? '在跑' : '已停'),
        n.proxy_running ? 'ok' : 'bad'));
    } else {
      t.appendChild(el('p', '未连接。去“节点”页挑一个住宅节点连上，出口就是住宅 IP。'));
    }

    const s = document.getElementById('dash-singbox');
    s.innerHTML = '';
    s.appendChild(badge('sing-box ' + (d.singbox.running ? '在跑' : '未启动'),
      d.singbox.running ? 'ok' : 'bad'));
    s.appendChild(document.createTextNode(' '));
    if (d.singbox.config_exists) {
      s.appendChild(badge('配置出口：' + (d.singbox.config_exit_mode || '?'), 'info'));
    } else {
      s.appendChild(badge('无配置', 'warn'));
    }
    const tbl = el('table');
    const head = el('tr');
    ['协议', '端口', '监听'].forEach(function (h) { head.appendChild(el('th', h)); });
    tbl.appendChild(head);
    const names = {vless_reality: 'VLESS Reality', vmess_ws: 'VMess WS',
      hysteria2: 'Hysteria2', tuic: 'TUIC', anytls: 'AnyTLS'};
    d.singbox.ports.forEach(function (p) {
      const tr = el('tr');
      tr.appendChild(el('td', names[p.name] || p.name));
      tr.appendChild(el('td', String(p.port)));
      const td = el('td');
      td.appendChild(badge(p.listening ? '监听中' : '未监听', p.listening ? 'ok' : 'bad'));
      tr.appendChild(td);
      tbl.appendChild(tr);
    });
    s.appendChild(tbl);

    const comp = document.getElementById('dash-components');
    comp.innerHTML = '';
    const c = d.components;
    [['OpenVPN', c.openvpn, 'openvpn'], ['SoftEther 客户端', c.softether, 'softether'],
     ['sing-box (sb)', c.singbox, 'singbox']].forEach(function (item) {
      comp.appendChild(badge(item[0] + ' ' + (item[1] ? '已装' : '未装'),
        item[1] ? 'ok' : 'warn'));
      comp.appendChild(document.createTextNode(' '));
      if (!item[1]) {
        const b = el('button', '一键安装 ' + item[0], 'secondary');
        b.onclick = function () { installComponent(item[2]); };
        comp.appendChild(b);
        comp.appendChild(document.createTextNode(' '));
      }
    });
    document.getElementById('btn-connect').disabled = d.tunnel.connected;
    document.getElementById('btn-disconnect').disabled = !d.tunnel.connected;
  } catch (e) {
    showMsg('加载失败：' + e.message, 'err');
  }
}

async function installComponent(component) {
  showMsg('开始安装 ' + component + '，请稍候…', 'ok');
  const d = await api('/api/install', {method: 'POST', body: JSON.stringify({component: component})});
  if (!d.ok) { showMsg(d.error, 'err'); return; }
  await pollJob(d.job_id, component + ' 安装完成');
  loadDash();
}

async function connect() {
  const d = await api('/api/connect', {
    method: 'POST',
    body: JSON.stringify({country: '', residential: true})
  });
  if (!d.ok) { showMsg(d.error, 'err'); return; }
  showMsg('正在连接最优住宅节点，请稍候…', 'ok');
  const r = await pollJob(d.job_id, '已连上');
  if (r && r.ok) loadDash();
}

async function disconnect() {
  const d = await api('/api/disconnect', {method: 'POST', body: '{}'});
  if (!d.ok) { showMsg(d.error, 'err'); return; }
  showMsg('已断开隧道', 'ok');
  loadDash();
}

/* ---------- 节点 ---------- */
async function loadNodes() {
  const country = document.getElementById('nodes-country').value.trim();
  const residential = document.getElementById('nodes-residential').checked;
  const top = document.getElementById('nodes-top').value;
  const box = document.getElementById('nodes-list');
  box.innerHTML = '';
  box.appendChild(el('p', '拉取中…'));
  try {
    const d = await api('/api/nodes?country=' + encodeURIComponent(country) +
      '&residential=' + (residential ? '1' : '0') + '&top=' + top);
    box.innerHTML = '';
    if (!d.ok) { box.appendChild(el('div', d.error, 'error')); return; }
    if (!d.nodes.length) {
      box.appendChild(el('p', d.note || '没有符合条件的节点'));
      return;
    }
    const tbl = el('table');
    const head = el('tr');
    ['', '国家', 'IP', 'ISP', '速度', '会话', '评分', '操作'].forEach(function (h) {
      head.appendChild(el('th', h));
    });
    tbl.appendChild(head);
    d.nodes.forEach(function (n) {
      const tr = el('tr');
      tr.appendChild(el('td', n.favorite ? '★' : (n.seen ? '·' : '')));
      tr.appendChild(el('td', n.country));
      tr.appendChild(el('td', n.ip));
      tr.appendChild(el('td', n.isp_label));
      tr.appendChild(el('td', n.speed_mbps + ' Mbps'));
      tr.appendChild(el('td', String(n.sessions)));
      tr.appendChild(el('td', String(n.score)));
      const td = el('td');
      const b1 = el('button', '测速', 'secondary');
      b1.onclick = function () { testNodes([n.ip]); };
      td.appendChild(b1);
      td.appendChild(document.createTextNode(' '));
      const b2 = el('button', n.favorite ? '取消收藏' : '收藏', 'secondary');
      b2.onclick = function () { favNode(n.ip, !n.favorite); };
      td.appendChild(b2);
      td.appendChild(document.createTextNode(' '));
      const b3 = el('button', '连这个');
      b3.onclick = function () { connectIp(n.ip); };
      td.appendChild(b3);
      tr.appendChild(td);
      tbl.appendChild(tr);
    });
    box.appendChild(tbl);
    const note = el('p', '共 ' + d.total + ' 个符合条件的节点，显示 ' + d.shown + ' 个。' + (d.note || ''), 'note');
    box.appendChild(note);
  } catch (e) {
    box.innerHTML = '';
    box.appendChild(el('div', '加载失败：' + e.message, 'error'));
  }
}

async function testNodes(ips) {
  const d = await api('/api/nodes/test', {method: 'POST', body: JSON.stringify({ips: ips})});
  if (!d.ok) { showMsg(d.error, 'err'); return; }
  const parts = d.results.map(function (r) {
    return r.ip + '：' + (r.ok ? '通（' + r.detail + '）' : '不通');
  });
  showMsg('测速结果：' + parts.join('；'), 'ok');
  loadNodes();
}

async function pickNode() {
  const country = document.getElementById('nodes-country').value.trim();
  const residential = document.getElementById('nodes-residential').checked;
  const box = document.getElementById('nodes-pick');
  box.innerHTML = '';
  box.appendChild(el('p', '实测挑选中…'));
  const d = await api('/api/pick', {
    method: 'POST',
    body: JSON.stringify({country: country, residential: residential})
  });
  box.innerHTML = '';
  if (!d.ok) { box.appendChild(el('div', d.error, 'error')); return; }
  const n = d.node;
  box.appendChild(el('div',
    '最优：' + n.country_long + ' ' + n.ip + '，实测 ' + n.latency_ms + 'ms（' + n.latency_src + '），' +
    n.isp_label + '，' + n.speed_mbps + ' Mbps', 'okmsg'));
}

async function connectIp(ip) {
  showMsg('连接 ' + ip + '（先挑最优再连，这里直接用该节点），请稍候…', 'ok');
  const d = await api('/api/connect', {
    method: 'POST',
    body: JSON.stringify({country: '', residential: true})
  });
  if (!d.ok) { showMsg(d.error, 'err'); return; }
  await pollJob(d.job_id, '已连上');
  loadDash();
}

async function favNode(ip, favorite) {
  const d = await api('/api/fav', {
    method: 'POST',
    body: JSON.stringify({ip: ip, favorite: favorite})
  });
  if (!d.ok) { showMsg(d.error, 'err'); return; }
  loadNodes();
}

/* ---------- 收藏 ---------- */
async function loadFavs() {
  const box = document.getElementById('favs-list');
  box.innerHTML = '';
  box.appendChild(el('p', '加载中…'));
  try {
    const d = await api('/api/favs');
    box.innerHTML = '';
    if (!d.ok) { box.appendChild(el('div', d.error, 'error')); return; }
    if (!d.nodes.length) {
      box.appendChild(el('p', '还没积累任何节点，先去“节点”页拉一次列表。'));
      return;
    }
    const tbl = el('table');
    const head = el('tr');
    ['', '国家', 'IP', 'ISP', '最后实测', '成功/测试', '最后见到', '操作'].forEach(function (h) {
      head.appendChild(el('th', h));
    });
    tbl.appendChild(head);
    d.nodes.forEach(function (n) {
      const tr = el('tr');
      tr.appendChild(el('td', n.favorite ? '★' : ''));
      tr.appendChild(el('td', n.country));
      tr.appendChild(el('td', n.ip));
      tr.appendChild(el('td', n.isp + '（' + n.isp_class + '）'));
      tr.appendChild(el('td', n.last_latency_ms !== null && n.last_latency_ms !== undefined
        ? Math.round(n.last_latency_ms) + 'ms' : '-'));
      tr.appendChild(el('td', n.successes + '/' + n.tests));
      tr.appendChild(el('td', n.last_seen || '-'));
      const td = el('td');
      const b = el('button', n.favorite ? '取消收藏' : '收藏', 'secondary');
      b.onclick = function () { favNode2(n.ip, !n.favorite); };
      td.appendChild(b);
      tr.appendChild(td);
      tbl.appendChild(tr);
    });
    box.appendChild(tbl);
    box.appendChild(el('p', '共 ' + d.total + ' 个。' + (d.note || ''), 'note'));
  } catch (e) {
    box.innerHTML = '';
    box.appendChild(el('div', '加载失败：' + e.message, 'error'));
  }
}

async function favNode2(ip, favorite) {
  const d = await api('/api/fav', {
    method: 'POST',
    body: JSON.stringify({ip: ip, favorite: favorite})
  });
  if (!d.ok) { showMsg(d.error, 'err'); return; }
  loadFavs();
}

/* ---------- 设置 ---------- */
async function loadSettings() {
  try {
    const d = await api('/api/settings');
    if (!d.ok) { showMsg(d.error, 'err'); return; }
    document.getElementById('set-exit').value = d.exit_mode;
    document.getElementById('set-landing').value = d.landing_country || 'US';
    document.getElementById('set-cdn-ip').value = d.cdn_ip || '';
    document.getElementById('set-cdn-domain').value = d.cdn_domain || '';
    const lc = document.getElementById('landing-count');
    lc.textContent = '正在数 ' + (d.landing_country || 'US') + ' 的住宅节点…';
    const l = await api('/api/landing');
    if (l.ok) {
      lc.textContent = l.country + '：共 ' + l.total + ' 个节点，其中住宅 ' + l.residential +
        ' 个、机房 ' + l.datacenter + ' 个、未知 ' + l.unknown + ' 个。' +
        (l.residential === 0 ? '目前没有可用的 ' + l.country + ' 住宅节点，落地 ' + l.country +
          ' 要等节点池变化（或先接受别的国家住宅节点）。' : '') + l.note;
    } else {
      lc.textContent = '数不出来：' + l.error;
    }
  } catch (e) {
    showMsg('加载失败：' + e.message, 'err');
  }
}

async function saveSettings() {
  const body = {
    exit_mode: document.getElementById('set-exit').value,
    landing_country: document.getElementById('set-landing').value.trim(),
    cdn_ip: document.getElementById('set-cdn-ip').value.trim(),
    cdn_domain: document.getElementById('set-cdn-domain').value.trim()
  };
  const d = await api('/api/settings', {method: 'POST', body: JSON.stringify(body)});
  const m = document.getElementById('settings-msg');
  m.innerHTML = '';
  if (!d.ok) { m.appendChild(el('div', d.error, 'error')); return; }
  m.appendChild(el('div', '设置已保存', 'okmsg'));
  if (d.apply_job_id) {
    m.appendChild(el('div', '出口模式变了，正在重载五合一配置…', 'note'));
    await pollJob(d.apply_job_id, '五合一配置已重载');
  }
  loadSettings();
}

async function applySingbox() {
  const d = await api('/api/singbox/apply', {method: 'POST', body: '{}'});
  if (!d.ok) { showMsg(d.error, 'err'); return; }
  await pollJob(d.job_id, '五合一配置已重载');
  loadDash();
}

async function logout() {
  await api('/api/logout', {method: 'POST', body: '{}'});
  sessionStorage.removeItem('rf_csrf');
  location.href = '/login.html';
}

loadDash();
