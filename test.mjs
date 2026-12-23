import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import https from 'node:https';
import { EventEmitter } from 'node:events';
import { spawn, spawnSync } from 'node:child_process';
import { api, compare, inventoriesFromSave } from './inventur.mjs';

const names = { Desc_SteelBeam_C: 'Steel Beam', Desc_Cement_C: 'Concrete' };

test('reports only what is below target, by display name', () => {
  const r = compare({ Desc_SteelBeam_C: 50, Desc_Cement_C: 900 }, { 'steel beam': 200, Concrete: 500 }, names);
  assert.deepEqual(r.missing, [['Steel Beam', 50, 200, 'Desc_SteelBeam_C']]);
});

test('class names work too, unknown entries are reported, not swallowed', () => {
  const r = compare({}, { Desc_Cement_C: 10, Nonsense: 1 }, names);
  assert.deepEqual(r.missing, [['Concrete', 0, 10, 'Desc_Cement_C']]);
  assert.deepEqual(r.unknown, ['Nonsense']);
});

test('a recipe with the same name does not hide the item', () => {
  const r = compare({ Desc_Rotor_C: 42 }, { Rotor: 100 }, { Desc_Rotor_C: 'Rotor', Recipe_Rotor_C: 'Rotor', ResourceSink_Rotor_C: 'Rotor' });
  assert.deepEqual(r.missing, [['Rotor', 42, 100, 'Desc_Rotor_C']]);
});

// Optional, against a real save: SAVE=path\to\file.sav npm test
test('reads player inventories from a .sav', { skip: !process.env.SAVE }, () => {
  const inv = inventoriesFromSave(fs.readFileSync(process.env.SAVE));
  assert.ok(Object.keys(inv).length > 0);
});

test('reads the client mod file', async () => {
  const { check } = await import('./inventur.mjs');
  const os = await import('node:os');
  const file = `${os.tmpdir()}/fi-test-inventory.json`;
  fs.writeFileSync(file, JSON.stringify({ player: 'laurens', items: { Desc_SteelBeam_C: 50 } }));
  const text = await check({ gameFolder: '', player: 'someone else', target: { Desc_SteelBeam_C: 200, Desc_Cement_C: 1 } }, file);
  assert.match(text, /Desc_SteelBeam_C\s+150/);
  assert.match(text, /"Desc_Cement_C" unknown/);   // no game folder, so no name list
});

test('automatic target: presets for building, milestones and everything', async () => {
  const { autoTarget, check } = await import('./inventur.mjs');
  const item = (c) => `(ItemClass="/Script/Engine.BlueprintGeneratedClass'/Game/X/${c}.${c}_C'",Amount=`;
  const docs = {
    Schematic_Start_C: { mType: 'EST_Custom', mUnlocks: [{ mRecipes: `("/Script/Engine.BlueprintGeneratedClass'/Game/X/Recipe_Plate.Recipe_Plate_C'","/Script/Engine.BlueprintGeneratedClass'/Game/X/Recipe_Wall.Recipe_Wall_C'","/Script/Engine.BlueprintGeneratedClass'/Game/X/Recipe_Wall2.Recipe_Wall2_C'","/Script/Engine.BlueprintGeneratedClass'/Game/X/Recipe_Wall3.Recipe_Wall3_C'","/Script/Engine.BlueprintGeneratedClass'/Game/X/Recipe_Gift.Recipe_Gift_C'")` }] },
    'Schematic_1-1_C': { mType: 'EST_Milestone', mTechTier: '1', mUnlocks: [] },
    'Schematic_1-2_C': { mType: 'EST_Milestone', mTechTier: '1', mCost: `(${item('Desc_Plate')}300))` },
    'Schematic_2-1_C': { mType: 'EST_Milestone', mTechTier: '2', mCost: `(${item('Desc_Gear')}999))` },
    Recipe_Plate_C: { mProduct: `(${item('Desc_Plate')}2))`, mIngredients: `(${item('Desc_Ore')}3))`, mProducedIn: '("Build_Constructor")' },
    Recipe_Wall_C: { mProduct: `(${item('Desc_Wall')}1))`, mIngredients: `(${item('Desc_Plate')}40))`, mProducedIn: '("/Game/BP_BuildGun.BP_BuildGun_C")' },
    Recipe_Wall2_C: { mProduct: `(${item('Desc_Wall')}1))`, mIngredients: `(${item('Desc_Plate')}1))`, mProducedIn: '("/Game/BP_BuildGun.BP_BuildGun_C")' },
    Recipe_Wall3_C: { mProduct: `(${item('Desc_Wall')}1))`, mIngredients: `(${item('Desc_Plate')}1),${item('Desc_Bow')}5))`, mProducedIn: '("/Game/BP_BuildGun.BP_BuildGun_C")' },
    Recipe_Gift_C: { mProduct: `(${item('Desc_Bow')}1))`, mIngredients: `(${item('Desc_Ore')}1))`, mProducedIn: '("Build_Constructor")' },
    Desc_Bow_C: { mForm: 'RF_SOLID', group: 'FGItemDescriptor', mDisplayName: 'Bow' },
    Desc_Plate_C: { mForm: 'RF_SOLID', group: 'FGItemDescriptor', mDisplayName: 'Plate' },
    Desc_Ore_C: { mForm: 'RF_SOLID', group: 'FGResourceDescriptor', mDisplayName: 'Ore' },
    Desc_Gear_C: { mForm: 'RF_SOLID', group: 'FGItemDescriptor', mDisplayName: 'Gear' },
    Desc_Wall_C: { mForm: 'RF_SOLID', group: 'FGBuildingDescriptor', mDisplayName: 'Wall' },
  };
  const bought = ['Schematic_Start_C', 'Schematic_1-1_C'];
  const { tier, target } = autoTarget(docs, bought);
  assert.equal(tier, 1);
  assert.deepEqual(target, { Desc_Plate_C: 200, Desc_Bow_C: 5 });   // build: (40 + 1 + 1) x 4, rounded up to 50; the bow only as much as its one building needs; no ore, no wall
  assert.deepEqual(autoTarget(docs, bought).min, { Desc_Plate_C: 40, Desc_Bow_C: 5 });   // enough for any one building
  assert.deepEqual(autoTarget(docs, bought, 'milestones').target, { Desc_Plate_C: 300 });   // the open tier-1 milestone, not the tier-2 gear
  assert.deepEqual(autoTarget(docs, bought, 'all').target, { Desc_Plate_C: 500, Desc_Bow_C: 50 });

  const os = await import('node:os');
  const file = `${os.tmpdir()}/fi-test-auto.json`;
  fs.writeFileSync(file, JSON.stringify({ player: 'me', schematics: ['Schematic_Start_C'], items: {} }));
  const text = await check({ gameFolder: '', player: '', auto: true, target: { Concrete: 7 } }, file);
  assert.doesNotMatch(text, /tier/);   // no docs, no tier
  assert.equal(text.match(/Concrete/g).length, 1);   // own target still applies
});

test('the automatic amounts are cut to the free slots, most-needed first', async () => {
  const { fitSlots } = await import('./inventur.mjs');
  const docs = { A_C: { mCachedStackSize: '500' }, B_C: { mCachedStackSize: '50' }, C_C: { mCachedStackSize: '100' } };
  const target = { A_C: 2000, B_C: 250, C_C: 50 };   // wants 4 + 5 + 1 = 10 slots
  assert.deepEqual(fitSlots(target, docs, 10), target);
  assert.deepEqual(fitSlots(target, docs, 5), { A_C: 1000, B_C: 100, C_C: 50 });
  assert.deepEqual(fitSlots(target, docs, 2), { A_C: 500, B_C: 50 });
});

test('an own preset from settings is used as it is', async () => {
  const { check } = await import('./inventur.mjs');
  const os = await import('node:os');
  const file = `${os.tmpdir()}/fi-test-preset.json`;
  fs.writeFileSync(file, JSON.stringify({ player: 'me', schematics: ['X_C'], items: { Desc_SteelBeam_C: 5 } }));
  const text = await check({ gameFolder: '', player: '', auto: true, preset: 'trains', presets: { trains: { Desc_SteelBeam_C: 500 } }, target: {} }, file);
  assert.match(text, /trains/);
  assert.match(text, /Desc_SteelBeam_C\s+495/);
});

test('an item you do not carry still beats a recipe of the same name', () => {
  const r = compare({}, { 'Xeno-Basher': 1 }, { Recipe_XenoBasher_C: 'Xeno-Basher', BP_EquipmentDescriptorStunSpear_C: 'Xeno-Basher' });
  assert.deepEqual(r.missing, [['Xeno-Basher', 0, 1, 'BP_EquipmentDescriptorStunSpear_C']]);
});

test('too much: parts beyond the target come as surplus rows', async () => {
  const { evaluate } = await import('./inventur.mjs');
  const os = await import('node:os');
  const file = `${os.tmpdir()}/fi-test-surplus.json`;
  fs.writeFileSync(file, JSON.stringify({ player: 'me', items: { Desc_SteelPlate_C: 50, Desc_Cement_C: 900 } }));
  const r = await evaluate({ gameFolder: 'C:\\Program Files (x86)\\Steam\\steamapps\\common\\Satisfactory', language: 'en-US', player: '', target: { 'Steel Beam': 200, Concrete: 500 } }, file);
  if (!r.rows.length) return;   // no game installed here: no docs, nothing to classify
  assert.deepEqual(r.rows, [
    { kind: 'missing', cls: 'Desc_SteelPlate_C', name: 'Steel Beam', n: 150 },
    { kind: 'surplus', cls: 'Desc_Cement_C', name: 'Concrete', n: 400 },
  ]);
  assert.match(r.text, /Too much:\nConcrete\s+400/);
});

test('carrying a part never puts it on the list; automatic amounts stop at 2 stacks', async () => {
  const { evaluate } = await import('./inventur.mjs');
  const os = await import('node:os');
  const gameFolder = 'C:\\Program Files (x86)\\Steam\\steamapps\\common\\Satisfactory';
  if (!fs.existsSync(gameFolder)) return;   // needs the game's docs
  const file = `${os.tmpdir()}/fi-test-carry.json`;
  const check = (items) => {
    fs.writeFileSync(file, JSON.stringify({ player: 'me', slots: 60, schematics: ['Schematic_StartingRecipes_C', 'Schematic_1-1_C'], items }));
    return evaluate({ gameFolder, language: 'en-US', player: '', auto: true, preset: 'build', target: { 'Iron Rod': 600 } }, file);
  };
  const r = await check({ Desc_CoolingSystem_C: 17, Desc_IronRod_C: 5 });
  assert.deepEqual(r.rows.find((x) => x.cls === 'Desc_CoolingSystem_C'), { kind: 'surplus', cls: 'Desc_CoolingSystem_C', name: 'Cooling System', n: 17 });
  assert.deepEqual(r.rows.filter((x) => x.cls === 'Desc_IronRod_C').map((x) => x.n), [595]);   // your own entry, once
  assert.ok(!(await check({})).rows.some((x) => x.cls === 'Desc_CoolingSystem_C'));   // put away: gone, not missing
  assert.ok(r.rows.filter((x) => x.kind === 'missing').every((x) => x.n <= 1000));   // concrete: 2 stacks of 500
});

test('build: the amount for one of every building survives the cut to the free slots', async () => {
  const { evaluate } = await import('./inventur.mjs');
  const os = await import('node:os');
  const gameFolder = 'C:\\Program Files (x86)\\Steam\\steamapps\\common\\Satisfactory';
  if (!fs.existsSync(gameFolder)) return;   // needs the game's docs
  const file = `${os.tmpdir()}/fi-test-min.json`;
  fs.writeFileSync(file, JSON.stringify({ player: 'me', slots: 8, schematics: ['Schematic_StartingRecipes_C', 'Schematic_Tutorial1_C', 'Schematic_Tutorial1_5_C', 'Schematic_Tutorial2_C', 'Schematic_Tutorial3_C', 'Schematic_Tutorial4_C', 'Schematic_Tutorial5_C', 'Schematic_1-1_C', 'Schematic_1-2_C', 'Schematic_2-1_C', 'Schematic_3-1_C'], items: {} }));
  const r = await evaluate({ gameFolder, language: 'en-US', player: '', auto: true, preset: 'build', target: {} }, file);
  const rotor = r.rows.find((x) => x.cls === 'Desc_Rotor_C');
  assert.ok(rotor && rotor.n >= 10, 'the coal generator needs 10 rotors, so at least 10 are asked for even with 2 free slots');
});

test('FICSMAS never counts, and "exclude" keeps parts out', async () => {
  const { evaluate } = await import('./inventur.mjs');
  const os = await import('node:os');
  const gameFolder = 'C:\\Program Files (x86)\\Steam\\steamapps\\common\\Satisfactory';
  if (!fs.existsSync(gameFolder)) return;   // needs the game's docs
  const file = `${os.tmpdir()}/fi-test-xmas.json`;
  const schematics = ['Schematic_StartingRecipes_C', 'Schematic_1-1_C', 'Schematic_XMassTree_T1_C', 'Research_XMas_1_C', 'Schematic_5-1_C'];
  fs.writeFileSync(file, JSON.stringify({ player: 'me', slots: 60, schematics, items: { Desc_XmasBranch_C: 3, Desc_GenericBiomass_C: 50 } }));
  const r = await evaluate({ gameFolder, language: 'en-US', player: '', auto: true, preset: 'build', exclude: ['Biomass'], target: {} }, file);
  assert.ok(!r.rows.some((x) => x.kind === 'missing' && (/FICSMAS|Candy/.test(x.name) || x.name === 'Biomass')));
  assert.ok(r.rows.some((x) => x.kind === 'surplus' && x.name === 'Biomass'));   // carried but excluded: too much
});

test('free slots are filled with whole stacks, most-used parts get the most', async () => {
  const { fillSlots } = await import('./inventur.mjs');
  const docs = { A_C: { mCachedStackSize: '500' }, B_C: { mCachedStackSize: '100' }, C_C: { mCachedStackSize: '50' } };
  const out = fillSlots({ A_C: 300, B_C: 100, C_C: 5 }, docs, 10, { A_C: 300, B_C: 100 });
  assert.deepEqual(out, { A_C: 1500, B_C: 600, C_C: 5 });   // 7 slots left, shared by pieces: A 3 stacks of 500, B 6 of 100, about 300:100 per use
  const less = fillSlots({ A_C: 300, B_C: 100, C_C: 5 }, docs, 9, { A_C: 300, B_C: 100 });
  assert.equal(Object.keys(out).filter((c) => out[c] !== less[c]).length, 1);   // one slot less: one part changes by one stack
  const used = Object.entries(out).reduce((sum, [c, n]) => sum + Math.ceil(n / Number(docs[c].mCachedStackSize)), 0);
  assert.equal(used, 10);
  assert.deepEqual(fillSlots({ A_C: 5000 }, docs, 3, { A_C: 1 }), { A_C: 5000 });   // already full: unchanged
});

test('only parts your progress really allows: recipe, machine and every ingredient', async () => {
  const { gameDocs, obtainable } = await import('./inventur.mjs');
  const docs = gameDocs('C:\\Program Files (x86)\\Steam\\steamapps\\common\\Satisfactory');
  if (!docs.Recipe_Motor_C) return;   // needs the game's docs
  const start = ['Recipe_IngotIron_C', 'Recipe_IronRod_C', 'Recipe_Screw_C', 'Recipe_SmelterBasicMk1_C', 'Recipe_ConstructorMk1_C'];
  const can = (...more) => obtainable(docs, [...start, ...more]);
  assert.ok(can().has('Desc_IronScrew_C') && can().has('Desc_SAM_C') && !can().has('Desc_Motor_C'));
  assert.ok(!can('Recipe_Motor_C').has('Desc_Motor_C'));   // recipe there, stator and rotor not
  assert.ok(!can('Recipe_Plastic_C').has('Desc_Plastic_C'));   // no refinery, no oil
  assert.ok(can('Recipe_Plastic_C', 'Recipe_OilRefinery_C', 'Recipe_OilPump_C').has('Desc_Plastic_C'));
});

// A server answer without a server: api() only needs https.request
const answer = (t, send) => t.mock.method(https, 'request', (_, onResponse) => {
  const req = new EventEmitter(), socket = Object.assign(new EventEmitter(), { getPeerCertificate: () => ({ fingerprint256: 'AA' }) });
  req.end = () => { const res = Object.assign(new EventEmitter(), { headers: {}, statusCode: 502 }); onResponse(res); send(res); };
  setImmediate(() => { req.emit('socket', socket); socket.emit('secureConnect'); });
  return req;
});

test('server: an answer that is not JSON is an error, not a crash', async (t) => {
  answer(t, (res) => { res.emit('data', Buffer.from('<html>Bad Gateway')); res.emit('end'); });
  await assert.rejects(api({ server: 'x:1', certificate: 'AA' }, 'HealthCheck'), /Not a Satisfactory server API/);
});

test('server: a connection lost in the middle of the answer is an error, not a hang', async (t) => {
  answer(t, (res) => { if (!res.emit('error', new Error('aborted'))) assert.fail(); });
  await assert.rejects(api({ server: 'x:1', certificate: 'AA' }, 'HealthCheck'), /aborted/);
});

test('--watch survives a broken settings.json and never logs the password', async (t) => {
  const dir = fs.mkdtempSync(path.join(import.meta.dirname, 'tmp-'));   // in here, so node_modules is found
  const at = (f) => path.join(dir, f);
  fs.copyFileSync(path.join(import.meta.dirname, 'inventur.mjs'), at('inventur.mjs'));
  fs.writeFileSync(at('settings.json'), '{ "password": secret1234 }');
  const child = spawn(process.execPath, [at('inventur.mjs'), '--watch'], { env: { ...process.env, LOCALAPPDATA: dir }, stdio: 'ignore' });
  t.after(async () => { const gone = new Promise((r) => child.once('exit', r)); if (child.kill()) await gone; fs.rmSync(dir, { recursive: true }); });
  const status = async (re) => { for (let i = 0; i < 80; i++) { try { if (re.test(fs.readFileSync(at('status.txt'), 'utf8'))) return; } catch {} await new Promise((r) => setTimeout(r, 100)); } assert.fail(`status.txt never matched ${re}`); };
  await status(/settings\.json is not valid JSON/);
  fs.writeFileSync(at('settings.json'), '{}');
  await status(/No data from the mod/);
  assert.equal(child.exitCode, null);
  assert.doesNotMatch(fs.readFileSync(at('ficsit-inventur.log'), 'utf8'), /secret/);
});

test('install.ps1: install, update, uninstall in a sandbox', { skip: process.platform !== 'win32' }, () => {
  const r = spawnSync('powershell', ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', path.join(import.meta.dirname, 'test-install.ps1')], { encoding: 'utf8' });
  assert.equal(r.status, 0, r.stdout + r.stderr);
});
