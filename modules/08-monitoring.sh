#!/bin/bash
# ============================================================
#  vipies — 08-monitoring.sh
#  Monitoring layanan + notif Telegram, satu script monitor.js (cron tiap 10 menit)
#  Credentials disimpan di /etc/vipies.conf (dibaca saat cron,
#  karena cron tidak mewarisi env dari setup.sh)
# ============================================================
set -euo pipefail
cd "$(dirname "$0")/.."
source modules/lib.sh

# Tulis file config terpusat TANPA menimpa nilai yang sudah ada.
# Dulu modul ini menimpa /etc/vipies.conf utuh: ADMINER_PASS hilang dan
# R2_REMOTE_NAME/R2_BUCKET balik ke default r2/hermes bila .env belum
# lengkap (2026-12-14). Nilai lama dipertahankan, .env hanya mengisi
# yang kosong, kunci lain yang sudah ada tidak dihapus.
step "Menulis /etc/vipies.conf (credentials utk cron)..."
mkdir -p /etc/vipies
OLD_CONF=""
[ -f /etc/vipies.conf ] && OLD_CONF=$(cat /etc/vipies.conf)
old_val() { echo "$OLD_CONF" | grep "^$1=" | head -1 | cut -d= -f2- || true; }
TG_BOT_TOKEN="${TG_BOT_TOKEN:-$(old_val TG_BOT_TOKEN)}"
TG_CHAT_ID="${TG_CHAT_ID:-$(old_val TG_CHAT_ID)}"
R2_REMOTE_NAME="${R2_REMOTE_NAME:-${BACKUP_REMOTE_NAME:-$(old_val R2_REMOTE_NAME)}}"
R2_BUCKET="${R2_BUCKET:-${BACKUP_BUCKET:-$(old_val R2_BUCKET)}}"
SITE_URL="${SITE_URL:-$(old_val SITE_URL)}"
CF_API_TOKEN="${CF_API_TOKEN:-$(old_val CF_API_TOKEN)}"
ADMINER_PASS="${ADMINER_PASS:-$(old_val ADMINER_PASS)}"
BACKUP_RETENTION_DAYS="${BACKUP_RETENTION_DAYS:-$(old_val BACKUP_RETENTION_DAYS)}"
cat > /etc/vipies.conf <<CONF
# vipies — credentials (dibaca oleh script yang jalan via cron)
# Di-generate otomatis oleh setup.sh dari .env. JANGAN edit manual.
TG_BOT_TOKEN=${TG_BOT_TOKEN:-}
TG_CHAT_ID=${TG_CHAT_ID:-}
R2_REMOTE_NAME=${R2_REMOTE_NAME:-r2}
R2_BUCKET=${R2_BUCKET:-hermes}
BACKUP_RETENTION_DAYS=${BACKUP_RETENTION_DAYS:-14}
ADMINER_PASS=${ADMINER_PASS:-}
SITE_URL=${SITE_URL:-https://www.seribukafetrk.com}
CF_API_TOKEN=${CF_API_TOKEN:-}
CONF
chmod 600 /etc/vipies.conf
ok "/etc/vipies.conf ditulis (chmod 600)"

# Satu monitor saja: monitor.js (vipies-monitor bash dihapus 19 Des 2026,
# logika rangkuman server + backup terakhir digabung ke monitor.js).
step "Membuat monitor Node standalone (/var/www/monitor.js)..."
cat > /var/www/monitor.js <<'MONJS'
const https = require('https');
const os = require('os');
const fs = require('fs');
const { execSync } = require('child_process');

// Token & config dibaca dari /etc/vipies.conf (dibuat modul 08 dari .env saat install)
function readConf(key) {
  try {
    const txt = fs.readFileSync('/etc/vipies.conf', 'utf8');
    const m = txt.match(new RegExp('^' + key + '=(.*)$', 'm'));
    if (m && m[1]) return m[1].trim();
  } catch (e) {}

  // Fallback khusus CF_API_TOKEN dari /root/.cf/cache-token jika ada
  if (key === 'CF_API_TOKEN') {
    try {
      if (fs.existsSync('/root/.cf/cache-token')) {
        return fs.readFileSync('/root/.cf/cache-token', 'utf8').trim();
      }
    } catch (e) {}
  }

  return '';
}

const BOT_TOKEN = readConf('TG_BOT_TOKEN');
const CHAT_ID = readConf('TG_CHAT_ID');
const CF_TOKEN = readConf('CF_API_TOKEN');

if (!BOT_TOKEN || !CHAT_ID) {
  console.error('TG_BOT_TOKEN / TG_CHAT_ID kosong di /etc/vipies.conf');
  process.exit(1);
}

// State failover Cloudflare (hysteresis counter & last status)
const CF_STATE_FILE = '/etc/vipies/cf_state.json';

function readCfState() {
  try {
    if (fs.existsSync(CF_STATE_FILE)) {
      return JSON.parse(fs.readFileSync(CF_STATE_FILE, 'utf8'));
    }
  } catch (e) {}
  return {
    last_status: 'unknown',
    current_mode: 'unknown', // 'orange' | 'grey'
    degraded_count: 0,
    operational_count: 0,
    last_action: null,
    last_action_time: null
  };
}

function writeCfState(state) {
  try {
    fs.mkdirSync('/etc/vipies', { recursive: true });
    fs.writeFileSync(CF_STATE_FILE, JSON.stringify(state, null, 2), 'utf8');
  } catch (e) {
    console.error('Gagal menulis cf_state.json:', e.message);
  }
}

// Request helper Cloudflare API
function cfApiRequest(path, method = 'GET', body = null) {
  return new Promise((resolve, reject) => {
    if (!CF_TOKEN) return resolve({ success: false, errors: ['CF_API_TOKEN not set'] });
    const payload = body ? JSON.stringify(body) : null;
    const req = https.request({
      hostname: 'api.cloudflare.com',
      path: '/client/v4' + path,
      method: method,
      headers: {
        'Authorization': 'Bearer ' + CF_TOKEN,
        'Content-Type': 'application/json',
        'User-Agent': 'vipies-monitor/1.0',
        ...(payload ? { 'Content-Length': Buffer.byteLength(payload) } : {})
      },
      agent: false
    }, (res) => {
      let data = '';
      res.on('data', chunk => data += chunk);
      res.on('end', () => {
        try {
          resolve(JSON.parse(data));
        } catch (e) {
          reject(e);
        }
      });
    });
    req.on('error', reject);
    req.setTimeout(15000, () => {
      req.destroy();
      reject(new Error('CF API timeout'));
    });
    if (payload) req.write(payload);
    req.end();
  });
}

// Cek status Cloudflare StatusPage (Jakarta CGK)
function checkCgkStatus() {
  return new Promise((resolve) => {
    const req = https.request({
      hostname: 'www.cloudflarestatus.com',
      path: '/api/v2/summary.json',
      method: 'GET',
      headers: { 'User-Agent': 'vipies-monitor/1.0' },
      agent: false
    }, (res) => {
      let data = '';
      res.on('data', chunk => data += chunk);
      res.on('end', () => {
        try {
          const json = JSON.parse(data);
          const cgk = json.components ? json.components.find(c => c.name && c.name.includes('Jakarta')) : null;
          resolve(cgk ? cgk.status : 'unknown');
        } catch (e) {
          resolve('unknown');
        }
      });
    });
    req.on('error', () => resolve('unknown'));
    req.setTimeout(10000, () => {
      req.destroy();
      resolve('unknown');
    });
    req.end();
  });
}

// Dapatkan semua domain aktif yang di-host di server ini
function getManagedDomains() {
  try {
    const out = execSync("grep -h 'server_name' /etc/nginx/sites-enabled/* | grep -v 'server_name _;' | tr -s ' ' | sed 's/^ *server_name //' | tr ' ' '\\n' | sort -u").toString();
    const sites = out.split('\n').map(s => s.trim().replace(/;$/, '')).filter(s => s && s !== '_' && s !== 'example.com' && s.indexOf('#') !== 0);
    const seen = {};
    return sites.map(s => s.replace(/^www\./, '')).filter(s => {
      if (seen[s]) return false;
      seen[s] = true;
      return true;
    });
  } catch (e) {
    return [];
  }
}

// Update DNS records Cloudflare (Orange <-> Grey)
async function setCloudflareProxy(targetProxied) {
  if (!CF_TOKEN) {
    console.error('CF_API_TOKEN tidak ditemukan, lewati DNS failover.');
    return { success: false, changed: 0, failed: 0 };
  }

  const domains = getManagedDomains();
  let changed = 0;
  let failed = 0;
  const targetNames = [];

  try {
    const zonesResp = await cfApiRequest('/zones?per_page=50');
    if (!zonesResp || !zonesResp.result) {
      console.error('Gagal mengambil daftar zona CF:', zonesResp ? zonesResp.errors : 'null');
      return { success: false, changed: 0, failed: 0 };
    }

    for (const zone of zonesResp.result) {
      // Cek apakah zone ini mengelola salah satu domain/subdomain di server ini
      const isManagedZone = domains.some(d => d === zone.name || d.endsWith('.' + zone.name));
      if (!isManagedZone) continue;

      const recsResp = await cfApiRequest('/zones/' + zone.id + '/dns_records?per_page=100');
      if (!recsResp || !recsResp.result) continue;

      for (const rec of recsResp.result) {
        if (!['A', 'CNAME'].includes(rec.type)) continue;

        // Hanya ubah record yang relevan dengan domain yang di-serve Nginx
        const matchesDomain = domains.some(d => rec.name === d || rec.name === 'www.' + d);
        if (!matchesDomain) continue;

        if (rec.proxied !== targetProxied) {
          try {
            const patchResp = await cfApiRequest('/zones/' + zone.id + '/dns_records/' + rec.id, 'PATCH', {
              proxied: targetProxied
            });
            if (patchResp && patchResp.success) {
              changed++;
              targetNames.push(rec.name);
            } else {
              failed++;
            }
          } catch (e) {
            failed++;
          }
        }
      }
    }
  } catch (e) {
    console.error('Error saat proses setCloudflareProxy:', e.message);
  }

  return { success: failed === 0, changed, failed, targetNames };
}

// Logika failover otomatis dengan hysteresis
async function evaluateCloudflareFailover() {
  if (!CF_TOKEN) return null;

  const cgkStatus = await checkCgkStatus();
  if (cgkStatus === 'unknown') return null;

  const state = readCfState();
  let eventNotice = null;

  if (cgkStatus === 'degraded_performance' || cgkStatus === 'partial_outage' || cgkStatus === 'major_outage') {
    state.degraded_count = (state.degraded_count || 0) + 1;
    state.operational_count = 0;

    // Hysteresis: butuh 2x berturut-turut terdeteksi degraded
    if (state.degraded_count >= 2 && state.current_mode !== 'grey') {
      const res = await setCloudflareProxy(false);
      state.current_mode = 'grey';
      state.last_action = 'SWITCH_TO_GREY';
      state.last_action_time = new Date().toISOString();
      eventNotice = `🚨 <b>Cloudflare Failover: GREY CLOUD Aktif</b>\n` +
        `• Status CGK (Jakarta): <code>${cgkStatus}</code> (terdeteksi ${state.degraded_count}x)\n` +
        `• DNS diubah: <b>DNS-Only (Grey)</b> direct origin\n` +
        `• Rekord diperbarui: ${res.changed} record (gagal: ${res.failed})\n` +
        `• Web tetap aman dilayani langsung via Nginx origin cache.`;
    }
  } else if (cgkStatus === 'operational') {
    state.operational_count = (state.operational_count || 0) + 1;
    state.degraded_count = 0;
    // Inisialisasi mode: operational dari unknown berarti DNS oren, tanpa ubah DNS
    if (state.current_mode === 'unknown') state.current_mode = 'orange';

    // Hysteresis: butuh 3x berturut-turut stabil operational
    if (state.operational_count >= 3 && state.current_mode === 'grey') {
      const res = await setCloudflareProxy(true);
      state.current_mode = 'orange';
      state.last_action = 'SWITCH_TO_ORANGE';
      state.last_action_time = new Date().toISOString();
      eventNotice = `✅ <b>Cloudflare Recovery: ORANGE CLOUD Aktif</b>\n` +
        `• Status CGK (Jakarta): <code>operational</code> (stabil ${state.operational_count}x)\n` +
        `• DNS diubah: <b>Proxied (Orange)</b> via Cloudflare CDN & WAF\n` +
        `• Rekord diperbarui: ${res.changed} record (gagal: ${res.failed})\n` +
        `• Edge caching dan proteksi Cloudflare kembali normal.`;
    }
  }

  state.last_status = cgkStatus;
  writeCfState(state);

  return { cgkStatus, state, eventNotice };
}

// Daftar situs: dari SITES di conf (comma-sep), fallback auto-detect nginx sites-enabled
function getSites() {
  const fromConf = readConf('SITES');
  if (fromConf) return fromConf.split(',').map(s => s.trim()).filter(Boolean);
  const sites = getManagedDomains();
  return sites.length > 0 ? sites : ['seribukafetrk.com'];
}

function checkSite(url) {
  return new Promise(function(resolve) {
    var done = false;
    var req = https.get('https://' + url, { agent: false }, function(res) {
      done = true;
      var ok = res.statusCode === 200 || res.statusCode === 301 || res.statusCode === 302;
      resolve({ url: url, status: ok ? '✅ Online' : '⚠️ Status ' + res.statusCode });
      res.resume();
    });
    req.on('error', function() {
      if (!done) { done = true; resolve({ url: url, status: '🔴 DOWN' }); }
    });
    req.setTimeout(8000, function() {
      if (!done) {
        done = true;
        req.destroy();
        resolve({ url: url, status: '⏱️ Timeout' });
      }
    });
  });
}

function sendTelegram(msg) {
  return new Promise((resolve) => {
    const body = JSON.stringify({ chat_id: CHAT_ID, text: msg, parse_mode: 'HTML' });
    const req = https.request({
      hostname: 'api.telegram.org',
      path: '/bot' + BOT_TOKEN + '/sendMessage',
      method: 'POST',
      headers: { 'Content-Type': 'application/json', 'Content-Length': Buffer.byteLength(body) },
      agent: false
    }, (res) => {
      res.resume();
      resolve();
    });
    req.on('error', (e) => {
      console.error('Telegram send error:', e.message);
      resolve();
    });
    req.write(body);
    req.end();
  });
}

function readCpu() {
  const s = fs.readFileSync('/proc/stat', 'utf8').split('\n')[0];
  const v = s.split(/\s+/).slice(1).map(Number);
  const user = v[0] || 0;
  const nice = v[1] || 0;
  const system = v[2] || 0;
  const idle = v[3] || 0;
  const iowait = v[4] || 0;
  const irq = v[5] || 0;
  const softirq = v[6] || 0;
  const steal = v[7] || 0;
  const total = v.reduce((a, b) => a + b, 0);
  return { user: user + nice, system, idle: idle + iowait, steal, total };
}

function getStats() {
  const totalMem = os.totalmem();
  const freeMem = os.freemem();
  const usedMem = totalMem - freeMem;
  const memPct = ((usedMem / totalMem) * 100).toFixed(1);
  const ramStr = (usedMem / 1024 / 1024).toFixed(0) + 'MB/' + (totalMem / 1024 / 1024).toFixed(0) + 'MB (' + memPct + '%)';

  // CPU: delta 2 sampel 200ms
  const c1 = readCpu();
  const start = Date.now();
  while (Date.now() - start < 200) { /* spin */ }
  const c2 = readCpu();
  const deltaTotal = c2.total - c1.total;
  const idlePct = deltaTotal > 0 ? (((c2.idle - c1.idle) / deltaTotal) * 100).toFixed(1) : '0.0';
  const userPct = deltaTotal > 0 ? (((c2.user - c1.user) / deltaTotal) * 100).toFixed(1) : '0.0';
  const stealPct = deltaTotal > 0 ? (((c2.steal - c1.steal) / deltaTotal) * 100).toFixed(1) : '0.0';
  const cpuStr = idlePct + '%, User ' + userPct + '%, Steal ' + stealPct + '%';

  const swapInfo = (() => {
    try {
      const mem = fs.readFileSync('/proc/meminfo', 'utf8');
      const t = (mem.match(/^SwapTotal:\s+(\d+)\s+kB/m) || [])[1];
      const f = (mem.match(/^SwapFree:\s+(\d+)\s+kB/m) || [])[1];
      if (t && f) {
        const tt = parseInt(t, 10) * 1024;
        const ff = parseInt(f, 10) * 1024;
        const uu = tt - ff;
        const pp = tt > 0 ? ((uu / tt) * 100).toFixed(1) : '0.0';
        return (uu / 1024 / 1024).toFixed(0) + 'MB/' + (tt / 1024 / 1024).toFixed(0) + 'MB (' + pp + '%)';
      }
    } catch (e) {}
    return '0MB/0MB (0%)';
  })();

  const disk = execSync("df -h / | tail -1").toString().trim().split(/\s+/);
  const diskStr = disk[2] + '/' + disk[1] + ' (' + disk[4] + ' used)';

  let pm2Lines = 'N/A';
  try {
    const procs = JSON.parse(execSync('pm2 jlist 2>/dev/null').toString());
    pm2Lines = procs.map(function(p) {
      const cpu = p.monit ? p.monit.cpu + '%' : 'N/A';
      const mem = p.monit ? (p.monit.memory / 1024 / 1024).toFixed(1) + 'MB' : 'N/A';
      return p.name + ': ' + p.pm2_env.status + ' (CPU ' + cpu + ', RAM ' + mem + ')';
    }).join('\n');
  } catch (e) {}

  const loadAvg = os.loadavg()[0].toFixed(2);

  const u = os.uptime();
  const uptime = Math.floor(u / 3600) + 'j ' + Math.floor((u % 3600) / 60) + 'm';

  return { ramStr, swapStr: swapInfo, cpuStr, disk: diskStr, pm2Lines, loadAvg, uptime };
}

// Alert login SSH berhasil (ditambah 15 Des 2026 atas persetujuan user)
// Baca baris Accepted baru di /var/log/auth.log sejak posisi terakhir.
// Pertama jalan hanya mencatat posisi, tidak alert login lama.
const SSH_STATE_FILE = '/etc/vipies/ssh_login_state.json';
const SSH_AUTH_LOG = '/var/log/auth.log';

async function checkSshLogins() {
  try {
    const st = fs.statSync(SSH_AUTH_LOG);
    let state = null;
    try {
      if (fs.existsSync(SSH_STATE_FILE)) {
        state = JSON.parse(fs.readFileSync(SSH_STATE_FILE, 'utf8'));
      }
    } catch (e) { state = null; }

    if (!state || typeof state.offset !== 'number') {
      fs.mkdirSync('/etc/vipies', { recursive: true });
      fs.writeFileSync(SSH_STATE_FILE, JSON.stringify({ inode: st.ino, offset: st.size }), 'utf8');
      console.log('SSH alert: posisi awal dicatat, offset ' + st.size);
      return;
    }

    let start = state.offset;
    if (state.inode !== st.ino || st.size < start) start = 0; // log terrotasi
    if (st.size === start) return;

    const fd = fs.openSync(SSH_AUTH_LOG, 'r');
    const len = st.size - start;
    const buf = Buffer.alloc(len);
    fs.readSync(fd, buf, 0, len, start);
    fs.closeSync(fd);

    const lines = buf.toString('utf8').split('\n');
    const re = /^(\S+)\s+\S+\s+sshd\[\d+\]: Accepted (\S+) for (\S+) from (\S+) port (\d+)/;
    const logins = [];
    for (const line of lines) {
      const m = line.match(re);
      if (m) logins.push({ time: m[1], method: m[2], user: m[3], ip: m[4], port: m[5] });
    }

    fs.mkdirSync('/etc/vipies', { recursive: true });
    fs.writeFileSync(SSH_STATE_FILE, JSON.stringify({ inode: st.ino, offset: st.size }), 'utf8');

    for (const l of logins.slice(0, 20)) {
      const jam = l.time.replace('T', ' ').slice(0, 19);
      const msg = '\uD83D\uDD10 <b>Login SSH berhasil</b>\n' +
        'User: <code>' + l.user + '</code>\n' +
        'Dari IP: <code>' + l.ip + '</code> port ' + l.port + '\n' +
        'Metode: ' + l.method + '\n' +
        'Jam: ' + jam + ' WITA';
      await sendTelegram(msg);
      console.log('SSH alert terkirim: ' + l.user + ' dari ' + l.ip + ' ' + jam);
    }
    if (logins.length > 20) {
      await sendTelegram('\uD83D\uDD10 Login SSH berhasil lainnya: ' + (logins.length - 20) + ' login dalam 10 menit terakhir, cek /var/log/auth.log');
    }
  } catch (e) {
    console.error('SSH login check error:', e.message);
  }
}


// Rangkuman server + detail backup terakhir (digabung dari vipies-monitor, 19 Des 2026)
// Satu monitor saja: monitor.js. Label backup siklus retensi X/Y:
// X = posisi tanggal backup dalam siklus Y hari, berputar 1..Y lalu kembali 1.
const BACKUP_REPORT = '/root/backup-report.txt';
const BACKUP_RETENTION = parseInt(readConf('BACKUP_RETENTION_DAYS'), 10) || 14;
const BULAN_ID = ['Januari','Februari','Maret','April','Mei','Juni','Juli','Agustus','September','Oktober','November','Desember'];

function backupCycle(dateStr, retention) {
  const p = dateStr.split('-').map(Number);
  const days = Math.floor(Date.UTC(p[0], p[1] - 1, p[2]) / 86400000);
  return ((days % retention) + retention) % retention + 1;
}

function getBackupInfo() {
  try {
    const txt = fs.readFileSync(BACKUP_REPORT, 'utf8');
    const head = txt.match(/BACKUP (\d{4}-\d{2}-\d{2})/);
    const stamps = [...txt.matchAll(/^(\d{4}-\d{2}-\d{2}) (\d{2}):(\d{2}):\d{2} \|/gm)];
    if (!head || stamps.length === 0) return { text: '', anomalies: ['laporan backup tidak terbaca'] };
    const dateStr = head[1];
    const p = dateStr.split('-').map(Number);
    const tgl = p[2] + ' ' + BULAN_ID[p[1] - 1] + ' ' + p[0];
    const mulai = stamps[0][2] + ':' + stamps[0][3];
    const selesai = stamps[stamps.length - 1][2] + ':' + stamps[stamps.length - 1][3];
    const okCount = (txt.match(/✅/g) || []).length;
    const failCount = (txt.match(/❌/g) || []).length;
    const finished = /selesai/.test(txt);
    const anomalies = [];
    if (failCount > 0) anomalies.push('backup ' + failCount + ' item gagal');
    const status = finished ? okCount + ' item berhasil' + (failCount === 0 ? ', semua situs terbackup' : '') : 'sedang berjalan, ' + okCount + ' item selesai';
    const text = '\n\n📦 <b>Backup Terakhir</b>\n' +
      tgl + ' ' + mulai + '-' + selesai + ' wita\n' +
      '(' + backupCycle(dateStr, BACKUP_RETENTION) + '/' + BACKUP_RETENTION + ') · ' + status +
      (failCount > 0 ? ', ' + failCount + ' gagal' : '');
    return { text, anomalies };
  } catch (e) {
    return { text: '', anomalies: ['laporan backup tidak ditemukan'] };
  }
}

function getServerSummary(results, backupAnomalies) {
  const anomalies = [...backupAnomalies];
  for (const r of results) {
    if (/DOWN|Timeout/.test(r.status)) anomalies.push(r.url + ' ' + r.status.replace(/[^A-Za-z ]/g, '').trim());
  }
  try {
    const phpFpm = execSync("ls /lib/systemd/system/php*-fpm.service 2>/dev/null | head -1 | xargs -n1 basename 2>/dev/null | sed 's/.service//'").toString().trim() || 'php8.3-fpm';
    for (const svc of ['nginx', 'mysql', phpFpm]) {
      try { execSync('systemctl is-active --quiet ' + svc); }
      catch (e) { anomalies.push(svc + ' DOWN'); }
    }
  } catch (e) {}
  try {
    const procs = JSON.parse(execSync('pm2 jlist 2>/dev/null').toString());
    const dead = procs.filter(p => !p.pm2_env || p.pm2_env.status !== 'online');
    if (dead.length > 0) anomalies.push('PM2 ' + dead.length + ' proses mati');
  } catch (e) {}
  const diskPct = parseInt((execSync("df / | tail -1").toString().trim().split(/\s+/)[4] || '0'), 10);
  if (diskPct >= 90) anomalies.push('disk ' + diskPct + '%');
  if (os.loadavg()[0] > 4) anomalies.push('load ' + os.loadavg()[0].toFixed(2));
  const ramPct = (os.totalmem() - os.freemem()) / os.totalmem() * 100;
  if (ramPct > 90) anomalies.push('RAM ' + ramPct.toFixed(0) + '%');
  if (anomalies.length === 0) return '\n\n✅ <b>Rangkuman Server:</b> semua normal';
  return '\n\n⚠️ <b>Rangkuman Server:</b> anomali: ' + anomalies.join(', ');
}

async function main() {
  // 0. Alert login SSH baru (error di sini tidak menjatuhkan monitor utama)
  await checkSshLogins();

  // 1. Evaluasi Failover Cloudflare (jika dikonfigurasi)
  let cfInfoStr = '';
  try {
    const cfResult = await evaluateCloudflareFailover();
    if (cfResult && cfResult.eventNotice) {
      await sendTelegram(cfResult.eventNotice);
    }
    if (cfResult) {
      const modeEmoji = cfResult.state.current_mode === 'grey' ? '☁️ (Grey/Direct)' : (cfResult.state.current_mode === 'orange' ? '🟠 (Orange/Proxied)' : '❓');
      cfInfoStr = `\n☁️ <b>Cloudflare Edge:</b> CGK <code>${cfResult.cgkStatus}</code> | Mode: ${modeEmoji}`;
    }
  } catch (e) {
    console.error('CF Failover check error:', e.message);
  }

  // 2. Cek resource & status website
  const stats = getStats();
  const sites = getSites();
  const results = await Promise.all(sites.map(checkSite));

  const backupInfo = getBackupInfo();
  const lines = results.map(function(r) {
    return '🌐 Site ' + r.url + ' : ' + r.status;
  }).join('\n');

  const msg = '📊 <b>Monitor VPS</b>\n\n' +
    lines + '\n\n' +
    '⚙️ <b>Proses PM2:</b>\n' + stats.pm2Lines + '\n\n' +
    '🧠 RAM Server: ' + stats.ramStr + '\n' +
    '💾 SWAP Server: ' + stats.swapStr + '\n' +
    '⚡ CPU Idle: ' + stats.cpuStr + '\n' +
    '💾 Disk: ' + stats.disk + '\n' +
    '📈 Load Avg: ' + stats.loadAvg + '\n' +
    '⏱ Uptime: ' + stats.uptime +
    cfInfoStr +
    backupInfo.text +
    getServerSummary(results, backupInfo.anomalies);

  await sendTelegram(msg);
  process.exit(0);
}

main().catch(async function(e) {
  try {
    await sendTelegram('❌ Monitor error: ' + e.message);
  } catch (err) {}
  process.exit(1);
});
MONJS
chmod 755 /var/www/monitor.js
ok "Monitor Node standalone dibuat (/var/www/monitor.js)"

step "Memasang cron monitoring (tiap 10 menit)..."
# Cron vipies-monitor lama dimatikan bila ada (satu monitor saja).
if crontab -l 2>/dev/null | grep -q '/usr/local/bin/vipies-monitor'; then
  crontab -l 2>/dev/null | grep -v '/usr/local/bin/vipies-monitor' | crontab -
  ok "Cron vipies-monitor lama dimatikan"
fi
if ! crontab -l 2>/dev/null | grep -q '/var/www/monitor.js'; then
  ( crontab -l 2>/dev/null; echo "*/10 * * * * node /var/www/monitor.js >> /var/log/monitor.log 2>&1" ) | crontab -
  ok "Cron monitor Node aktif (/var/www/monitor.js)"
else
  ok "Cron monitor Node sudah ada"
fi

# Jalankan sekali untuk test
if [ -n "${TG_BOT_TOKEN:-}" ]; then
  ok "Menjalankan monitor test..."
  node /var/www/monitor.js 2>/dev/null || true
else
  warn "TG_BOT_TOKEN kosong — lewati test monitor (isi .env)"
fi

ok "Module 08 selesai — Monitoring + notif Telegram."
