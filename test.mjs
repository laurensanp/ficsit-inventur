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
