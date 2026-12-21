const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const ts = require('typescript');

const groups = {
  '颜色 Color': [['色彩漫步', 'colorwalk_model_1', 10, 'ColorWalk'], ['颜色验证码', 'colorwalk_model_2', 10, 'Color CAPTCHA']],
  '抽象 Abstract': [['6767', 'cool_model_1', 10, 'six-seven'], ['镭射贴纸', 'sticker_model_1', 5, 'Holo Stickers']],
};
const source = path.resolve(__dirname, '../src/home/MoreThemes.tsx');
const code = ts.transpileModule(fs.readFileSync(source, 'utf8'), {
  fileName: source,
  compilerOptions: { module: ts.ModuleKind.CommonJS, jsx: ts.JsxEmit.ReactJSX, target: ts.ScriptTarget.ES2020 },
}).outputText;

// Render the real tabs, covers and buttons with host controls replaced by plain nodes.
function fixture() {
  const hooks = [], drops = [];
  let cursor;
  const deps = {
    react: { useState(initial) {
      const index = cursor++;
      if (!(index in hooks)) hooks[index] = initial;
      return [hooks[index], value => { hooks[index] = value; }];
    } },
    'react/jsx-runtime': require('react/jsx-runtime'),
    'react-native': { Pressable: 'Pressable', View: 'View', Text: 'Text', ScrollView: 'ScrollView',
      StyleSheet: { create: styles => styles } },
    'expo-image': { Image: 'Image' },
    'expo-linear-gradient': { LinearGradient: 'LinearGradient' },
    '../components/BrandLoading': { BrandLoading: 'BrandLoading' },
    './assets': { homeArt: {} },
  };
  const box = { exports: {}, require(name) {
    if (name in deps) return deps[name];
    if (/\.(png|svg|jpg|webp)$/.test(name)) return require.resolve(path.resolve(path.dirname(source), name));
    throw new Error('Unmocked dependency: ' + name);
  } };
  vm.runInNewContext(code, box);
  function render(props = {}) {
    cursor = 0;
    const buttons = [];
    function walk(node, parent) {
      if (node == null || typeof node === 'boolean') return '';
      if (Array.isArray(node)) return node.map(child => walk(child, parent)).join('');
      if (typeof node !== 'object') return String(node);
      if (typeof node.type === 'function') return walk(node.type(node.props), parent);
      if (node.type === 'BrandLoading') return '[loading]';
      const item = { ...node.props, parent };
      item.text = walk(node.props.children, item);
      if (node.type === 'Pressable') buttons.push(item);
      return item.text;
    }
    walk(box.exports.MoreThemes({ onDrop: id => drops.push(id), ...props }));
    return buttons;
  }
  return { render, drops };
}

for (const [category, themes] of Object.entries(groups)) {
  test(category + ' exposes both themes with the right counts and full Drop IDs', () => {
    const { render, drops } = fixture();
    const all = render();
    const labels = themes.map(([title]) => '使用' + title + '主题');
    for (const label of labels) assert.equal(all.filter(b => b.accessibilityLabel === label).length, 1, label);
    all.find(b => b.text === category).onPress();
    const visible = render().filter(b => b.accessibilityLabel);
    assert.deepEqual(visible.map(b => b.accessibilityLabel).sort(), labels.slice().sort());
    for (const [title, id, count, english] of themes) {
      const button = visible.find(b => b.accessibilityLabel === '使用' + title + '主题');
      assert.ok(button.parent.parent.text.includes(title + english), title);
      assert.equal(button.text, 'Drop');
      assert.ok(button.parent.text.startsWith(count + ' pics'), title);
      assert.equal(button.disabled, false);
      button.onPress();
      assert.equal(drops.at(-1), id);
    }
    assert.equal(drops.length, themes.length);
  });
}

test('only the active card shows progress while all Drop buttons are locked', () => {
  const { render } = fixture();
  for (const [title, activeTheme] of Object.values(groups).flat()) {
    const cards = render({ activeTheme, busy: true, progressLabel: '42%' }).filter(b => b.accessibilityLabel);
    assert.ok(cards.every(b => b.disabled && b.accessibilityState.disabled));
    const pending = cards.filter(b => b.accessibilityState.busy);
    assert.deepEqual(pending.map(b => b.accessibilityLabel), ['使用' + title + '主题']);
    assert.equal(pending[0].text, '[loading]42%');
    assert.ok(cards.every(b => b === pending[0] || !b.text.includes('[loading]')));
  }
});

test('unreleased cards stay disabled and do not dispatch a Drop', () => {
  const { render, drops } = fixture();
  const unavailable = render().filter(b => b.text === '即将上线');
  assert.deepEqual(unavailable.map(b => b.accessibilityLabel).sort(),
    ['使用宠物&儿童主题', '使用好友聚会主题', '使用圣诞限定主题'].sort());
  for (const button of unavailable) {
    assert.ok(button.disabled && button.accessibilityState.disabled);
    button.onPress?.();
  }
  assert.deepEqual(drops, []);
});
