const test = require('node:test');
const assert = require('node:assert/strict');
const { openingZoomFrame } = require('../src/opening/zoomGeometry.ts');
const layout = { width: 393, height: 852, x: 36.59, y: 312.577, pivotX: 175.375, pivotY: 60.5 };

test('zoom begins at the original O counter without a position jump', () => {
  const start = openingZoomFrame(0, 72, layout);
  assert.equal(start.zoom, 1);
  assert.equal(start.cx, layout.x + layout.pivotX);
  assert.equal(start.cy, layout.y + layout.pivotY);
});
test('O counter stays at the screen center through the enlarged portion on different phone sizes', () => {
  for (const [width, height] of [[393, 852], [402, 874], [375, 812]]) {
    for (const progress of [.18, .4, .56, .78, 1]) {
      const frame = openingZoomFrame(progress, 72, { ...layout, width, height });
      assert.equal(frame.cx, width / 2);
      assert.equal(frame.cy, height / 2);
      assert.ok(frame.zoom >= 2.2 && frame.zoom <= 72);
    }
  }
});
