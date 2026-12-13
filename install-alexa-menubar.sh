#!/bin/bash
# Alexa menu bar controls: one-file installer for macOS.
#   bash install-alexa-menubar.sh            install or update
#   bash install-alexa-menubar.sh uninstall  remove the helper and menu bar plugin
# Everything it needs (Node.js, SwiftBar) is downloaded from the official sites if missing; no admin rights needed.
set -euo pipefail

APP="$HOME/.alexa-menubar"
LABEL="com.alexa-menubar.helper"
SB_LABEL="com.alexa-menubar.swiftbar"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
SB_PLIST="$HOME/Library/LaunchAgents/$SB_LABEL.plist"
UIDN="$(id -u)"
PLUGIN_NAME="alexa.30s.sh"
SWIFTBAR_FALLBACK_URL="https://github.com/swiftbar/SwiftBar/releases/download/v2.1.1/SwiftBar.v2.1.1.b597.zip"
SWIFTBAR_FALLBACK_SHA="fcdec490782d6587046304044951c63de49ac422fc63892a6fab2dd7bc70c0cd"

say() { printf '\033[1m%s\033[0m\n' "$*"; }
die() { printf '\033[31m%s\033[0m\n' "$*" >&2; exit 1; }
fetch() { /usr/bin/curl -fL --retry 2 --connect-timeout 15 -sS "$@"; }
sha_ok() { [ "$(shasum -a 256 "$1" | awk '{print $1}')" = "$2" ]; }

plugin_dir() {
  local d
  d="$(defaults read com.ameba.SwiftBar PluginDirectory 2>/dev/null || true)"
  case "$d" in "~"*) d="$HOME${d#\~}" ;; esac
  printf '%s' "$d"
}

if [ "${1:-}" = "uninstall" ]; then
  launchctl bootout "gui/$UIDN" "$PLIST" 2>/dev/null || true
  launchctl bootout "gui/$UIDN" "$SB_PLIST" 2>/dev/null || true
  rm -f "$PLIST" "$SB_PLIST"
  d="$(plugin_dir)"
  [ -n "$d" ] && rm -f "$d/$PLUGIN_NAME"
  say "Removed the helper and the menu bar plugin."
  echo "Your saved Amazon login, settings and the downloaded Node.js are still in $APP. Delete that folder to remove them too."
  echo "SwiftBar itself was left installed; drag it to the Trash if you don't use it for anything else."
  exit 0
fi

[ "$(uname)" = "Darwin" ] || die "This installer is for macOS."
mkdir -p "$APP"
chmod 700 "$APP"

# 1. Amazon region (asked once)
if [ ! -f "$APP/config.json" ]; then
  echo
  say "Which Amazon site does your Alexa account use?"
  echo "  1) amazon.in (India)      2) amazon.com (US)       3) amazon.co.uk (UK)"
  echo "  4) amazon.de (Germany)    5) amazon.ca (Canada)    6) amazon.com.au (Australia)"
  echo "  7) another site"
  choice=""
  if [ -r /dev/tty ]; then read -r -p "Choose 1-7 [1]: " choice < /dev/tty || true; fi
  case "${choice:-1}" in
    1) SITE="amazon.in"; LOC="en-IN" ;;
    2) SITE="amazon.com"; LOC="en-US" ;;
    3) SITE="amazon.co.uk"; LOC="en-GB" ;;
    4) SITE="amazon.de"; LOC="de-DE" ;;
    5) SITE="amazon.ca"; LOC="en-CA" ;;
    6) SITE="amazon.com.au"; LOC="en-AU" ;;
    *) read -r -p "Type the site, for example amazon.fr: " SITE < /dev/tty || SITE="amazon.com"
       SITE="$(printf '%s' "$SITE" | tr -cd 'a-z.')"; LOC="en-US" ;;
  esac
  case "$SITE" in amazon.co.jp) BASE="amazon.co.jp" ;; *) BASE="amazon.com" ;; esac
  case "$LOC" in de-DE) PLANG="de_DE" ;; *) PLANG="en_US" ;; esac
  printf '{"baseAmazonPage":"%s","amazonPage":"%s","alexaServiceHost":"alexa.%s","language":"%s","locale":"%s","port":3457,"proxyPort":3001}\n' \
    "$BASE" "$SITE" "$SITE" "$PLANG" "$LOC" > "$APP/config.json"
fi

# 2. Node.js: use an installed one (18+), otherwise download the official build into the app folder
NODE=""
for c in "$APP/node/bin/node" "$(command -v node 2>/dev/null || true)" /opt/homebrew/bin/node /usr/local/bin/node; do
  if [ -n "$c" ] && [ -x "$c" ] && "$c" -e 'process.exit(+process.versions.node.split(".")[0] >= 18 ? 0 : 1)' 2>/dev/null; then NODE="$c"; break; fi
done
if [ -z "$NODE" ]; then
  case "$(uname -m)" in arm64) ARCH="arm64" ;; *) ARCH="x64" ;; esac
  say "Downloading Node.js (official build from nodejs.org)…"
  TMP="$(mktemp -d)"
  fetch -o "$TMP/SHASUMS256.txt" "https://nodejs.org/dist/latest-v22.x/SHASUMS256.txt" || die "Couldn't reach nodejs.org. Check your internet connection and try again."
  LINE="$(grep "darwin-$ARCH.tar.gz" "$TMP/SHASUMS256.txt" | head -1)"
  [ -n "$LINE" ] || die "Couldn't find a Node.js build for this Mac."
  NSHA="${LINE%% *}"; NFILE="${LINE##* }"
  fetch -o "$TMP/$NFILE" "https://nodejs.org/dist/latest-v22.x/$NFILE"
  sha_ok "$TMP/$NFILE" "$NSHA" || die "The Node.js download didn't pass its checksum. Try again."
  rm -rf "$APP/node"; mkdir -p "$APP/node"
  tar -xzf "$TMP/$NFILE" -C "$APP/node" --strip-components 1
  rm -rf "$TMP"
  NODE="$APP/node/bin/node"
fi
NODE_DIR="$(dirname "$NODE")"
NPM="$NODE_DIR/npm"
[ -x "$NPM" ] || NPM="$(command -v npm || true)"
[ -n "$NPM" ] || die "npm not found next to Node.js."
say "Using Node.js $("$NODE" -v)"

# 3. Helper files
cat > "$APP/helper.js" <<'EOF_HELPER_JS'
// Alexa menu bar helper v2: talks to Alexa through Amazon's GraphQL API and serves a SwiftBar menu on 127.0.0.1.
// Runs in the background (LaunchAgent). Your Amazon login is saved in cookie.json next to this file.
'use strict';
const fs = require('fs');
const path = require('path');
const http = require('http');

const DIR = __dirname;
const FILE = (n) => path.join(DIR, n);
const readJSON = (n, d) => { try { return JSON.parse(fs.readFileSync(FILE(n), 'utf8')); } catch (e) { return d; } };
const writeJSON = (n, v) => { fs.writeFileSync(FILE(n), JSON.stringify(v), { mode: 0o600 }); try { fs.chmodSync(FILE(n), 0o600); } catch (e) { /* ignore */ } };

// Keep the log small and free of login secrets.
try { if (fs.statSync(FILE('helper.log')).size > 2 * 1024 * 1024) fs.truncateSync(FILE('helper.log'), 0); } catch (e) { /* no log yet */ }
const SECRET = /cookie|csrf|token|macDms|adp_|frc|map-md|session-id|ubid|x-main|at-main|sess-at|authorization|password/i;
const log = (...a) => {
  let s = a.map(String).join(' ');
  if (SECRET.test(s)) s = s.replace(/\{.*$/s, '{…redacted…}');
  process.stderr.write(new Date().toISOString() + ' ' + s.slice(0, 400) + '\n');
};

const CONFIG = readJSON('config.json', {});
const PORT = CONFIG.port || 3457;
const PROXY_PORT = CONFIG.proxyPort || 3001;
const LOCALE = CONFIG.locale || 'en-IN';
const TOKEN = String(readJSON('token.json', {}).token || '');
const CURL = '/usr/bin/curl';
if (!TOKEN) { log('token.json missing; run the installer again'); process.exit(1); }

const Alexa = require('alexa-remote2');
const alexa = new Alexa();

let status = 'connecting';     // connecting | needs-login | ready | error
let statusMsg = '';
let devices = [];              // [{id, legacyIds[], name, category, group, actions[]}]
let states = {};               // id -> {on, brightness, kelvin}
let routines = [];
let lastSync = 0;
let notice = null;             // {text, at}
const favs = new Set(readJSON('favs.json', []));

function setNotice(text) { notice = text ? { text, at: Date.now() } : null; }

function saveCookie() {
  const data = alexa.cookieData || alexa.cookie;
  if (data) { try { writeJSON('cookie.json', data); } catch (e) { log('cookie save failed:', e.message); } }
}
alexa.on('cookie', saveCookie);

const saved = readJSON('cookie.json', undefined);
alexa.init({
  cookie: saved,
  formerRegistrationData: saved && typeof saved === 'object' ? saved : undefined,
  macDms: saved && saved.macDms,
  proxyOnly: true,
  proxyOwnIp: '127.0.0.1',
  proxyListenBind: '127.0.0.1',
  proxyPort: PROXY_PORT,
  proxyLogLevel: 'warn',
  amazonPage: CONFIG.amazonPage || 'amazon.in',
  baseAmazonPage: CONFIG.baseAmazonPage || 'amazon.com',
  alexaServiceHost: CONFIG.alexaServiceHost || 'alexa.amazon.in',
  amazonPageProxyLanguage: CONFIG.language || 'en_US',
  acceptLanguage: LOCALE,
  formerDataStorePath: FILE('former-data.json'),
  cookieRefreshInterval: 4 * 24 * 60 * 60 * 1000,
  useWsMqtt: false,
  usePushConnection: false,
  bluetooth: false,
  notifications: false,
  logger: (m) => log(m),
}, (err) => {
  if (err) {
    const msg = String(err.message || err);
    if (/https?:\/\/[^\s/]+:\d+/.test(msg)) { status = 'needs-login'; return; }
    status = 'error'; statusMsg = msg; log('init error:', msg);
    setTimeout(() => process.exit(1), 120000); // launchd restarts us
    return;
  }
  saveCookie();
  status = 'ready'; statusMsg = '';
  syncAll();
});

// ---------- Amazon requests: one at a time, no silent minute-long retries ----------
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
let chain = Promise.resolve();
let lastReqAt = 0;
let cooldownUntil = 0;
let lastUserActionAt = 0;

class Throttled extends Error {}
function isThrottle(err, res) {
  const s = (res && typeof res === 'object' ? JSON.stringify(res).slice(0, 500) : String(res || '')) + ' ' + (err ? String(err.message || err) : '');
  return /Too many requests|Rate exceeded|ThrottlingException/i.test(s);
}

function rawRequest(pathname, flags) {
  return new Promise((resolve, reject) => {
    alexa.httpsGet(pathname, (err, res) => {
      if (isThrottle(err, res)) return reject(new Throttled('Amazon is busy'));
      if (err) return reject(err);
      resolve(res);
    }, Object.assign({ isRetry: true, timeout: 12000 }, flags));
  });
}

// Serialize requests with a small gap; user actions retry quickly when throttled.
function amz(pathname, flags, opts) {
  opts = opts || {};
  const run = async () => {
    const tries = opts.user ? 3 : 1;
    for (let i = 0; i < tries; i++) {
      const gap = 350 - (Date.now() - lastReqAt);
      if (gap > 0) await sleep(gap);
      lastReqAt = Date.now();
      try { return await rawRequest(pathname, Object.assign({}, flags)); }
      catch (e) {
        if (!(e instanceof Throttled)) throw e;
        cooldownUntil = Date.now() + 60000;
        if (i < tries - 1) { await sleep(1200 * (i + 1) + Math.random() * 400); continue; }
        throw e;
      }
    }
  };
  const p = chain.then(run, run);
  chain = p.catch(() => {});
  return p;
}

async function graphql(query, variables, opts) {
  const res = await amz('/nexus/v1/graphql', { method: 'POST', data: JSON.stringify({ query, variables: variables || {} }), timeout: 15000 }, opts);
  if (res && Array.isArray(res.errors) && res.errors.length && !res.data) throw new Error(res.errors[0].message || 'GraphQL error');
  return res && res.data;
}

// ---------- devices and state (one request for everything) ----------
const ENDPOINTS = `query Endpoints {
  endpoints {
    items {
      id
      friendlyName
      enablement
      displayCategories { primary { value } }
      legacyAppliance { applianceId entityId }
      features {
        name
        operations { name }
        properties {
          name
          ... on Power { powerStateValue }
          ... on Brightness { brightnessStateValue }
          ... on ColorTemperature { colorTemperatureInKelvinStateValue }
        }
      }
    }
  }
}`;

const SET_FEATURES = `mutation setEndpointFeatures($featureControlRequests: [FeatureControlRequest!]!) {
  setEndpointFeatures(setEndpointFeaturesInput: { featureControlRequests: $featureControlRequests }) {
    featureControlResponses { endpointId featureOperationName }
    errors { endpointId code }
  }
}`;

const GROUPS = [
  ['lights', 'Lights', /LIGHT/],
  ['plugs', 'Plugs & switches', /PLUG|SWITCH|OUTLET/],
  ['media', 'TV & media', /TV|STREAMING|GAME|SPEAKER|MUSIC|AUDIO|SET_TOP/],
  ['climate', 'Fans & climate', /FAN|AIR|THERMOSTAT|HEATER|CLIMATE|PURIFIER/],
  ['other', 'Other devices', /.*/],
];
const groupOf = (cat) => GROUPS.find((g) => g[2].test(cat))[0];

function parseEndpoints(data) {
  const items = (data && data.endpoints && data.endpoints.items) || [];
  const devs = []; const st = {};
  for (const it of items) {
    if (!it || !it.id) continue;
    if (it.enablement && it.enablement !== 'ENABLED') continue;
    const cat = String((it.displayCategories && it.displayCategories.primary && it.displayCategories.primary.value) || 'OTHER').toUpperCase();
    if (cat === 'ALEXA_VOICE_ENABLED') continue;
    const ops = new Set(); const s = {};
    for (const f of it.features || []) {
      for (const o of f.operations || []) {
        if (f.name === 'power' && (o.name === 'turnOn' || o.name === 'turnOff')) ops.add(o.name);
        if (f.name === 'brightness' && o.name === 'setBrightness') ops.add('setBrightness');
        if (f.name === 'color' && o.name === 'setColor') ops.add('setColor');
        if (f.name === 'colorTemperature' && o.name === 'setColorTemperature') ops.add('setColorTemperature');
      }
      for (const p of f.properties || []) {
        if (p.powerStateValue) s.on = p.powerStateValue === 'ON';
        if (typeof p.brightnessStateValue === 'number') s.brightness = Math.round(p.brightnessStateValue);
        if (typeof p.colorTemperatureInKelvinStateValue === 'number') s.kelvin = p.colorTemperatureInKelvinStateValue;
      }
    }
    if (!ops.has('turnOn') && !ops.has('setBrightness')) continue;
    const la = it.legacyAppliance || {};
    devs.push({
      id: it.id,
      legacyIds: [la.entityId, la.applianceId].filter(Boolean),
      name: it.friendlyName || 'Device',
      category: cat,
      group: groupOf(cat),
      actions: ['turnOn', 'turnOff', 'setBrightness', 'setColor', 'setColorTemperature'].filter((a) => ops.has(a)),
    });
    st[it.id] = s;
  }
  devs.sort((a, b) => a.name.localeCompare(b.name));
  return { devs, st };
}

function migrateFavs() {
  let changed = false;
  for (const d of devices) {
    for (const lid of d.legacyIds) if (favs.has(lid)) { favs.delete(lid); favs.add(d.id); changed = true; }
  }
  if (changed) writeJSON('favs.json', [...favs]);
}

let syncing = null;
async function syncDevices(opts) {
  if (status !== 'ready') return;
  if (syncing) return syncing;
  syncing = (async () => {
    try {
      const { devs, st } = parseEndpoints(await graphql(ENDPOINTS, {}, opts));
      devices = devs;
      // Keep optimistic values for a device changed in the last few seconds.
      const fresh = Date.now() - lastUserActionAt < 4000;
      states = fresh ? Object.assign(st, pick(states, recentlyChanged)) : st;
      migrateFavs();
      lastSync = Date.now();
    } catch (e) {
      log('device sync failed:', e.message);
      if (opts && opts.user) setNotice(e instanceof Throttled ? 'Amazon is busy right now. Try again in a minute.' : 'Couldn’t refresh devices: ' + e.message);
    } finally { syncing = null; }
  })();
  return syncing;
}
const recentlyChanged = new Set();
const pick = (o, keys) => { const r = {}; for (const k of keys) if (o[k]) r[k] = o[k]; return r; };

async function syncRoutines(opts) {
  if (status !== 'ready') return;
  try {
    const res = await amz('/api/behaviors/v2/automations?limit=2000', { timeout: 20000 }, opts);
    routines = (Array.isArray(res) ? res : []).filter((r) => r && r.automationId && r.status !== 'DISABLED').map((r) => {
      const t = (r.triggers || [])[0];
      return { id: r.automationId, name: r.name || (t && t.payload && t.payload.utterance) || 'Routine', raw: r };
    }).sort((a, b) => a.name.localeCompare(b.name));
  } catch (e) { log('routine sync failed:', e.message); }
}

async function syncAll(opts) { await syncDevices(opts); await syncRoutines(opts); }

// Background refresh: devices every 2 minutes (skipped while Amazon is throttling), routines every 30.
setInterval(() => { if (Date.now() > cooldownUntil && Date.now() - lastUserActionAt > 8000) syncDevices(); }, 120 * 1000);
setInterval(() => { if (Date.now() > cooldownUntil) syncRoutines(); }, 30 * 60 * 1000);
let followUp = null;
function scheduleFollowUp() { clearTimeout(followUp); followUp = setTimeout(() => { recentlyChanged.clear(); syncDevices(); }, 6000); }

// ---------- control ----------
const COLORS = { red: [0, 1], orange: [30, 1], yellow: [55, 1], green: [120, 1], blue: [240, 1], purple: [275, 1], pink: [330, 0.55], white: [0, 0] };
const TEMPS = { warm_white: 2200, soft_white: 2700, white: 4000, daylight_white: 5500, cool_white: 6500 };

function buildRequest(d, action, value) {
  const base = { endpointId: d.id };
  if (action === 'turnOn' || action === 'turnOff') return Object.assign(base, { featureName: 'power', featureOperationName: action });
  if (action === 'setBrightness') {
    const n = Math.round(Number(value));
    if (!(n >= 1 && n <= 100)) throw new Error('bad brightness');
    return Object.assign(base, { featureName: 'brightness', featureOperationName: 'setBrightness', payload: { brightness: n } });
  }
  if (action === 'setColor') {
    const c = COLORS[value]; if (!c) throw new Error('bad colour');
    const b = states[d.id] && states[d.id].brightness ? states[d.id].brightness / 100 : 1;
    return Object.assign(base, { featureName: 'color', featureOperationName: 'setColor', payload: { color: { hue: c[0], saturation: c[1], brightness: b } } });
  }
  if (action === 'setColorTemperature') {
    const k = TEMPS[value]; if (!k) throw new Error('bad temperature');
    return Object.assign(base, { featureName: 'colorTemperature', featureOperationName: 'setColorTemperature', payload: { colorTemperatureInKelvin: k } });
  }
  throw new Error('unsupported action');
}

const FRIENDLY = { ENDPOINT_UNREACHABLE: 'device is offline', BRIDGE_UNREACHABLE: 'its hub is offline', DEVICE_UNRESPONSIVE: 'device didn’t respond' };

async function control(id, action, value) {
  const d = devices.find((x) => x.id === id);
  if (!d) throw new Error('unknown device, try Refresh');
  if (action === 'toggle') action = states[id] && states[id].on ? 'turnOff' : 'turnOn';
  if (!d.actions.includes(action)) throw new Error(d.name + ' can’t do that');
  const req = buildRequest(d, action, value);
  lastUserActionAt = Date.now();
  // Optimistic update so the menu reflects the click right away.
  const prev = Object.assign({}, states[id]);
  const s = states[id] = Object.assign({}, prev);
  if (action === 'turnOn' || action === 'setColor' || action === 'setColorTemperature') s.on = true;
  if (action === 'turnOff') s.on = false;
  if (action === 'setBrightness') { s.on = true; s.brightness = req.payload.brightness; }
  if (action === 'setColorTemperature') s.kelvin = req.payload.colorTemperatureInKelvin;
  recentlyChanged.add(id);
  try {
    const data = await graphql(SET_FEATURES, { featureControlRequests: [req] }, { user: true });
    const r = data && data.setEndpointFeatures;
    const errs = (r && r.errors) || [];
    if (errs.length) throw new Error(FRIENDLY[errs[0].code] || errs[0].code || 'device didn’t respond');
    if (!r || !(r.featureControlResponses || []).length) throw new Error('Alexa didn’t confirm the change');
    setNotice(null);
  } catch (e) {
    states[id] = prev; recentlyChanged.delete(id);
    setNotice(`${d.name}: ${e instanceof Throttled ? 'Amazon is busy, try again in a moment' : e.message}`);
    throw e;
  } finally { scheduleFollowUp(); }
}

function echoForRoutines() {
  const serials = Object.keys(alexa.serialNumbers || {});
  return serials.map((s) => alexa.serialNumbers[s]).find((d) => d && Array.isArray(d.capabilities) && d.capabilities.includes('VOLUME_SETTING') && d.online !== false)
    || serials.map((s) => alexa.serialNumbers[s]).find((d) => d && Array.isArray(d.capabilities) && d.capabilities.includes('VOLUME_SETTING'))
    || alexa.serialNumbers[serials[0]];
}

async function runRoutine(id) {
  const r = routines.find((x) => x.id === id);
  if (!r) throw new Error('unknown routine, try Refresh');
  const seq = r.raw.sequence;
  if (!seq) throw new Error('routine has no actions');
  const dev = echoForRoutines();
  let json = JSON.stringify(seq);
  if (dev) {
    json = json.replace(/"deviceType":"ALEXA_CURRENT_DEVICE_TYPE"/g, `"deviceType":"${dev.deviceType}"`)
      .replace(/"deviceTypeId":"ALEXA_CURRENT_DEVICE_TYPE"/g, `"deviceTypeId":"${dev.deviceType}"`)
      .replace(/"deviceSerialNumber":"ALEXA_CURRENT_DSN"/g, `"deviceSerialNumber":"${dev.serialNumber}"`)
      .replace(/"customerId":"ALEXA_CUSTOMER_ID"/g, `"customerId":"${dev.deviceOwnerCustomerId}"`);
  }
  json = json.replace(/"locale":"ALEXA_CURRENT_LOCALE"/g, `"locale":"${LOCALE}"`);
  lastUserActionAt = Date.now();
  try {
    await amz('/api/behaviors/preview', { method: 'POST', data: JSON.stringify({ behaviorId: r.id, sequenceJson: json, status: 'ENABLED' }), timeout: 15000 }, { user: true });
    setNotice(null);
  } catch (e) {
    setNotice(`${r.name}: ${e instanceof Throttled ? 'Amazon is busy, try again in a moment' : e.message}`);
    throw e;
  } finally { scheduleFollowUp(); }
}

function logout() {
  for (const n of ['cookie.json', 'former-data.json']) { try { fs.unlinkSync(FILE(n)); } catch (e) { /* none */ } }
  setTimeout(() => process.exit(0), 200); // launchd restarts us, ready for a new sign-in
}

// ---------- SwiftBar menu ----------
function clean(s) {
  return String(s).replace(/[|\r\n]/g, ' ').replace(/^-+/, (m) => '–'.repeat(m.length)).trim() || 'Device';
}
function act(pathAndQuery) {
  const url = `http://127.0.0.1:${PORT}${pathAndQuery}${pathAndQuery.includes('?') ? '&' : '?'}t=${TOKEN}`;
  return `bash="${CURL}" param1=-sS param2=--max-time param3=20 param4=-XPOST param5="${url}" terminal=false refresh=true`;
}
const q = encodeURIComponent;
const ICON = { lights: ['lightbulb', 'lightbulb.fill'], plugs: ['powerplug', 'powerplug.fill'], media: ['tv', 'tv.fill'], climate: ['fan', 'fan.fill'], other: ['power', 'power'] };
const ON_COLOR = '#F5A623';
const SWATCH = { red: '#E53935', orange: '#FB8C00', yellow: '#FDD835', green: '#43A047', blue: '#1E88E5', purple: '#8E24AA', pink: '#EC407A', white: '#BDBDBD' };
const TEMP_LABELS = { warm_white: 'Warm white', soft_white: 'Soft white', white: 'White', daylight_white: 'Daylight', cool_white: 'Cool white' };
const cap = (s) => s[0].toUpperCase() + s.slice(1);

function deviceLines(d) {
  const s = states[d.id] || {};
  const icon = ICON[d.group][s.on ? 1 : 0];
  const tint = s.on ? ` sfcolor=${ON_COLOR}` : '';
  let label = clean(d.name);
  if (s.on && s.brightness != null && d.actions.includes('setBrightness')) label += `  ·  ${s.brightness}%`;
  const checked = s.on ? ' checked=true' : '';
  const extra = d.actions.some((a) => a !== 'turnOn' && a !== 'turnOff');
  const star = favs.has(d.id) ? 'Remove from favourites' : 'Add to favourites';
  const id = q(d.id);
  if (!extra) {
    return [
      `${label} | sfimage=${icon}${tint}${checked} ${act('/control?id=' + id + '&action=toggle')}`,
      `${favs.has(d.id) ? 'Unstar' : 'Star'} ${label} | alternate=true sfimage=star ${act('/fav?id=' + id)}`,
    ];
  }
  // The row itself also carries an action: SwiftBar greys out rows that have only a submenu.
  const out = [`${label} | sfimage=${icon}${tint}${checked} ${act('/control?id=' + id + '&action=toggle')}`];
  if (d.actions.includes('turnOn')) out.push(`--${s.on ? 'Turn off' : 'Turn on'} | sfimage=power ${act('/control?id=' + id + '&action=' + (s.on ? 'turnOff' : 'turnOn'))}`);
  if (d.actions.includes('setBrightness')) {
    out.push('--Brightness | size=11');
    for (const b of [10, 25, 50, 75, 100]) out.push(`--${b}% |${s.on && s.brightness === b ? ' checked=true' : ''} sfimage=sun.max ${act('/control?id=' + id + '&action=setBrightness&value=' + b)}`);
  }
  if (d.actions.includes('setColorTemperature')) {
    out.push('--White tone | size=11');
    for (const t of Object.keys(TEMPS)) out.push(`--${TEMP_LABELS[t]} |${s.on && s.kelvin === TEMPS[t] ? ' checked=true' : ''} sfimage=thermometer.sun ${act('/control?id=' + id + '&action=setColorTemperature&value=' + t)}`);
  }
  if (d.actions.includes('setColor')) {
    out.push('--Colour | size=11');
    for (const c of Object.keys(COLORS)) out.push(`--${cap(c)} | sfimage=circle.fill sfcolor=${SWATCH[c]} ${act('/control?id=' + id + '&action=setColor&value=' + c)}`);
  }
  out.push(`--${star} | sfimage=star ${act('/fav?id=' + id)}`);
  return out;
}

function menu() {
  const L = [];
  if (status === 'needs-login') {
    L.push('| sfimage=lightbulb.slash', '---');
    L.push(`Sign in to Amazon… | href=http://127.0.0.1:${PROXY_PORT}/ sfimage=person.crop.circle`);
    L.push('Sign in, then wait a few seconds | size=11');
    return L.join('\n');
  }
  if (status !== 'ready') {
    L.push('| sfimage=lightbulb.slash', '---');
    L.push(status === 'error' ? `Alexa error: ${clean(statusMsg).slice(0, 80)} | size=11` : 'Connecting to Alexa… | size=11');
    L.push('Refresh | refresh=true sfimage=arrow.clockwise');
    return L.join('\n');
  }
  const lightsOn = devices.filter((d) => d.group === 'lights' && states[d.id] && states[d.id].on).length;
  L.push(`${lightsOn || ''} | sfimage=${lightsOn ? 'lightbulb.fill' : 'lightbulb'}`);
  L.push('---');
  if (notice && Date.now() - notice.at < 120000) L.push(`${clean(notice.text).slice(0, 90)} | sfimage=exclamationmark.triangle sfcolor=#E5484D size=12`, '---');
  if (!devices.length) { L.push(lastSync ? 'No controllable devices found | size=11' : 'Loading devices… | size=11', '---'); }
  const fav = devices.filter((d) => favs.has(d.id));
  if (fav.length) { L.push('Favourites | size=11'); fav.forEach((d) => L.push(...deviceLines(d))); L.push('---'); }
  for (const [key, title] of GROUPS) {
    const list = devices.filter((d) => d.group === key && !favs.has(d.id));
    if (!list.length) continue;
    const on = list.filter((d) => states[d.id] && states[d.id].on).length;
    L.push(`${title}${on ? `  (${on} on)` : ''} | size=11`);
    list.forEach((d) => L.push(...deviceLines(d)));
    L.push('---');
  }
  if (routines.length) {
    L.push('Routines | sfimage=sparkles');
    routines.forEach((r) => L.push(`--${clean(r.name)} | sfimage=play.fill ${act('/routine?id=' + q(r.id))}`));
    L.push('---');
  }
  const ago = lastSync ? Math.max(0, Math.round((Date.now() - lastSync) / 60000)) : null;
  L.push(`Refresh${ago != null ? `  (updated ${ago ? ago + ' min ago' : 'just now'})` : ''} | sfimage=arrow.clockwise ${act('/sync')}`);
  L.push('Hold Option to star on/off devices | size=11');
  L.push('Sign out of Amazon on this Mac | sfimage=rectangle.portrait.and.arrow.right ' + act('/logout'));
  return L.join('\n');
}

// ---------- HTTP ----------
const withTimeout = (p, ms) => Promise.race([p, sleep(ms).then(() => 'pending')]);
const server = http.createServer(async (req, res) => {
  const reply = (code, body) => { res.writeHead(code, { 'Content-Type': 'text/plain; charset=utf-8', 'Cache-Control': 'no-store' }); res.end(body); };
  const host = req.headers.host || '';
  if (host !== `127.0.0.1:${PORT}` && host !== `localhost:${PORT}`) return reply(403, 'forbidden');
  const u = new URL(req.url, `http://127.0.0.1:${PORT}`);
  if (req.method === 'GET' && u.pathname === '/swiftbar') return reply(200, menu());
  if (req.method === 'GET' && u.pathname === '/health') return reply(200, status);
  if (req.method !== 'POST' || u.searchParams.get('t') !== TOKEN) return reply(403, 'forbidden');
  const id = u.searchParams.get('id');
  let job;
  if (u.pathname === '/control') job = control(id, u.searchParams.get('action'), u.searchParams.get('value'));
  else if (u.pathname === '/routine') job = runRoutine(id);
  else if (u.pathname === '/fav') { if (favs.has(id)) favs.delete(id); else favs.add(id); writeJSON('favs.json', [...favs]); return reply(200, 'ok'); }
  else if (u.pathname === '/sync') job = syncAll({ user: true });
  else if (u.pathname === '/logout') { logout(); return reply(200, 'ok'); }
  else return reply(404, 'not found');
  job.catch((e) => log('request failed:', u.pathname, e.message));
  // Answer within 10 s so the menu never hangs; slow actions finish in the background.
  try { const r = await withTimeout(job, 10000); reply(r === 'pending' ? 202 : 200, r === 'pending' ? 'working' : 'ok'); }
  catch (e) { reply(500, String(e.message || e)); }
});
server.listen(PORT, '127.0.0.1', () => log('listening on 127.0.0.1:' + PORT));
server.on('error', (e) => { log('server error:', e.message); process.exit(1); });

module.exports = { parseEndpoints, buildRequest, menu };
EOF_HELPER_JS
cat > "$APP/package.json" <<'EOF_PKG'
{ "name": "alexa-menubar-helper", "private": true, "dependencies": { "alexa-remote2": "8.1.1" } }
EOF_PKG
if [ ! -f "$APP/token.json" ]; then
  printf '{"token":"%s"}\n' "$(openssl rand -hex 16)" > "$APP/token.json"
  chmod 600 "$APP/token.json"
fi
# Older versions could write login details into the log: start it fresh.
: > "$APP/helper.log"
chmod 600 "$APP/helper.log"

say "Installing the Alexa library (about a minute the first time)…"
(cd "$APP" && PATH="$NODE_DIR:$PATH" "$NPM" install --omit=dev --no-audit --no-fund --loglevel=error)

# 4. Start the helper now and at every login
mkdir -p "$HOME/Library/LaunchAgents"
cat > "$PLIST" <<EOF_PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>$NODE</string><string>$APP/helper.js</string></array>
  <key>WorkingDirectory</key><string>$APP</string>
  <key>EnvironmentVariables</key><dict><key>PATH</key><string>$NODE_DIR:/usr/bin:/bin:/usr/sbin:/sbin</string></dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>StandardOutPath</key><string>$APP/helper.log</string>
  <key>StandardErrorPath</key><string>$APP/helper.log</string>
</dict>
</plist>
EOF_PLIST
launchctl bootout "gui/$UIDN" "$PLIST" 2>/dev/null || true
sleep 1
launchctl bootstrap "gui/$UIDN" "$PLIST"
say "Helper started."

# 5. SwiftBar: use an installed copy, otherwise download the official release into ~/Applications
SWIFTBAR=""
for a in /Applications/SwiftBar.app "$HOME/Applications/SwiftBar.app"; do [ -d "$a" ] && SWIFTBAR="$a"; done
if [ -z "$SWIFTBAR" ]; then
  say "Downloading SwiftBar (the free menu bar app this uses)…"
  TMP="$(mktemp -d)"
  SB_URL="$SWIFTBAR_FALLBACK_URL"; SB_SHA="$SWIFTBAR_FALLBACK_SHA"
  if fetch -o "$TMP/cask.json" "https://formulae.brew.sh/api/cask/swiftbar.json" 2>/dev/null; then
    U="$("$NODE" -e 'const c=require(process.argv[1]);if(/^https:\/\/github\.com\/swiftbar\//.test(c.url)&&/^[0-9a-f]{64}$/.test(c.sha256))console.log(c.url+" "+c.sha256)' "$TMP/cask.json" 2>/dev/null || true)"
    if [ -n "$U" ]; then SB_URL="${U%% *}"; SB_SHA="${U##* }"; fi
  fi
  fetch -o "$TMP/SwiftBar.zip" "$SB_URL" || die "Couldn't download SwiftBar. Get it from https://swiftbar.app and run this again."
  sha_ok "$TMP/SwiftBar.zip" "$SB_SHA" || die "The SwiftBar download didn't pass its checksum. Try again."
  mkdir -p "$HOME/Applications"
  ditto -xk "$TMP/SwiftBar.zip" "$TMP/sb"
  rm -rf "$HOME/Applications/SwiftBar.app"
  mv "$TMP/sb/SwiftBar.app" "$HOME/Applications/SwiftBar.app"
  rm -rf "$TMP"
  SWIFTBAR="$HOME/Applications/SwiftBar.app"
fi

PLUGDIR="$(plugin_dir)"
if [ -z "$PLUGDIR" ]; then
  PLUGDIR="$HOME/SwiftBarPlugins"
  pkill -x SwiftBar 2>/dev/null || true
  defaults write com.ameba.SwiftBar PluginDirectory "$PLUGDIR"
fi
mkdir -p "$PLUGDIR"
cat > "$PLUGDIR/$PLUGIN_NAME" <<'EOF_PLUGIN'
#!/bin/bash
# <xbar.title>Alexa Home</xbar.title>
# <xbar.desc>Control Alexa smart home devices from the menu bar.</xbar.desc>
# <swiftbar.hideAbout>true</swiftbar.hideAbout>
# <swiftbar.hideRunInTerminal>true</swiftbar.hideRunInTerminal>
# <swiftbar.hideLastUpdated>true</swiftbar.hideLastUpdated>
# <swiftbar.hideDisablePlugin>true</swiftbar.hideDisablePlugin>
out=$(/usr/bin/curl -fsS --max-time 5 http://127.0.0.1:3457/swiftbar 2>/dev/null)
if [ -n "$out" ]; then
  printf '%s\n' "$out"
else
  echo "| sfimage=lightbulb.slash"
  echo "---"
  echo "The Alexa helper isn't running | size=11"
  echo "Start helper | sfimage=play.circle bash=/bin/launchctl param1=kickstart param2=-k param3=gui/$(id -u)/com.alexa-menubar.helper terminal=false refresh=true"
  echo "Open helper log | sfimage=doc.text bash=/usr/bin/open param1=$HOME/.alexa-menubar/helper.log terminal=false"
fi
EOF_PLUGIN
chmod +x "$PLUGDIR/$PLUGIN_NAME"

# Open SwiftBar at login too
cat > "$SB_PLIST" <<EOF_SBPLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$SB_LABEL</string>
  <key>ProgramArguments</key><array><string>/usr/bin/open</string><string>-g</string><string>-a</string><string>$SWIFTBAR</string></array>
  <key>RunAtLoad</key><true/>
</dict>
</plist>
EOF_SBPLIST
launchctl bootout "gui/$UIDN" "$SB_PLIST" 2>/dev/null || true
launchctl bootstrap "gui/$UIDN" "$SB_PLIST" 2>/dev/null || true
if pgrep -x SwiftBar >/dev/null; then open -g "swiftbar://refreshallplugins" || true; else open -a "$SWIFTBAR"; fi
say "Menu bar item installed."

# 6. Sign in
STATUS=""
for _ in $(seq 1 30); do
  STATUS="$(/usr/bin/curl -fsS --max-time 2 http://127.0.0.1:3457/health 2>/dev/null || true)"
  case "$STATUS" in needs-login|ready|error) break ;; esac
  sleep 1
done
case "$STATUS" in
  needs-login)
    say "Opening Amazon sign-in in your browser. Log in with your Alexa account."
    echo "(If Amazon can't find your account: edit $APP/config.json, set baseAmazonPage to your own Amazon site, then run this installer again.)"
    open "http://127.0.0.1:3001/"
    ;;
  ready) say "Already signed in. Look for the light bulb in your menu bar." ;;
  error) say "The helper reported an error. Details: $APP/helper.log" ;;
  *) say "The helper hasn't answered yet. Check $APP/helper.log if the menu bar says it isn't running." ;;
esac
say "Done."
