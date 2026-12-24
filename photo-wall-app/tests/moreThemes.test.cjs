const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const ts = require('typescript');

const groups = {
  '颜色 Color': [['色彩漫步', 'colorwalk_model_1', 10, 'ColorWalk'], ['颜色验证码', 'colorwalk_model_2', 10, 'Color CAPTCHA']],
  '抽象 Abstract': [
    ['6767', 'cool_model_1', 10, 'six-seven'],
    ['镭射贴纸', 'sticker_model_1', 5, 'Holo Stickers'],
    ['超赞', 'go_model_1', 1, 'gogo'],
  ],
  '圣诞 Christmas': [['圣诞限定', 'christmas_model_1', 9, 'Christmas']],
  '日常 Daily': [
    ['旅行日记', 'traveljournal_model_1', 10, 'Travel Diary'],
    ['那年今日老黄历', 'calendar_model_1', 6, 'On This Day'],
    ['我的日常', 'dailylife_model_1', 4, 'Daily life'],
  ],
  '宠物&儿童 Pets & Kids': [
    ['宠物盯', 'petshare_model_1', 9, 'Pet Stare'],
    ['宠物星球', 'petplanet_model_1', 1, 'Pet Planet'],
    ['宠物公园', 'dogs', 5, 'Pet Park'],
  ],
  '拍立得 Polaroid': [['宝丽来拍立得', 'polaroid', 8, 'Polaroid']],
};
const home = path.resolve(__dirname, '../src/home');
const assetPath = name => require.resolve(path.resolve(home, name));
function compile(fileName) {
  return ts.transpileModule(fs.readFileSync(path.join(home, fileName), 'utf8'), {
    fileName,
    compilerOptions: { module: ts.ModuleKind.CommonJS, jsx: ts.JsxEmit.ReactJSX, target: ts.ScriptTarget.ES2020 },
  }).outputText;
}
const code = compile('MoreThemes.tsx');
const modes = { exports: {} };
vm.runInNewContext(compile('../display/dailyTemplateModes.ts'), modes);
const classic = { exports: {} };
vm.runInNewContext(compile('classicThemes.ts'), classic);
const assets = { exports: {}, require: assetPath };
vm.runInNewContext(compile('assets.ts'), assets);

// Render the real tabs, covers and buttons with host controls replaced by plain nodes.
function fixture() {
  const hooks = [], drops = [];
  let pageText;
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
    '../display/dailyTemplateModes': modes.exports,
    './classicThemes': classic.exports,
    './assets': assets.exports,
  };
  const box = { exports: {}, require(name) {
    if (name in deps) return deps[name];
    if (/\.(png|svg|jpg|webp)$/.test(name)) return assetPath(name);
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
      const item = { ...node.props, parent, images: [], textNodes: [] };
      item.text = walk(node.props.children, item);
      if (node.type === 'Image' && typeof item.source === 'string') {
        for (let ancestor = parent; ancestor; ancestor = ancestor.parent) {
          ancestor.images.push(path.basename(item.source));
        }
      } else if (node.type === 'Text') {
        for (let ancestor = parent; ancestor; ancestor = ancestor.parent) ancestor.textNodes.push(item.text);
      }
      if (node.type === 'Pressable') buttons.push(item);
      return item.text;
    }
    pageText = walk(box.exports.MoreThemes({ onDrop: id => drops.push(id), ...props }));
    return buttons;
  }
  return { render, drops, get pageText() { return pageText; } };
}

for (const [category, themes] of Object.entries(groups)) {
  test(category + ' exposes its themes with the right counts and full Drop IDs', () => {
    const { render, drops } = fixture();
    const all = render();
    const labels = themes.map(([title]) => '使用' + title + '主题');
    for (const label of labels) assert.equal(all.filter(b => b.accessibilityLabel === label).length, 1, label);
    all.find(b => b.text === category).onPress();
    const visible = render().filter(b => b.accessibilityLabel);
    assert.deepEqual(visible.map(b => b.accessibilityLabel), labels);
    for (const [title, id, count, english = ''] of themes) {
      const button = visible.find(b => b.accessibilityLabel === '使用' + title + '主题');
      assert.ok(button.parent.parent.text.includes(title + english), title);
      assert.equal(button.text, 'Drop');
      assert.equal(button.parent.text, (count === 1 ? '1 pic' : count + ' pics') + 'Drop', title);
      assert.equal(button.disabled, false);
      button.onPress();
      assert.equal(drops.at(-1), id);
    }
    assert.equal(drops.length, themes.length);
  });
}

test('超赞 / gogo keeps one bilingual card, its cover and its own Drop and progress in All and Abstract', () => {
  const { render, drops } = fixture();
  for (const tab of ['全部 All', '抽象 Abstract']) {
    render().find(b => b.text === tab).onPress();
    const buttons = render();
    const matches = buttons.filter(b => b.accessibilityLabel === '使用超赞主题');
    assert.equal(matches.length, 1);
    assert.ok(!buttons.some(b => b.accessibilityLabel?.includes('go_model_1')));
    const [go] = matches;
    const card = go.parent.parent;
    assert.deepEqual(card.textNodes, ['超赞', 'gogo', '1 pic', 'Drop']);
    assert.deepEqual(card.images.slice().sort(), [
      'mind-in-motion.png', 'sticker_go.png', 'sticker_star1.png', 'sticker_star2.png', 'sticker_star3.png',
    ]);
    go.onPress();
    assert.deepEqual(drops.splice(0), ['go_model_1']);
    const pending = render({ busy: true, activeTheme: 'go_model_1', progressLabel: '42%' })
      .filter(b => b.accessibilityState?.busy);
    assert.deepEqual(pending.map(b => b.accessibilityLabel), ['使用超赞主题']);
    assert.equal(pending[0].text, '[loading]42%');
    assert.deepEqual(pending[0].parent.parent.textNodes, ['超赞', 'gogo', '42%']);
  }
});

test('Daily and Christmas filters never share a Drop or its pending indicator', () => {
  const { render, drops } = fixture();
  const daily = groups['日常 Daily'];
  const all = render();
  const labels = daily.map(([title]) => '使用' + title + '主题');
  const cards = all.filter(b => labels.includes(b.accessibilityLabel));
  assert.deepEqual(cards.map(b => b.accessibilityLabel), labels);
  cards.forEach(b => b.onPress());
  assert.deepEqual(drops, daily.map(([, id]) => id));
  const pending = { busy: true, activeTheme: 'calendar_model_1', progressLabel: '42%' };
  all.find(b => b.text === '圣诞 Christmas').onPress();
  const christmas = render(pending).filter(b => b.accessibilityLabel);
  assert.equal(christmas.length, 1);
  assert.equal(christmas[0].accessibilityLabel, '使用圣诞限定主题');
  assert.ok(christmas[0].disabled && !christmas[0].accessibilityState.busy);
  assert.equal(christmas[0].text, 'Drop');
  render(pending).find(b => b.text === '日常 Daily').onPress();
  const active = render(pending).filter(b => b.accessibilityState?.busy);
  assert.deepEqual(active.map(b => b.accessibilityLabel), ['使用那年今日老黄历主题']);
  assert.equal(active[0].text, '[loading]42%');
});

test('each Daily cover uses its own bundled artwork', () => {
  const { render } = fixture();
  render().find(b => b.text === '日常 Daily').onPress();
  const cards = render().filter(b => b.accessibilityLabel);
  const covers = {
    '使用旅行日记主题': ['travel-lisbon.jpg'],
    '使用那年今日老黄历主题': ['almanac.svg'],
    '使用我的日常主题': ['paper.png', 'frame.png', 'bear.png', 'bow.png', 'cake.png', 'cloud.png'],
  };
  for (const [label, files] of Object.entries(covers)) {
    const card = cards.find(b => b.accessibilityLabel === label).parent.parent;
    assert.deepEqual(card.images.slice().sort(), files.slice().sort(), label);
  }
  const diary = cards.find(b => b.accessibilityLabel === '使用旅行日记主题').parent.parent;
  assert.equal(diary.text, '旅行日记Travel Diary10 picsDrop');
});

test('the Christmas card in All retains the original artwork and starts a nine-photo Drop', () => {
  const { render, drops } = fixture();
  const cards = render().filter(b => b.accessibilityLabel === '使用圣诞限定主题');
  assert.equal(cards.length, 1);
  const [button] = cards;
  const art = assets.exports.homeArt;
  assert.deepEqual(button.parent.parent.images,
    [art.theme, art.tree, art.snowman, art.cookie, art.bells].map(file => path.basename(file)));
  assert.equal(button.parent.text, '9 picsDrop');
  assert.equal(button.accessibilityState.disabled, false);
  button.onPress();
  assert.deepEqual(drops, ['christmas_model_1']);
});

test('Color CAPTCHA and Holo Stickers render their own bundled artwork', () => {
  const cards = fixture().render();
  const art = title => cards.find(b => b.accessibilityLabel === '使用' + title + '主题').parent.parent.images;
  assert.ok(art('颜色验证码').includes('2c540.png'));
  assert.ok(!art('色彩漫步').includes('2c540.png'));
  for (const file of ['sticker-yellow.png', 'sticker-blue.png']) {
    assert.ok(art('镭射贴纸').includes(file));
    assert.ok(!art('6767').includes(file));
  }
});

test('Pet Planet, Pet Stare and Pet Park keep separate covers and Drop actions in All and Pets', () => {
  const { render, drops } = fixture();
  for (const tab of ['全部 All', '宠物&儿童 Pets & Kids']) {
    render().find(b => b.text === tab).onPress();
    const cards = render().filter(b => b.accessibilityLabel);
    if (tab !== '全部 All') assert.equal(cards.length, 3);
    const stare = cards.filter(b => b.accessibilityLabel === '使用宠物盯主题');
    assert.equal(stare.length, 1);
    const card = stare[0].parent.parent;
    assert.ok(card.text.includes('宠物盯Pet Stare'));
    assert.equal(card.images.length, 9);
    assert.ok(card.text.includes('Collection\nof Furry Friends'));
    assert.ok(card.text.includes('PET\nCLUB'));
    assert.equal(stare[0].parent.text, '9 picsDrop');
    assert.equal(stare[0].disabled, false);

    const planet = cards.filter(b => b.accessibilityLabel === '使用宠物星球主题');
    assert.equal(planet.length, 1);
    assert.deepEqual(planet[0].parent.parent.images, ['pet-planet.svg']);
    assert.deepEqual(planet[0].parent.parent.textNodes, ['宠物星球', 'Pet Planet', '1 pic', 'Drop']);
    assert.ok(!cards.some(b => b.accessibilityLabel.includes('petplanet_model_1')));

    const park = cards.filter(b => b.accessibilityLabel === '使用宠物公园主题');
    assert.equal(park.length, 1);
    const [dogs] = park;
    assert.ok(dogs.parent.parent.images.includes('462cf.png'));
    assert.deepEqual(dogs.parent.parent.textNodes, ['宠物公园', 'Pet Park', '5 pics', 'Drop']);
    assert.equal(dogs.disabled, false);
    stare[0].onPress();
    planet[0].onPress();
    dogs.onPress();
    assert.deepEqual(drops.splice(0), ['petshare_model_1', 'petplanet_model_1', 'dogs']);
  }
});

test('only the active card shows progress while all Drop buttons are locked', () => {
  const { render } = fixture();
  const themes = Object.values(groups).flat();
  for (const [title, activeTheme] of themes) {
    const cards = render({ activeTheme, busy: true, progressLabel: '42%' }).filter(b => b.accessibilityLabel);
    assert.ok(cards.every(b => b.disabled && b.accessibilityState.disabled));
    const pending = cards.filter(b => b.accessibilityState.busy);
    assert.deepEqual(pending.map(b => b.accessibilityLabel), ['使用' + title + '主题']);
    assert.equal(pending[0].text, '[loading]42%');
    if (activeTheme === 'dogs') assert.ok(pending[0].parent.parent.images.includes('462cf.png'));
    assert.ok(cards.every(b => b === pending[0] || !b.text.includes('[loading]')));
  }
});

test('All shows exactly thirteen live cards and no empty Party tab or unreleased placeholders', () => {
  const page = fixture();
  for (const preview of [false, true]) {
    const buttons = page.render({ preview });
    assert.deepEqual(buttons.filter(b => !b.accessibilityLabel).map(b => b.text), [
      '全部 All', '日常 Daily', '颜色 Color', '抽象 Abstract', '圣诞 Christmas', '宠物&儿童 Pets & Kids', '拍立得 Polaroid',
    ]);
    const cards = buttons.filter(b => b.accessibilityLabel);
    assert.equal(cards.length, 13);
    assert.deepEqual(cards.map(b => b.accessibilityLabel).sort(),
      Object.values(groups).flat().map(([title]) => '使用' + title + '主题').sort());
    assert.ok(cards.every(b => !b.disabled && b.text === 'Drop'));
    assert.doesNotMatch(page.pageText, /牛仔拼布|Denim Patchwork|好友聚会|Party with Friend|即将上线/);
  }
});
