const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { resolveOutsideStroke } = require('../src/components/svgOutsideStroke.ts');

test('all five Figma logo variants retain their exact fill, path and stroke without native masks', () => {
  for (const name of ['ech', 'echo', 'echo0', 'echo0o-black', 'echo0o-white']) {
    const xml = fs.readFileSync(path.join(__dirname, '../assets/opening-v2', name + '.svg'), 'utf8');
    const result = resolveOutsideStroke(xml);
    assert.doesNotMatch(result, /<mask\b|<use\b/, name);
    const width = xml.match(/stroke-width="([^"]+)"/)[1];
    const color = xml.match(/\bstroke="([^"]+)"/)[1];
    const fill = xml.match(/<use\b[^>]*fill="([^"]+)"/)[1];
    assert.ok(result.includes(`stroke-width="${width}"`), name);
    assert.ok(result.includes(`stroke="${color}"`), name);
    assert.ok(result.includes(`fill="${fill}"`), name);
    assert.ok(result.indexOf(`stroke="${color}"`) < result.lastIndexOf(`fill="${fill}"`), name);
    assert.equal(resolveOutsideStroke(result), result, name);
  }
});
