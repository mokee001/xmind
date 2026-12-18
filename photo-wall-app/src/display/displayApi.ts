import type { Binding, DeviceStatus } from './displayFlow';
import { validateClaim } from './displayFlow';
import { provisionApiBase } from '../device/provisioningSession';
export async function api(base: string, path: string, options: RequestInit = {}, timeout = 15000): Promise<any> {
  const controller = new AbortController();
  const abort = () => controller.abort();
  options.signal?.addEventListener('abort', abort);
  if (options.signal?.aborted) controller.abort();
  const timer = setTimeout(abort, timeout);
  try {
    const response = await fetch(`${base.replace(/\/+$/, '')}${path}`, { ...options, signal: controller.signal });
    const raw = await response.text(); let data;
    try { data = raw ? JSON.parse(raw) : {}; } catch { throw new Error(`服务返回异常（${response.status}）`); }
    if (!response.ok) throw Object.assign(new Error(data.error || (typeof data.detail === 'string' ? data.detail : '') || `请求失败（${response.status}）`), { status: response.status, code: data.code });
    return data;
  } catch (error) { if (controller.signal.aborted && !options.signal?.aborted) throw new Error('请求超时，请检查网络后重试'); throw error; }
  finally { clearTimeout(timer); options.signal?.removeEventListener('abort', abort); }
}
export const headers = (binding: Pick<Binding, 'accountToken'>) => ({ 'X-Account-Token': binding.accountToken });
export async function claimDevice(deviceId: string, setupToken: string, signal: AbortSignal, accountToken?: string): Promise<Binding> {
  if (!setupToken) throw new Error('缺少设备绑定凭据，请重新配对并确认设备按键');
  // Wi-Fi may connect a moment before the device finishes registering with the service.
  for (let attempt = 0; ; attempt++) {
    try {
      const data = await api(provisionApiBase, '/api/devices/auto-claim', { method: 'POST', headers: { 'Content-Type': 'application/json', ...(accountToken ? { 'X-Account-Token': accountToken } : {}) }, body: JSON.stringify({ device_id: deviceId, setup_token: setupToken, name: 'EchO 1.0' }), signal });
      return validateClaim(data, deviceId, provisionApiBase);
    } catch (error: any) {
      if (signal.aborted || attempt >= 5 || ![404, 409].includes(error.status)) throw error;
      await new Promise(resolve => setTimeout(resolve, 2000));
    }
  }
}
export async function readDevice(binding: Binding, signal?: AbortSignal): Promise<DeviceStatus> {
  const data = await api(binding.apiBase, '/api/devices', { headers: headers(binding), signal });
  if (!Array.isArray(data.devices) || data.devices.some((item: any) => !item || typeof item.device_id !== 'string' || typeof item.claimed !== 'boolean')) throw new Error('设备状态返回不完整');
  const device = data.devices.find((d: DeviceStatus) => d.device_id === binding.deviceId);
  if (!device || device.claimed === false) throw Object.assign(new Error('设备绑定已失效，请重新绑定'), { code: 'binding_not_found' });
  if (device.claimed !== true) throw new Error('设备状态返回不完整');
  return device;
}
// Only an authenticated, valid membership response can authorize a new claim.
// Offline, 401/403, malformed responses and service failures are not proof of unbinding.
export async function reuseOrClaimDevice(previous: Binding | null | undefined, deviceId: string, setupToken: string, signal: AbortSignal, accountToken?: string): Promise<Binding> {
  if (previous?.deviceId === deviceId && previous.accountToken === accountToken) {
    try {
      const device = await readDevice(previous, signal);
      return { ...previous, bindingId: device.binding_id };
    } catch (error: any) {
      if (signal.aborted || error?.code !== 'binding_not_found') throw error;
    }
  }
  return claimDevice(deviceId, setupToken, signal, accountToken);
}
export function imageUrl(binding: Binding, path: string): string {
  const url = new URL(path, binding.apiBase);
  if (url.origin !== new URL(binding.apiBase).origin || !url.pathname.startsWith('/output/')) throw new Error('画面地址无效');
  return url.toString();
}
