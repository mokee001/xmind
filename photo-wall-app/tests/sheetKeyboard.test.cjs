const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const ts = require('typescript');
const vm = require('node:vm');

const source = ts.transpileModule(fs.readFileSync('src/components/sheetKeyboard.ts', 'utf8'), {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022 },
}).outputText;

function keyboard(initial, height = 852) {
  const listeners = new Map(), animations = [], insets = [];
  const Keyboard = {
    metrics: () => initial,
    addListener(name, listener) {
      listeners.set(name, listener);
      return { remove: () => listeners.delete(name) };
    },
    scheduleLayoutAnimation: event => animations.push(event),
  };
  const scope = { exports: {}, require: () => ({ Keyboard }) };
  vm.runInNewContext(source, scope);
  const stop = scope.exports.followSheetKeyboard(height, value => insets.push(value));
  const emit = (name, screenY, size, duration = 250, isEventFromThisApp = true) => {
    const event = { endCoordinates: { screenY, height: size }, duration, easing: 'keyboard', isEventFromThisApp };
    listeners.get(name)?.(event);
    return event;
  };
  return { animations, emit, insets, listeners, stop };
}

test('nickname sheet follows keyboard, input method and prediction bar changes, then hides once', () => {
  const { animations, emit, insets } = keyboard();
  const show = emit('keyboardWillChangeFrame', 516, 336);
  emit('keyboardWillShow', 516, 336);
  const emoji = emit('keyboardWillChangeFrame', 464, 388, 320);
  const smaller = emit('keyboardWillChangeFrame', 552, 300, 180);
  const hide = emit('keyboardWillHide', 552, 300);
  emit('keyboardWillChangeFrame', 852, 300);
  assert.deepEqual(insets, [0, 336, 388, 300, 0]);
  assert.deepEqual(animations, [show, emoji, smaller, hide]);
});

test('a visible keyboard is respected immediately, and interactive moves use actual overlap', () => {
  const { animations, emit, insets, listeners, stop } = keyboard({ screenY: 331, height: 336 }, 667);
  emit('keyboardWillChangeFrame', 458, 336, 0);
  emit('keyboardWillChangeFrame', 605, 336, 0);
  emit('keyboardWillChangeFrame', 667, 336, 0);
  assert.deepEqual(insets, [336, 209, 62, 0]);
  assert.deepEqual(animations, []);
  stop();
  assert.equal(listeners.size, 0);
  emit('keyboardWillShow', 331, 336);
  assert.equal(insets.at(-1), 0);
});

test('undocked keyboards and other windows do not push the panel offscreen', () => {
  const { emit, insets } = keyboard();
  emit('keyboardWillShow', 550, 302, 250, false);
  emit('keyboardWillChangeFrame', 220, 300);
  emit('keyboardWillChangeFrame', 0, 0);
  assert.deepEqual(insets, [0]);
  emit('keyboardWillShow', 0, 308);
  emit('keyboardWillHide', 0, 0);
  assert.deepEqual(insets, [0, 308, 0]);
});
