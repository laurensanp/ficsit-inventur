import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { compare, inventoriesFromSave } from './inventur.mjs';

const names = { Desc_SteelBeam_C: 'Steel Beam', Desc_Cement_C: 'Concrete' };

test('reports only what is below target, by display name', () => {
  const r = compare({ Desc_SteelBeam_C: 50, Desc_Cement_C: 900 }, { 'steel beam': 200, Concrete: 500 }, names);
  assert.deepEqual(r.missing, [['Steel Beam', 50, 200]]);
});

test('class names work too, unknown entries are reported, not swallowed', () => {
  const r = compare({}, { Desc_Cement_C: 10, Nonsense: 1 }, names);
  assert.deepEqual(r.missing, [['Concrete', 0, 10]]);
  assert.deepEqual(r.unknown, ['Nonsense']);
});

test('a recipe with the same name does not hide the item', () => {
  const r = compare({ Desc_Rotor_C: 42 }, { Rotor: 100 }, { Desc_Rotor_C: 'Rotor', Recipe_Rotor_C: 'Rotor', ResourceSink_Rotor_C: 'Rotor' });
  assert.deepEqual(r.missing, [['Rotor', 42, 100]]);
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

test('automatic target: craftable parts, weighted by building use, plus open milestones of the tier', async () => {
  const { autoTarget, check } = await import('./inventur.mjs');
  const item = (c) => `(ItemClass="/Script/Engine.BlueprintGeneratedClass'/Game/X/${c}.${c}_C'",Amount=`;
  const docs = {
    Schematic_Start_C: { mType: 'EST_Custom', mUnlocks: [{ mRecipes: `("/Script/Engine.BlueprintGeneratedClass'/Game/X/Recipe_Plate.Recipe_Plate_C'","/Script/Engine.BlueprintGeneratedClass'/Game/X/Recipe_Wall.Recipe_Wall_C'")` }] },
    'Schematic_1-1_C': { mType: 'EST_Milestone', mTechTier: '1', mUnlocks: [] },
    'Schematic_1-2_C': { mType: 'EST_Milestone', mTechTier: '1', mCost: `(${item('Desc_Plate')}300))` },
    'Schematic_2-1_C': { mType: 'EST_Milestone', mTechTier: '2', mCost: `(${item('Desc_Gear')}999))` },
    Recipe_Plate_C: { mProduct: `(${item('Desc_Plate')}2))`, mIngredients: `(${item('Desc_Ore')}3))`, mProducedIn: '("Build_Constructor")' },
    Recipe_Wall_C: { mProduct: `(${item('Desc_Wall')}1))`, mIngredients: `(${item('Desc_Plate')}40))`, mProducedIn: '("/Game/BP_BuildGun.BP_BuildGun_C")' },
    Desc_Plate_C: { mForm: 'RF_SOLID', group: 'FGItemDescriptor', mDisplayName: 'Plate' },
    Desc_Ore_C: { mForm: 'RF_SOLID', group: 'FGResourceDescriptor', mDisplayName: 'Ore' },
    Desc_Gear_C: { mForm: 'RF_SOLID', group: 'FGItemDescriptor', mDisplayName: 'Gear' },
    Desc_Wall_C: { mForm: 'RF_SOLID', group: 'FGBuildingDescriptor', mDisplayName: 'Wall' },
  };
  const { tier, target } = autoTarget(docs, ['Schematic_Start_C', 'Schematic_1-1_C']);
  assert.equal(tier, 1);
  assert.deepEqual(target, { Desc_Plate_C: 300 });   // 40 x 4 = 160 for building, the open milestone wants 300; no ore, no wall, no tier-2 gear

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
