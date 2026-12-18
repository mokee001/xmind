// Owns a link-only GATT connection. It never authorizes, scans Wi-Fi or provisions.
// Clearing the target drains the previous worker before another radio owner may connect.
export class KnownDeviceReconnect {
  constructor({ manager, serviceUUID, readInfo, load, save, log = () => {} }) {
    Object.assign(this, { manager, serviceUUID, readInfo, load, save, log });
    this.generation = 0;
    this.worker = Promise.resolve();
    this.cancel = () => {};
    this.queue = Promise.resolve();
  }

  setDevice(deviceId) {
    const generation = ++this.generation;
    this.cancel();
    this.queue = this.queue.then(async () => {
      await this.worker;
      if (generation !== this.generation || !deviceId) return;
      this.worker = this.run(deviceId, generation).catch(error => this.log('reconnect_failed', { message: String(error?.message || '') }));
    });
    return this.queue;
  }

  async wait(ms, current) {
    if (!current()) return;
    await new Promise(resolve => {
      const timer = setTimeout(resolve, ms);
      this.cancel = () => { clearTimeout(timer); resolve(); };
      if (!current()) this.cancel();
    });
  }

  async waitForRadio(manager, current) {
    if (!current() || await manager.state() === 'PoweredOn') return;
    await new Promise(resolve => {
      let subscription, finished = false;
      const finish = () => { finished = true; subscription?.remove(); resolve(); };
      this.cancel = finish;
      subscription = manager.onStateChange(state => {
        if (state === 'PoweredOn' || !current()) finish();
      }, true);
      if (finished || !current()) { subscription.remove(); finish(); }
    });
  }

  async findTransport(deviceId, current) {
    const saved = await this.load(deviceId);
    if (!current()) return;
    // Only a UUID saved after this phone's physical confirmation may reconnect.
    // A cloud binding or matching advertised name alone is not pairing history.
    return saved || undefined;
  }

  async run(deviceId, generation) {
    const current = () => generation === this.generation;
    let failures = 0;
    while (current()) {
      let transportId, subscription, manager;
      try {
        transportId = await this.findTransport(deviceId, current);
        // New phones use explicit pairing; don't even start CoreBluetooth here.
        if (!current() || !transportId) break;
        manager = this.manager();
        await this.waitForRadio(manager, current);
        if (!current()) break;
        let disconnected;
        const lost = new Promise(resolve => { disconnected = resolve; });
        // iOS pending connects have no timeout: CoreBluetooth can reconnect when
        // the peripheral powers on, also during its permitted background time.
        this.cancel = () => {
          disconnected();
          void manager.cancelDeviceConnection(transportId).catch(() => {});
        };
        const restored = await manager.connectedDevices([this.serviceUUID]);
        if (!current()) continue;
        const device = restored.find(item => item.id === transportId)
          || await manager.connectToDevice(transportId, { autoConnect: true, requestMTU: 185 });
        if (!current()) continue;
        subscription = device.onDisconnected(() => disconnected());
        const ready = await device.discoverAllServicesAndCharacteristics();
        if (!current()) continue;
        const info = await this.readInfo(ready);
        if (!current()) continue;
        if (info.deviceId !== deviceId) {
          // Never trust a name suffix or a cached transport UUID as identity.
          await this.save(deviceId, null);
          throw new Error('device_identity_mismatch');
        }
        if (info.supportsLinkReconnect !== true) throw new Error('firmware_reconnect_unsupported');
        await this.save(deviceId, transportId);
        if (!current()) continue;
        failures = 0;
        this.log('known_device_linked', { deviceId });
        await lost;
      } catch (error) {
        if (current()) this.log('known_device_retry', { deviceId, reason: String(error?.message || '') });
      } finally {
        subscription?.remove();
        if (transportId && manager) {
          try { await manager.cancelDeviceConnection(transportId); } catch {}
        }
        this.cancel = () => {};
      }
      if (current()) await this.wait(Math.min(30000, 1500 * 2 ** Math.min(failures++, 4)), current);
    }
  }
}
