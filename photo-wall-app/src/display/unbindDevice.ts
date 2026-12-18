import * as SecureStore from 'expo-secure-store';
import type { Binding, DeviceStatus } from './displayFlow';
import { api, headers, readDevice } from './displayApi';
import { removeBinding } from './displayStorage';
const receiptKey = (phone: string) => `echo.unbind.${phone === 'device-local' ? 'device-local' : phone.replace(/\D/g, '') || 'local'}`;
type Receipt = { deviceId: string; accountToken: string; apiBase?: string; bindingId: string; requestId: string; state?: 'pending' | 'confirmed' };
const options = { keychainAccessible: SecureStore.AFTER_FIRST_UNLOCK_THIS_DEVICE_ONLY };
async function loadReceipt(phone: string): Promise<Receipt | null> {
  const text = await SecureStore.getItemAsync(receiptKey(phone));
  return text ? JSON.parse(text) : null;
}
function sameAccount(receipt: Receipt, binding: Pick<Binding, 'accountToken' | 'apiBase'>) {
  return receipt.accountToken === binding.accountToken && (!receipt.apiBase || receipt.apiBase === binding.apiBase);
}
function devicesFrom(data: { devices?: DeviceStatus[] }): DeviceStatus[] {
  if (!Array.isArray(data?.devices) || data.devices.some(device => !device || typeof device.device_id !== 'string' || typeof device.claimed !== 'boolean')) {
    throw new Error('设备状态返回不完整，请重试');
  }
  return data.devices;
}
export async function hasPendingUnbind(phone: string, binding: Binding) {
  const receipt = await loadReceipt(phone);
  if (!receipt || !sameAccount(receipt, binding) || receipt.deviceId !== binding.deviceId) return false;
  // A new claim of the same device by the same account is a different binding.
  return !binding.bindingId || receipt.bindingId === binding.bindingId;
}

// Retain a confirmed tombstone until a DIFFERENT binding is seen. This prevents a
// late /devices response from reviving the just-deleted binding, including after restart.
export async function reconcileUnbind(phone: string, credential: Pick<Binding, 'accountToken' | 'apiBase'>, devices: DeviceStatus[]) {
  const receipt = await loadReceipt(phone);
  if (!receipt || !sameAccount(receipt, credential)) return devices;
  const device = devices.find(item => item.device_id === receipt.deviceId && item.claimed);
  if (device?.binding_id && device.binding_id !== receipt.bindingId) {
    await SecureStore.deleteItemAsync(receiptKey(phone));
    return devices;
  }
  if (!device && receipt.state !== 'confirmed') {
    await SecureStore.setItemAsync(receiptKey(phone), JSON.stringify({ ...receipt, state: 'confirmed' }), options);
  }
  return receipt.state === 'confirmed' ? devices.filter(item => item.device_id !== receipt.deviceId) : devices;
}

// Persist the exact binding and request before DELETE, so a timed-out request can be replayed safely.
export async function unbindDevice(phone: string, binding: Binding) {
  const key = receiptKey(phone);
  let receipt = await loadReceipt(phone);
  if (!receipt || receipt.deviceId !== binding.deviceId || !sameAccount(receipt, binding) || (binding.bindingId && receipt.bindingId !== binding.bindingId)) {
    const device = await readDevice(binding);
    if (!device.binding_id) throw new Error('服务未返回设备绑定凭据，请稍后重试');
    receipt = { deviceId: binding.deviceId, accountToken: binding.accountToken, apiBase: binding.apiBase, bindingId: device.binding_id, requestId: `app-${Date.now()}-${Math.random().toString(36).slice(2)}`, state: 'pending' };
    await SecureStore.setItemAsync(key, JSON.stringify(receipt), options);
  } else if (!binding.bindingId) {
    // Upgrade older app caches before retrying: the old receipt may already have
    // succeeded and a new claim may now exist. Never replay it as a new unbind.
    const data = await api(binding.apiBase, '/api/devices', { headers: headers(binding) });
    const device = devicesFrom(data).find(item => item.device_id === binding.deviceId && item.claimed);
    if (device?.binding_id && device.binding_id !== receipt.bindingId) return unbindDevice(phone, { ...binding, bindingId: device.binding_id });
  }
  const result = await api(binding.apiBase, `/api/devices/${encodeURIComponent(binding.deviceId)}`, {
    method: 'DELETE', headers: { ...headers(binding), 'X-Device-Binding': receipt.bindingId, 'X-Delete-Request-Id': receipt.requestId },
  });
  if (result?.device_id !== binding.deviceId || result.removed !== true) throw new Error('服务尚未确认解绑，请重试');
  // The server may replay a receipt from a previous binding. Read back the actual
  // membership before showing success; a new binding must remain visible for retry.
  const data = await api(binding.apiBase, '/api/devices', { headers: headers(binding) });
  const current = devicesFrom(data).find(item => item.device_id === binding.deviceId && item.claimed);
  if (current) {
    if (current.binding_id && current.binding_id !== receipt.bindingId) await SecureStore.deleteItemAsync(key);
    throw new Error('设备仍处于绑定状态，请重试解绑');
  }
  await SecureStore.setItemAsync(key, JSON.stringify({ ...receipt, state: 'confirmed' }), options);
  await removeBinding(phone);
}
