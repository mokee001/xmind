const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs'), vm = require('node:vm'), ts = require('typescript');

function harness() {
  const store = new Map(), requests = [];
  let membership = { device_id: 'E590', claimed: true, binding_id: 'first' };
  let cached = { deviceId: 'E590', bindingId: 'first', name: 'EchO', apiBase: 'https://test.invalid', accountToken: 'test-only' };
  const credential = { ...cached };
  let responseLost = false, replayOnly = false, readbackOffline = false;
  const storage = { loadBinding: async () => cached, loadAccountCredential: async () => credential,
    saveBinding: async (_, value) => { cached = value; }, removeBinding: async () => { cached = null; } };
  const secure = { getItemAsync: async key => store.get(key), setItemAsync: async (key, value) => store.set(key, value), deleteItemAsync: async key => store.delete(key) };
  const api = {
    headers: binding => ({ 'X-Account-Token': binding.accountToken }),
    readDevice: async () => membership,
    api: async (_, path, options) => {
      if (options.method !== 'DELETE') {
        if (readbackOffline) throw Error('offline');
        return { devices: membership ? [membership] : [] };
      }
      requests.push(options.headers);
      if (!replayOnly) {
        if (membership && membership.binding_id !== options.headers['X-Device-Binding']) throw Error('binding changed');
        membership = null;
      }
      if (responseLost) { responseLost = false; throw Error('timeout'); }
      return { device_id: 'E590', removed: true };
    },
  };
  const modules = {};
  function load(file) {
    const exports = {};
    vm.runInNewContext(ts.transpileModule(fs.readFileSync(`src/display/${file}.ts`, 'utf8'), { compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 } }).outputText, {
      exports, require: name => ({ 'expo-secure-store': secure, './displayStorage': storage, './displayApi': api, './unbindDevice': modules.unbindDevice }[name]), Date, Math, JSON, Error,
    });
    return exports;
  }
  modules.unbindDevice = load('unbindDevice');
  const restore = load('restoreBinding').restoreCloudBinding;
  return { ...modules.unbindDevice, restore, requests, credential,
    get cached() { return cached; }, get membership() { return membership; },
    receipt() { return JSON.parse(store.get('echo.unbind.1') || 'null'); },
    newClaim(id) { membership = { device_id: 'E590', claimed: true, binding_id: id }; return { ...credential, bindingId: id }; },
    legacy() { cached = { ...credential }; delete cached.bindingId; },
    seedReceipt(receipt) { store.set('echo.unbind.1', JSON.stringify(receipt)); },
    setMembership(value) { membership = value; },
    loseDeleteResponse() { responseLost = true; },
    replayOldSuccess() { replayOnly = true; },
    failReadback(value) { readbackOffline = value; },
  };
}

test('rebind then unbind targets the new binding, not the previous successful receipt', async () => {
  const h = harness();
  await h.unbindDevice('1', h.cached);
  assert.equal(h.cached, null);
  assert.equal(h.receipt().state, 'confirmed');
  const next = h.newClaim('second');
  assert.equal(await h.hasPendingUnbind('1', next), false);
  const restored = await h.restore('1');
  assert.equal(restored.bindingId, 'second');
  assert.equal(h.receipt(), null);
  await h.unbindDevice('1', restored);
  assert.equal(h.requests[1]['X-Device-Binding'], 'second');
  assert.notEqual(h.requests[0]['X-Delete-Request-Id'], h.requests[1]['X-Delete-Request-Id']);
  assert.equal(h.membership, null);
  assert.equal(h.cached, null);
});

test('lost DELETE response keeps local binding and retries the same idempotency receipt', async () => {
  const h = harness(), original = h.cached;
  h.loseDeleteResponse();
  await assert.rejects(h.unbindDevice('1', original), /timeout/);
  assert.equal(h.cached, original);
  assert.equal(await h.hasPendingUnbind('1', original), true);
  await h.unbindDevice('1', original);
  assert.deepEqual(h.requests[0], h.requests[1]);
  assert.equal(h.cached, null);
});

test('confirmed unbind survives restart and ignores a late response for the old binding', async () => {
  const h = harness(), original = h.membership;
  await h.unbindDevice('1', h.cached);
  h.setMembership(original);
  assert.equal(await h.restore('1'), null);
  assert.equal(h.cached, null);
});

test('legacy receipt is retired when cloud reports a new binding for the same account/device', async () => {
  const h = harness();
  h.seedReceipt({ deviceId: 'E590', accountToken: 'test-only', bindingId: 'old', requestId: 'old-request' });
  h.legacy();
  await h.unbindDevice('1', h.cached);
  assert.equal(h.requests[0]['X-Device-Binding'], 'first');
  assert.notEqual(h.requests[0]['X-Delete-Request-Id'], 'old-request');
  assert.equal(h.cached, null);
});

test('replayed success cannot report unbound while current cloud membership still exists', async () => {
  const h = harness(), original = h.cached;
  h.replayOldSuccess();
  await assert.rejects(h.unbindDevice('1', original), /仍处于绑定状态/);
  assert.equal(h.cached, original);
  assert.equal(h.receipt().state, 'pending');
});

test('readback failure remains retryable, never clears the local device prematurely', async () => {
  const h = harness(), original = h.cached;
  h.failReadback(true);
  await assert.rejects(h.unbindDevice('1', original), /offline/);
  assert.equal(h.cached, original);
  h.failReadback(false);
  await h.unbindDevice('1', original);
  assert.deepEqual(h.requests[0], h.requests[1]);
  assert.equal(h.cached, null);
});

test('pending receipt only blocks the same binding and same account/environment', async () => {
  const h = harness(), original = h.cached;
  h.replayOldSuccess();
  await assert.rejects(h.unbindDevice('1', original));
  assert.equal(await h.hasPendingUnbind('1', original), true);
  for (const binding of [{ ...original, bindingId: 'new' }, { ...original, accountToken: 'another' }, { ...original, apiBase: 'https://other.invalid' }]) {
    assert.equal(await h.hasPendingUnbind('1', binding), false);
  }
});

test('malformed membership readback cannot be mistaken for successful unbinding', async () => {
  const h = harness(), original = h.cached;
  h.setMembership({ device_id: 'E590', binding_id: 'first' });
  h.replayOldSuccess();
  await assert.rejects(h.unbindDevice('1', original), /返回不完整/);
  assert.equal(h.cached, original);
});
