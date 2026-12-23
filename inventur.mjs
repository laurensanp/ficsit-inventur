// Ficsit-Inventur: reads your Satisfactory inventory and tells you what is missing from your target list.
//   node inventur.mjs              check once (source from settings.json: the client mod by default)
//   node inventur.mjs file.sav     read a local .sav instead
//   node inventur.mjs --watch      keep checking, writes status.txt for the overlay
import fs from 'node:fs';
import https from 'node:https';
import path from 'node:path';
import { Parser } from '@etothepii/satisfactory-file-parser';

export const VERSION = '0.13.0';
const DIR = import.meta.dirname;
const SETTINGS = path.join(DIR, 'settings.json');
const LOG = path.join(DIR, 'ficsit-inventur.log');
// The client mod (mod/FicsitInventur) writes your inventory here
export const MOD_FILE = path.join(process.env.LOCALAPPDATA ?? '', 'ficsit-inventur', 'inventory.json');
const FREE_SLOTS = 6;   // kept free for what you pick up on the way
const MAX_STACKS = 2;   // no automatic amount asks for more than this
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
  toggleKey: 'Insert',
  auto: true,
  exclude: ['Biomass'],
  preset: 'build',
  presets: {},
  target: {},
};

// Automatic target from what is unlocked (the mod lists the bought schematics, the game's docs say what they unlock).
// "preset" picks what you are about to do; "target" in settings.json wins over all of them:
//   build       enough for every building in the build menu, and more of what many buildings use (default)
//   milestones  the cost of the milestones still open in your current tier
//   explore     fuel, ammo and healing you can make
//   all         every part you can make, plus both of the above
// Your own presets go in "presets": { "trains": { "Steel Beam": 500 } }, they are used as they are.
export const PRESETS = ['build', 'milestones', 'explore', 'all'];
// buildings there is only one of, standing from the start: not part of "enough for every building"
const ONCE = /^Recipe_(SpaceElevator|TradingPost|HubTerminal|WorkBench)_C$/;
// FICSMAS (the winter event): its schematics and items never count
const FICSMAS = /XMas|Ficsmas|^Desc_(Gift|Snow|CandyCane|Fireworks|Snowball)/i;
const EXPLORE = /Biofuel|Rebar|Cartridge|Ammo|Nobelisk|Inhaler|Medicinal|Berry|Nut|Shroom/i;
const classes = (text) => [...String(text ?? '').matchAll(/\.([\w-]+_C)\\?'"?(?:,Amount=(\d+))?/g)].map(([, c, n]) => [c, Number(n ?? 1)]);
const roundUp = (n) => Math.ceil(n / 50) * 50;
const MAX = 2000;   // a building with many variants (foundations) must not ask for ten thousand concrete

// Cut the automatic amounts down to what fits in your inventory, keeping the order of need:
// every part gets one stack first (most-needed first), the slots left go to the big ones in proportion.
export function fitSlots(target, docs, free) {
  const stack = (c) => Number(docs[c]?.mCachedStackSize) || 100;
  const order = Object.keys(target).sort((a, b) => target[b] - target[a]);
  const wanted = Object.fromEntries(order.map((c) => [c, Math.ceil(target[c] / stack(c))]));
  const total = order.reduce((sum, c) => sum + wanted[c], 0);
  if (total <= free) return target;
  const kept = order.slice(0, Math.max(0, free));
  const give = Object.fromEntries(kept.map((c) => [c, 1]));
  const extra = kept.reduce((sum, c) => sum + wanted[c] - 1, 0);
  let left = free - kept.length;
  const share = left;
  for (const c of kept) { const n = extra ? Math.floor((wanted[c] - 1) * share / extra) : 0; give[c] += n; left -= n; }
  for (const c of kept) if (left > 0 && give[c] < wanted[c]) { give[c]++; left--; }
  return Object.fromEntries(kept.map((c) => [c, Math.min(target[c], give[c] * stack(c))]));
}

// Fill the slots that are still free with full stacks, shared by weight (the most-used parts get the most).
// One slot at a time to the part with the highest weight per piece it would have (like seats in an election):
// one slot more or less changes one part by one stack, nothing else jumps.
export function fillSlots(target, docs, free, weight) {
  const stack = (c) => Number(docs[c]?.mCachedStackSize) || 100;
  const out = { ...target };
  const stacks = {};
  for (const c of Object.keys(weight)) { stacks[c] = Math.max(1, Math.ceil((out[c] ?? 0) / stack(c))); out[c] = stacks[c] * stack(c); }   // whole stacks
  let left = free - Object.keys(out).reduce((sum, c) => sum + Math.ceil(out[c] / stack(c)), 0);
  const parts = Object.keys(weight).filter((c) => weight[c] > 0);
  if (left <= 0 || !parts.length) return target;
  for (; left > 0; left--) {
    // per piece, not per slot: a stack of concrete holds 500, one of iron plates 200
    const c = parts.reduce((best, x) => (weight[x] / ((stacks[x] + 1) * stack(x)) > weight[best] / ((stacks[best] + 1) * stack(best)) ? x : best));
    stacks[c]++; out[c] += stack(c);
  }
  return out;
}

// Everything you can really have by now: found in the world, or made by an unlocked recipe in an unlocked machine
// from parts you can have. A part from a crash site whose recipe is still locked is not in here.
const PUMPS = { Desc_Water_C: 'Desc_WaterPump_C', Desc_LiquidOil_C: 'Desc_OilPump_C', Desc_NitrogenGas_C: 'Desc_FrackingSmasher_C' };
export function obtainable(docs, recipes) {
  const all = Object.values(docs).filter((d) => d.mProduct), made = new Set(all.flatMap((d) => classes(d.mProduct).map(([c]) => c)));
  const open = [...recipes].map((r) => docs[r]).filter(Boolean);
  const built = new Set(open.filter((d) => /BuildGun/.test(d.mProducedIn)).flatMap((d) => classes(d.mProduct).map(([c]) => c)));
  const parts = open.filter((d) => !/BuildGun/.test(d.mProducedIn)).filter((d) => {
    const machines = [...String(d.mProducedIn ?? '').matchAll(/\.Build_(\w+_C)/g)].map(([, c]) => `Desc_${c}`);
    return !machines.length || /WorkBenchComponent|WorkshopComponent/.test(d.mProducedIn) || machines.some((m) => built.has(m) || !made.has(m));
  });
  const can = new Set(Object.keys(docs).filter((c) => (PUMPS[c] ? built.has(PUMPS[c]) : docs[c].group === 'FGResourceDescriptor' || !made.has(c))));
  for (let size = -1; size !== can.size;) {
    size = can.size;
    for (const d of parts) if (classes(d.mIngredients).every(([c]) => can.has(c))) for (const [c] of classes(d.mProduct)) can.add(c);
  }
  return can;
}

export function autoTarget(docs, bought, preset = 'build') {
  const owned = new Set(bought);
  const recipes = new Set(bought.filter((s) => !FICSMAS.test(s)).flatMap((s) => (docs[s]?.mUnlocks ?? []).flatMap((u) => classes(u.mRecipes).map(([c]) => c))));
  const can = obtainable(docs, recipes);
  const isPart = (c) => can.has(c) && !FICSMAS.test(c) && docs[c]?.mForm === 'RF_SOLID' && /Descriptor(Biomass|NuclearFuel|PowerBoosterFuel)?$|AmmoType|Consumable/.test(docs[c].group) && !/Building|Vehicle|Equipment/.test(docs[c].group);
  const craftable = new Set(), use = {}, uses = {}, single = {};
  for (const r of recipes) {
    const recipe = docs[r];
    if (!recipe) continue;
    for (const [c] of classes(recipe.mProduct)) if (isPart(c)) craftable.add(c);   // ores and wood are never products
    // one-off buildings (Space Elevator, AWESOME Shop) count at most 50 each
    if (/BuildGun/.test(recipe.mProducedIn) && classes(recipe.mIngredients).every(([c]) => can.has(c))) for (const [c, n] of classes(recipe.mIngredients)) { use[c] = (use[c] ?? 0) + Math.min(n, 50); uses[c] = (uses[c] ?? 0) + 1; if (!ONCE.test(r)) single[c] = Math.max(single[c] ?? 0, n); }
  }
  const want = {}, raise = (c, n) => { if (craftable.has(c)) want[c] = Math.max(want[c] ?? 0, n); };
  if (preset === 'all') for (const c of craftable) raise(c, 50);
  // build: more of what many buildings use (at least 3), and always enough for any one building of the build menu (min)
  const weight = {};   // how much the buildings use it: who gets the slots that are left
  for (const [c, n] of Object.entries(use)) if (preset === 'all' || (preset === 'build' && uses[c] >= 3)) { raise(c, Math.min(MAX, roundUp(n * 4))); if (craftable.has(c)) weight[c] = n; }
  const min = {};
  if (preset === 'all' || preset === 'build') {
    for (const [c, n] of Object.entries(single)) if (isPart(c) && docs[c].group !== 'FGResourceDescriptor') { min[c] = n; want[c] = Math.max(want[c] ?? 0, n); }
  }
  if (preset === 'explore') for (const c of craftable) if (EXPLORE.test(docs[c].mDisplayName ?? c)) raise(c, Number(docs[c].mCachedStackSize) || 100);
  const tier = Math.max(-1, ...bought.filter((s) => docs[s]?.mType === 'EST_Milestone').map((s) => Number(docs[s].mTechTier)));
  if (preset === 'all' || preset === 'milestones') for (const [s, d] of Object.entries(docs)) {
    if (d.mType !== 'EST_Milestone' || owned.has(s) || Number(d.mTechTier) > tier) continue;
    for (const [c, n] of classes(d.mCost)) if (isPart(c)) want[c] = (want[c] ?? 0) + n;   // all open milestones together
  }
  return { tier, target: want, min, weight };
}
const SLOTS = ['mInventory', 'mArmsEquipmentSlot', 'mBackEquipmentSlot', 'mLegsEquipmentSlot', 'mHeadEquipmentSlot', 'mBodyEquipmentSlot'];

const log = (text) => fs.appendFileSync(LOG, `${new Date().toISOString()} ${text}\n`);
const save = (cfg) => fs.writeFileSync(SETTINGS, JSON.stringify(cfg, null, 2) + '\n');

// One call to the official server API. Servers usually have a self-signed certificate:
// its fingerprint is pinned on first use; after that it must match, or no password is sent.
export function api(cfg, fn, data = {}, token) {
  const [host, port = '7777'] = cfg.server.split(':');
  return new Promise((resolve, reject) => {
    const req = https.request({
      host, port, path: '/api/v1', method: 'POST', agent: false, rejectUnauthorized: false, timeout: 120_000,
      headers: { 'Content-Type': 'application/json', ...(token && { Authorization: `Bearer ${token}` }) },
    }, (res) => {
      const parts = [];
      res.on('data', (p) => parts.push(p));
      res.on('error', reject);   // connection lost in the middle of the answer
      res.on('end', () => {
        const body = Buffer.concat(parts);
        if (res.headers['content-disposition']) return resolve(body);   // a file (DownloadSaveGame)
        let json;
        try { json = body.length ? JSON.parse(body.toString('utf8')) : {}; }
        catch { return reject(new Error(`Not a Satisfactory server API (${cfg.server}, status ${res.statusCode})`)); }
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

// Every class in the docs the game ships (CommunityResources/Docs/<language>.json), with its group
export function gameDocs(gameFolder, language = 'en-US') {
  const file = path.join(gameFolder, 'CommunityResources', 'Docs', `${language}.json`);
  if (!fs.existsSync(file)) return {};
  const raw = fs.readFileSync(file);
  const text = (raw[0] === 0xff ? raw.toString('utf16le') : raw.toString('utf8')).replace(/^\uFEFF/, '');
  return Object.fromEntries(JSON.parse(text).flatMap((g) => g.Classes.map((c) => [c.ClassName, { ...c, group: g.NativeClass.replace(/^.*\.|'$/g, '') }])));
}

// Class name -> display name
export const itemNames = (docs) => Object.fromEntries(Object.entries(docs).filter(([, c]) => c.mDisplayName).map(([k, c]) => [k, c.mDisplayName]));

// target: { name or class: amount } -> { missing: [[name, have, want]], unknown: [name] }
// Display name or class -> class. Recipes and sink entries share the item's name: the first class wins, unless you own another one
function resolver(have, names) {
  // an item beats a recipe, schematic or sink entry of the same name; among items, the one you own
  const rank = (c) => (/^(Recipe|Schematic|ResourceSink|Research)/.test(c) ? 2 : 0) + (have[c] === undefined ? 1 : 0);
  const byName = {};
  for (const [cls, n] of Object.entries(names)) {
    const key = n.toLowerCase();
    if (!byName[key] || rank(cls) < rank(byName[key])) byName[key] = cls;
  }
  return (entry) => byName[entry.toLowerCase()] ?? (names[entry] || have[entry] !== undefined ? entry : null);
}

export function compare(have, target, names) {
  const resolve = resolver(have, names);
  const missing = [], unknown = [];
  for (const [entry, want] of Object.entries(target)) {
    const cls = resolve(entry);
    if (!cls) { unknown.push(entry); continue; }
    const count = have[cls] ?? 0;
    if (count < want) missing.push([names[cls] ?? entry, count, want, cls]);
  }
  return { missing, unknown, classes: Object.fromEntries(Object.keys(target).map((e) => [resolve(e), target[e]]).filter(([c]) => c)) };
}

// Where the inventory comes from: the mod's .json, a local .sav or the server's save
async function fetchInventories(cfg, file = cfg.source === 'mod' ? MOD_FILE : undefined) {
  if (file?.endsWith('.json')) {
    if (!fs.existsSync(file)) throw new Error('No data from the mod yet. Start the game with the mod and join a world.');
    const { player, items, schematics, slots } = JSON.parse(fs.readFileSync(file, 'utf8'));
    return { inventories: { [player || 'me']: items }, schematics, slots, asOf: fs.statSync(file).mtime.toLocaleTimeString('en-GB') };
  }
  if (file) return { inventories: inventoriesFromSave(fs.readFileSync(file)), asOf: path.basename(file) };
  const { buf, asOf } = await saveFromServer(cfg);
  return { inventories: inventoriesFromSave(buf), asOf };
}

// One pass: fetch the inventory, compare, return the text for the overlay/console
// One pass: { text for status.txt, rows for the overlay: { kind: missing | surplus, cls, name, n } }
export async function evaluate(cfg, file) {
  const { inventories, asOf, schematics, slots } = await fetchInventories(cfg, file);
  const players = Object.keys(inventories);
  const me = players.length === 1 ? players[0] : players.find((p) => p.toLowerCase() === cfg.player.toLowerCase());
  if (!me) return { text: `Which player are you? Set "player" in settings.json:\n  ${players.join('\n  ')}`, rows: [] };

  const docs = gameDocs(cfg.gameFolder, cfg.language);
  const names = itemNames(docs);
  const have = inventories[me];
  const own = cfg.presets?.[cfg.preset];
  const auto = own ? { tier: -1, target: {}, fixed: own }
    : cfg.auto && schematics?.length ? autoTarget(docs, schematics, PRESETS.includes(cfg.preset) ? cfg.preset : 'build') : null;   // schematics only come from the mod
  const stack = (c) => Number(docs[c]?.mCachedStackSize) || 100;
  const carriable = (c) => !/Equipment|Building|Vehicle/.test(docs[c]?.group ?? 'Equipment');
  if (auto && !own) {
    // "exclude" in settings: never asked for
    const resolveX = resolver(have, names);
    for (const e of cfg.exclude ?? []) { const c = resolveX(e); if (c) { delete auto.target[c]; delete auto.min?.[c]; } }
    // at most 2 stacks of anything. What you carry adds nothing to the list: only progress and your own "target" do
    for (const c of Object.keys(auto.target)) auto.target[c] = Math.max(Math.min(auto.target[c], MAX_STACKS * stack(c)), auto.min?.[c] ?? 0);
  }
  if (auto && slots) {
    // your own entries come first; worn equipment takes no inventory slot; 6 slots stay free for pickups
    const resolve = resolver(have, names);
    const mine = new Set(Object.keys(cfg.target).map(resolve));
    let free = slots - FREE_SLOTS;
    for (const [entry, n] of Object.entries(cfg.target)) {
      const c = resolve(entry);
      if (c) delete auto.target[c];
      if (!/Equipment/.test(docs[c]?.group ?? '')) free -= Math.ceil(n / (Number(docs[c]?.mCachedStackSize) || 100));
    }
    auto.target = fitSlots(auto.target, docs, free);
    if (auto.weight) auto.target = fillSlots(auto.target, docs, free, Object.fromEntries(Object.entries(auto.weight).filter(([c]) => c in auto.target)));   // and fill the rest, so only the free slots stay empty
    for (const [c, n] of Object.entries(auto.min ?? {})) if (!mine.has(c)) auto.target[c] = Math.max(auto.target[c] ?? 0, n);   // never cut below one of each building
  }
  const target = { ...auto?.target, ...auto?.fixed, ...cfg.target };
  if (!Object.keys(target).length) {
    const template = Object.fromEntries(Object.entries(have).sort((a, b) => b[1] - a[1]).map(([cls, n]) => [names[cls] ?? cls, n]));
    return { text: `No target list yet. This is what you carry now, as a template for "target":\n${JSON.stringify(template, null, 2)}`, rows: [] };
  }
  const { missing, unknown, classes: wanted } = compare(have, target, names);
  const SHOWN = 12, SURPLUS = 10;   // the overlay stays small: most-needed first
  if (auto) missing.sort((a, b) => b[2] - a[2] || (b[2] - b[1]) - (a[2] - a[1]));
  const more = missing.length - SHOWN;
  if (more > 0) missing.length = SHOWN;
  // too much: parts you carry beyond the target, the ones that take the most slots first
  const surplus = Object.entries(have)
    .filter(([c]) => carriable(c))
    .map(([c, n]) => [names[c] ?? c, n - (wanted[c] ?? 0), c])
    .filter(([, n]) => n > 0)
    .sort((a, b) => b[1] / stack(b[2]) - a[1] / stack(a[2]));
  const moreSurplus = Math.max(0, surplus.length - SURPLUS);   // said, so nothing drops off the list without a word
  surplus.length = Math.min(surplus.length, SURPLUS);
  const width = Math.max(0, ...missing.map(([n]) => n.length), ...surplus.map(([n]) => n.length));
  const title = (missing.length ? `Missing (as of ${asOf}` : `All there (as of ${asOf}`) + (auto ? `, ${cfg.preset}${auto.tier >= 0 ? `, tier ${auto.tier}` : ''})` : ')');
  const text = [
    title + (missing.length ? ':' : ''),
    ...missing.map(([name, count, want]) => `${name.padEnd(width)} ${String(want - count).padStart(5)}`),
    ...(more > 0 ? [`... and ${more} more`] : []),
    ...unknown.map((u) => `? "${u}" unknown`),
    ...(surplus.length ? ['Too much:', ...surplus.map(([name, n]) => `${name.padEnd(width)} ${String(n).padStart(5)}`)] : []),
    ...(moreSurplus ? [`... and ${moreSurplus} more`] : []),
  ].join('\n');
  const rows = [
    ...missing.map(([name, count, want, cls]) => ({ kind: 'missing', cls, name, n: want - count })),
    ...surplus.map(([name, n, cls]) => ({ kind: 'surplus', cls, name, n })),
  ];
  return { text, rows, title, more: Math.max(0, more), moreSurplus, target };
}

export const check = async (cfg, file) => (await evaluate(cfg, file)).text;

function readSettings() {
  try { return JSON.parse(fs.readFileSync(SETTINGS, 'utf8').replace(/^\uFEFF/, '')); }
  catch { throw new Error('settings.json is not valid JSON, please check it (a missing comma or quote?).'); }   // not the original message: it quotes the file, passwords included
}

function load() {
  if (!fs.existsSync(SETTINGS)) save(DEFAULTS);
  return { ...DEFAULTS, ...readSettings() };
}

const mtime = (f) => fs.statSync(f, { throwIfNoEntry: false })?.mtimeMs ?? 0;

// Item icons for the overlay, 64 px from the Satisfactory wiki, kept in icons64/<class>.png.
// One try per item and run: an item without a wiki picture just shows without icon.
const ICONS = path.join(DIR, 'icons64');
const tried = new Set();
async function icons(rows) {
  fs.mkdirSync(ICONS, { recursive: true });
  for (const { cls, name } of rows) {
    const file = path.join(ICONS, `${cls}.png`);
    if (tried.has(cls) || fs.existsSync(file)) continue;
    tried.add(cls);
    try {
      const res = await fetch(`https://satisfactory.wiki.gg/wiki/Special:FilePath/${encodeURIComponent(name.replaceAll(' ', '_'))}.png?width=64`,
        { headers: { 'User-Agent': 'ficsit-inventur' }, signal: AbortSignal.timeout(10_000) });
      if (res.ok && res.headers.get('content-type') === 'image/png') fs.writeFileSync(file, Buffer.from(await res.arrayBuffer()));
      else log(`no icon for ${name} (${res.status})`);
    } catch (e) { log(`no icon for ${name}: ${e.message}`); }
  }
}

// --watch: check again and write status.txt and status.json for the overlay.
// Mod: whenever the inventory or the settings change (checked every 2 s). Server: every "minutes".
async function watch() {
  log(`started (version ${VERSION})`);
  let last = '', due = 0;
  for (;;) {
    try { process.kill(process.ppid, 0); }
    catch (e) { if (e.code === 'ESRCH') { log('overlay is gone without closing (killed or crashed), stopping too'); return; } }
    let cfg = DEFAULTS, broken;
    try { cfg = load(); } catch (e) { broken = e; }
    const stamp = `${mtime(MOD_FILE)}|${mtime(SETTINGS)}`;
    if (cfg.source === 'mod' ? stamp !== last : Date.now() >= due) {
      last = stamp;
      due = broken ? 0 : Date.now() + Math.max(1, cfg.minutes) * 60_000;
      let result;
      try {
        if (broken) throw broken;
        result = await evaluate(cfg);
      } catch (e) { result = { text: `Error: ${e.message}`, rows: [], title: `Error: ${e.message}` }; log(result.text); }
      await icons(result.rows);
      fs.writeFileSync(path.join(DIR, 'status.json'), JSON.stringify(result));
      fs.writeFileSync(path.join(DIR, 'status.txt'), result.text);
    }
    await new Promise((r) => setTimeout(r, 2000));
  }
}

if (import.meta.main) {
  const arg = process.argv[2];
  if (arg === '--settings') { load(); process.exit(); }   // only create the file, for the installer
  if (arg === '--game') {   // the installer found the game here
    load();
    save({ ...readSettings(), gameFolder: process.argv[3] });
    process.exit();
  }
  (arg === '--watch' ? watch() : check(load(), arg).then(console.log)).catch((e) => {
    console.error(`Error: ${e.message}`);
    try { log(`Error: ${e.message}`); } catch {}
    process.exitCode = 1;
  });
}
