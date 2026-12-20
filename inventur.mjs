// Ficsit-Inventur: reads your Satisfactory inventory and tells you what is missing from your target list.
//   node inventur.mjs              check once (source from settings.json: the client mod by default)
//   node inventur.mjs file.sav     read a local .sav instead
//   node inventur.mjs --watch      keep checking, writes status.txt for the overlay
import fs from 'node:fs';
import https from 'node:https';
import path from 'node:path';
import { Parser } from '@etothepii/satisfactory-file-parser';

export const VERSION = '0.1.1';
const DIR = import.meta.dirname;
const SETTINGS = path.join(DIR, 'settings.json');
const LOG = path.join(DIR, 'ficsit-inventur.log');
// The client mod (mod/FicsitInventur) writes your inventory here
export const MOD_FILE = path.join(process.env.LOCALAPPDATA ?? '', 'ficsit-inventur', 'inventory.json');
const DEFAULTS = {
  source: 'mod',
  server: 'my-server.example:7777',
  password: '',
  token: '',
  player: '',
  certificate: '',
  gameFolder: 'C:\\Program Files (x86)\\Steam\\steamapps\\common\\Satisfactory',
  language: 'en-US',
  minutes: 5,
  target: {},
};
const SLOTS = ['mInventory', 'mArmsEquipmentSlot', 'mBackEquipmentSlot', 'mLegsEquipmentSlot', 'mHeadEquipmentSlot', 'mBodyEquipmentSlot'];

const log = (text) => fs.appendFileSync(LOG, `${new Date().toISOString()} ${text}\n`);
const save = (cfg) => fs.writeFileSync(SETTINGS, JSON.stringify(cfg, null, 2) + '\n');

// One call to the official server API. Servers usually have a self-signed certificate:
// its fingerprint is pinned on first use; after that it must match, or no password is sent.
function api(cfg, fn, data = {}, token) {
  const [host, port = '7777'] = cfg.server.split(':');
  return new Promise((resolve, reject) => {
    const req = https.request({
      host, port, path: '/api/v1', method: 'POST', agent: false, rejectUnauthorized: false, timeout: 120_000,
      headers: { 'Content-Type': 'application/json', ...(token && { Authorization: `Bearer ${token}` }) },
    }, (res) => {
      const parts = [];
      res.on('data', (p) => parts.push(p));
      res.on('end', () => {
        const body = Buffer.concat(parts);
        if (res.headers['content-disposition']) return resolve(body);   // a file (DownloadSaveGame)
        const json = body.length ? JSON.parse(body.toString('utf8')) : {};
        if (json.errorCode || res.statusCode >= 400) {
          return reject(new Error(`Server refused ${fn}: ${json.errorCode ?? res.statusCode} ${json.errorMessage ?? ''}`.trim()));
        }
        resolve(json.data ?? {});
      });
    });
    req.on('timeout', () => req.destroy(new Error(`Server does not answer (${cfg.server})`)));
    req.on('error', reject);
    req.on('socket', (s) => s.once('secureConnect', () => {
      const fp = s.getPeerCertificate().fingerprint256;
      if (!cfg.certificate) { cfg.certificate = fp; save(cfg); console.log(`Server certificate pinned: ${fp}`); }
      if (fp !== cfg.certificate) {
        return req.destroy(new Error('The server certificate has changed. If you set the server up again: clear "certificate" in settings.json.'));
      }
      req.end(JSON.stringify({ function: fn, data }));   // only now does the password/token go out
    }));
  });
}

// The docs write fields in PascalCase, the server answers in camelCase: accept both
const field = (o, name) => o?.[name[0].toLowerCase() + name.slice(1)] ?? o?.[name];

// Newest save of the running session. No save of our own: that would pause the server for everyone.
async function saveFromServer(cfg) {
  if (!cfg.token && !cfg.password) throw new Error('settings.json needs "password" (admin password) or "token".');
  const token = cfg.token || field(await api(cfg, 'PasswordLogin', { MinimumPrivilegeLevel: 'Administrator', Password: cfg.password }), 'AuthenticationToken');
  const list = await api(cfg, 'EnumerateSessions', {}, token);
  const session = field(list, 'Sessions')?.[field(list, 'CurrentSessionIndex')];
  const newest = [...(field(session, 'SaveHeaders') ?? [])].sort((a, b) => field(b, 'SaveDateTime').localeCompare(field(a, 'SaveDateTime')))[0];
  if (!newest) throw new Error('No session with a save is running on the server.');
  return { buf: await api(cfg, 'DownloadSaveGame', { SaveName: field(newest, 'SaveName') }, token), asOf: field(newest, 'SaveDateTime') };
}

// { playerName: { Desc_SteelBeam_C: 1688, ... } }
export function inventoriesFromSave(buf) {
  const parsed = Parser.ParseSave('save', new Uint8Array(buf).buffer);
  const objects = new Map(Object.values(parsed.levels).flatMap((l) => l.objects).map((o) => [o.instanceName, o]));
  const result = {};
  for (const o of objects.values()) {
    if (!o.typePath?.endsWith('Char_Player.Char_Player_C')) continue;
    const have = {};
    for (const slot of SLOTS) {
      const stacks = objects.get(o.properties[slot]?.value?.pathName)?.properties.mInventoryStacks?.values ?? [];
      for (const s of stacks) {
        const cls = s.properties.Item?.value?.itemReference?.pathName?.split('.').pop();
        const n = s.properties.NumItems?.value ?? 0;
        if (cls && n) have[cls] = (have[cls] ?? 0) + n;
      }
    }
    result[o.properties.mCachedPlayerName?.value || o.instanceName] = have;
  }
  return result;
}

// Class name -> display name, from the docs the game ships (CommunityResources/Docs/<language>.json)
export function itemNames(gameFolder, language = 'en-US') {
  const file = path.join(gameFolder, 'CommunityResources', 'Docs', `${language}.json`);
  if (!fs.existsSync(file)) return {};
  const raw = fs.readFileSync(file);
  const text = (raw[0] === 0xff ? raw.toString('utf16le') : raw.toString('utf8')).replace(/^\uFEFF/, '');
  return Object.fromEntries(JSON.parse(text).flatMap((g) => g.Classes).filter((c) => c.mDisplayName).map((c) => [c.ClassName, c.mDisplayName]));
}

// target: { name or class: amount } -> { missing: [[name, have, want]], unknown: [name] }
export function compare(have, target, names) {
  // Recipes and sink entries share the item's name: the first class wins, unless you own another one
  const byName = {};
  for (const [cls, n] of Object.entries(names)) {
    const key = n.toLowerCase();
    if (!byName[key] || (have[cls] !== undefined && have[byName[key]] === undefined)) byName[key] = cls;
  }
  const missing = [], unknown = [];
  for (const [entry, want] of Object.entries(target)) {
    const cls = byName[entry.toLowerCase()] ?? (names[entry] || have[entry] !== undefined ? entry : null);
    if (!cls) { unknown.push(entry); continue; }
    const count = have[cls] ?? 0;
    if (count < want) missing.push([names[cls] ?? entry, count, want]);
  }
  return { missing, unknown };
}

// Where the inventory comes from: the mod's .json, a local .sav or the server's save
async function fetchInventories(cfg, file = cfg.source === 'mod' ? MOD_FILE : undefined) {
  if (file?.endsWith('.json')) {
    if (!fs.existsSync(file)) throw new Error('No data from the mod yet. Start the game with the mod and join a world.');
    const { player, items } = JSON.parse(fs.readFileSync(file, 'utf8'));
    return { inventories: { [player || 'me']: items }, asOf: fs.statSync(file).mtime.toLocaleTimeString('en-GB') };
  }
  if (file) return { inventories: inventoriesFromSave(fs.readFileSync(file)), asOf: path.basename(file) };
  const { buf, asOf } = await saveFromServer(cfg);
  return { inventories: inventoriesFromSave(buf), asOf };
}

// One pass: fetch the inventory, compare, return the text for the overlay/console
export async function check(cfg, file) {
  const { inventories, asOf } = await fetchInventories(cfg, file);
  const players = Object.keys(inventories);
  const me = players.length === 1 ? players[0] : players.find((p) => p.toLowerCase() === cfg.player.toLowerCase());
  if (!me) return `Which player are you? Set "player" in settings.json:\n  ${players.join('\n  ')}`;

  const names = itemNames(cfg.gameFolder, cfg.language);
  const have = inventories[me];
  if (!Object.keys(cfg.target).length) {
    const template = Object.fromEntries(Object.entries(have).sort((a, b) => b[1] - a[1]).map(([cls, n]) => [names[cls] ?? cls, n]));
    return `No target list yet. This is what you carry now, as a template for "target":\n${JSON.stringify(template, null, 2)}`;
  }
  const { missing, unknown } = compare(have, cfg.target, names);
  const width = Math.max(0, ...missing.map(([n]) => n.length));
  return [
    missing.length ? `Missing (as of ${asOf}):` : `All there (as of ${asOf})`,
    ...missing.map(([name, count, want]) => `${name.padEnd(width)} ${String(want - count).padStart(5)}`),
    ...unknown.map((u) => `? "${u}" unknown`),
  ].join('\n');
}

function load() {
  if (!fs.existsSync(SETTINGS)) save(DEFAULTS);
  return { ...DEFAULTS, ...JSON.parse(fs.readFileSync(SETTINGS, 'utf8').replace(/^\uFEFF/, '')) };
}

const mtime = (f) => fs.statSync(f, { throwIfNoEntry: false })?.mtimeMs ?? 0;

// --watch: check again and write status.txt for the overlay.
// Mod: whenever the inventory or the settings change (checked every 2 s). Server: every "minutes".
async function watch() {
  log(`started (version ${VERSION})`);
  let last = '', due = 0;
  for (;;) {
    const cfg = load();
    const stamp = `${mtime(MOD_FILE)}|${mtime(SETTINGS)}`;
    if (cfg.source === 'mod' ? stamp !== last : Date.now() >= due) {
      last = stamp;
      due = Date.now() + Math.max(1, cfg.minutes) * 60_000;
      let text;
      try { text = await check(cfg); } catch (e) { text = `Error: ${e.message}`; log(text); }
      fs.writeFileSync(path.join(DIR, 'status.txt'), text);
    }
    await new Promise((r) => setTimeout(r, 2000));
  }
}

if (import.meta.main) {
  const arg = process.argv[2];
  if (arg === '--settings') { load(); process.exit(); }   // only create the file, for the installer
  (arg === '--watch' ? watch() : check(load(), arg).then(console.log)).catch((e) => {
    console.error(`Error: ${e.message}`);
    try { log(`Error: ${e.message}`); } catch {}
    process.exitCode = 1;
  });
}
