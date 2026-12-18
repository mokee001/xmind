import { normalizeToastMessage } from '../feedback/toastMessage';
import type { FoundDevice, WifiNetwork, ProvisionStatus } from './bleProvisioning';

export type DeviceStage = 'scanning' | 'device' | 'pairing' | 'network' | 'connecting' | 'binding' | 'photos' | 'done';
export type DeviceState = { stage: DeviceStage; devices: FoundDevice[]; selected: FoundDevice | null; networks: WifiNetwork[]; scanningWifi: boolean; message: string; status?: string; error: string };
export interface Transport {
  getConfirmedDevice?(deviceId: string): Promise<FoundDevice | undefined>;
  getSystemConnectedDevices?(): Promise<FoundDevice[]>;
  startDeviceDiscovery(callback: (device: FoundDevice) => void, options: { includeCached: boolean; signal: AbortSignal }): Promise<unknown>;
  stopDeviceDiscovery(): Promise<void>;
  connectProvisioningDevice(id: string, expectedDeviceId?: string): Promise<FoundDevice>;
  scanWifiNetworks(): Promise<WifiNetwork[]>;
  provisionWifi(options: { ssid: string; password: string; apiBase: string }): Promise<void>;
  subscribeProvisionStatus(callback: (status: ProvisionStatus) => void): () => void;
  cancelProvisioning(): Promise<void>;
  disconnectProvisioning(): Promise<void>;
}
// Same service default as upstream deviceApi.js. This does not claim/bind a device account.
export const provisionApiBase = process.env.EXPO_PUBLIC_API_BASE || 'https://api.mokeedesign.cn';

export class ProvisioningSession {
  state: DeviceState = { stage: 'scanning', devices: [], selected: null, networks: [], scanningWifi: false, message: '', error: '' };
  private generation = 0;
  private abort?: AbortController;
  private unsubscribe?: () => void;
  private timer?: ReturnType<typeof setTimeout>;
  private pending: Promise<unknown> = Promise.resolve();
  private cleanup: Promise<unknown> = Promise.resolve();
  private disposed = false;
  private completed = false;
  private expectedDeviceId?: string;
  private networkChange = false;
  private bindingAbort?: AbortController;
  constructor(private transport: Transport, private changed: (state: DeviceState) => void, private onError: (message: string) => void, private bindDevice?: (device: FoundDevice, signal: AbortSignal) => Promise<void>, private networkConnected?: (deviceId: string) => void) {}
  private update(patch: Partial<DeviceState>) { if (this.disposed) return; this.state = { ...this.state, ...patch }; this.changed(this.state); }
  private clearTimer() { if (this.timer) clearTimeout(this.timer); this.timer = undefined; }
  private fail(error: unknown) {
    const message = normalizeToastMessage(error || '连接失败，请重试');
    this.update({ error: message, message: '', scanningWifi: false }); this.onError(message);
  }
  async cancel() {
    ++this.generation; this.bindingAbort?.abort(); this.clearTimer(); this.abort?.abort(); this.unsubscribe?.(); this.unsubscribe = undefined;
    const previous = this.pending;
    const release = this.completed ? () => this.transport.disconnectProvisioning() : () => this.transport.cancelProvisioning();
    this.cleanup = this.cleanup.then(async () => {
      await this.transport.stopDeviceDiscovery().catch(() => {});
      await release().catch(() => {});
      await previous.catch(() => {});
      // A connection can finish after cancellation; release it before allowing another search.
      await release().catch(() => {});
    });
    await this.cleanup;
  }
  async start(expectedDeviceId?: string | null, networkOnly = false) {
    if (expectedDeviceId !== undefined) { this.expectedDeviceId = expectedDeviceId || undefined; this.networkChange = networkOnly; }
    const updatingNetwork = this.networkChange;
    this.disposed = false;
    const cleanup = this.cancel();
    const generation = this.generation;
    this.update({ stage: networkOnly ? 'network' : 'scanning', devices: [], selected: null, networks: [], scanningWifi: networkOnly, message: '', status: '', error: '' });
    await cleanup;
    if (generation !== this.generation || this.disposed) return;
    this.completed = false;
    this.abort = new AbortController();
    this.unsubscribe = this.transport.subscribeProvisionStatus(status => {
      if (generation !== this.generation || this.disposed) return;
      if (status.status === 'connected' && this.state.stage === 'connecting') {
        if (!status.deviceId || status.deviceId !== this.state.selected?.deviceId) {
          this.update({ stage: 'device' }); this.fail(new Error('设备身份不匹配，请重新连接')); void this.cancel(); return;
        }
        this.completed = true;
        this.clearTimer();
        if (updatingNetwork && this.expectedDeviceId) {
          this.update({ stage: 'done', message: '', error: '' }); void this.cancel();
          this.networkConnected?.(status.deviceId);
        }
        else if (this.bindDevice) void this.bind();
        else { this.update({ stage: 'photos', message: '', error: '' }); void this.cancel(); }
      } else if (['error', 'wrong_password', 'network_not_found', 'timeout', 'cloud_unreachable'].includes(status.status)) {
        // A delayed BLE failure must not overwrite a confirmed cloud connection.
        if (this.completed || ['binding', 'photos', 'done'].includes(this.state.stage)) return;
        this.clearTimer();
        this.update({ stage: this.state.stage === 'connecting' ? 'network' : this.state.stage });
        this.fail(new Error(status.status === 'cloud_unreachable'
          ? 'Wi-Fi 已连接，但设备未能连接云端服务，请检查服务状态和网络后重试'
          : status.status === 'wrong_password' ? 'Wi-Fi 密码错误，请重新输入'
          : status.status === 'network_not_found' ? '未找到所选 Wi-Fi，请确认网络已开启后重试'
          : status.status === 'timeout' ? '设备联网超时，请检查网络后重试'
          : status.message || '设备连接失败，请重试'));
      } else { this.update({ message: status.message, status: status.status }); }
    });
    if (networkOnly && this.expectedDeviceId) {
      try {
        this.pending = this.transport.getConfirmedDevice?.(this.expectedDeviceId) ?? Promise.resolve(undefined);
        const paired = await this.pending as FoundDevice | undefined;
        if (generation !== this.generation || this.disposed) return;
        if (paired) {
          this.update({ devices: [paired], selected: paired });
          await this.openNetwork(paired, generation, true); return;
        }
      } catch { if (generation !== this.generation || this.disposed) return; }
      // Another phone has no local pairing proof; use the secure pairing flow.
      this.update({ stage: 'scanning', scanningWifi: false });
    }
    if (this.transport.getSystemConnectedDevices) {
      try {
        this.pending = this.transport.getSystemConnectedDevices();
        const connected = await this.pending as FoundDevice[];
        if (generation !== this.generation || this.disposed) return;
        if (connected.length) {
          this.update({ devices: connected, selected: connected[0], stage: 'device' });
          // With several connected frames, the user must choose the intended one.
          if (connected.length === 1) { await this.pair(); return; }
        }
      } catch { if (generation !== this.generation || this.disposed) return; }
    }
    this.pending = this.transport.startDeviceDiscovery(device => {
      if (generation !== this.generation || this.abort?.signal.aborted || !['scanning', 'device'].includes(this.state.stage)) return;
      // Keep pages stable when repeat advertisements update signal strength.
      const devices = [...this.state.devices];
      const index = devices.findIndex(item => item.deviceId === device.deviceId);
      if (index < 0) devices.push(device); else devices[index] = device;
      this.update({ devices, selected: this.state.selected?.deviceId === device.deviceId ? device : this.state.selected ?? device, stage: 'device', error: '' });
    }, { includeCached: false, signal: this.abort.signal });
    try {
      await this.pending;
      if (generation !== this.generation) return;
      this.timer = setTimeout(() => {
        if (generation !== this.generation || this.disposed || !['scanning', 'device'].includes(this.state.stage)) return;
        this.abort?.abort();
        void this.transport.stopDeviceDiscovery().catch(() => {});
        if (!this.state.devices.length && !this.state.error) this.update({ error: '未发现设备，请确认设备已开机，并将手机靠近' });
      }, 20000);
    } catch (error) { if (generation === this.generation) this.fail(error); }
  }
  async startNetwork(deviceId: string) { return this.start(deviceId, true); }
  async bind() {
    const selected = this.state.selected;
    if (!selected || !this.bindDevice) return;
    const generation = this.generation;
    this.bindingAbort?.abort(); this.bindingAbort = new AbortController();
    this.update({ stage: 'binding', message: '正在绑定设备…', error: '' });
    try {
      await this.bindDevice(selected, this.bindingAbort.signal);
      if (generation !== this.generation || this.disposed) return;
      this.update({ stage: 'photos', message: '', error: '' }); void this.cancel();
    } catch (error) { if (generation === this.generation && !this.disposed) this.fail(error); }
  }
  select(device: FoundDevice) { if (this.state.stage === 'device') this.update({ selected: device }); }
  async pair() {
    if (!this.state.selected || this.state.stage !== 'device') return;
    return this.openNetwork(this.state.selected, this.generation);
  }
  private async openNetwork(selected: FoundDevice, generation: number, networkOnly = false) {
    this.clearTimer(); this.abort?.abort();
    this.update({ stage: networkOnly ? 'network' : 'pairing', scanningWifi: networkOnly, error: '', status: '', message: '正在连接设备…' });
    this.pending = this.transport.connectProvisioningDevice(selected.deviceId, this.expectedDeviceId);
    try {
      const connected = await this.pending as FoundDevice;
      if (generation !== this.generation) return;
      if (this.expectedDeviceId && connected.deviceId !== this.expectedDeviceId) throw new Error('这不是当前绑定的设备，请选择原设备');
      this.update({ selected: connected, stage: 'network', scanningWifi: false, message: '' });
      await this.scan();
    } catch (error) { if (generation === this.generation) { this.update({ stage: 'device', scanningWifi: false }); this.fail(error); } }
  }
  async scan() {
    if (this.state.stage !== 'network' || this.state.scanningWifi) return;
    const generation = this.generation;
    this.update({ scanningWifi: true, networks: [], error: '', message: '正在扫描附近 Wi-Fi…' });
    this.pending = this.transport.scanWifiNetworks();
    try {
      const networks = await this.pending as WifiNetwork[];
      if (generation !== this.generation) return;
      this.update({ networks, scanningWifi: false, message: '' });
      if (!networks.length) this.onError('未发现可用 Wi-Fi，请重新扫描');
    } catch (error) { if (generation === this.generation) this.fail(error); }
  }
  async connect(network: WifiNetwork, password: string) {
    if (this.state.stage !== 'network' || this.state.scanningWifi) return;
    const generation = this.generation;
    this.update({ stage: 'connecting', error: '', status: 'connecting', message: `正在连接 ${network.ssid}…` });
    this.timer = setTimeout(() => {
      if (generation !== this.generation) return;
      this.update({ stage: 'device' }); this.fail(new Error('未收到设备连接成功确认，请检查设备网络及云端服务后重试'));
      void this.cancel();
    }, 90000);
    this.pending = this.transport.provisionWifi({ ssid: network.ssid, password, apiBase: provisionApiBase });
    try { await this.pending; /* Sending credentials is not proof of connection. Wait for the device event. */ }
    catch (error) { if (generation === this.generation) { this.clearTimer(); this.update({ stage: 'network' }); this.fail(error); } }
  }
  move(stage: 'photos' | 'done') { this.update({ stage, error: '', message: '' }); void this.cancel(); }
  dispose() { this.disposed = true; void this.cancel(); }
}
