import { api } from './displayApi';
import type { Binding, DeviceStatus } from './displayFlow';
import { loadBinding, loadAccountCredential, saveBinding, removeBinding, applyAccountReset } from './displayStorage';
import { reconcileUnbind } from './unbindDevice';

// The phone is a local credential namespace, never proof of cloud account ownership.
export async function restoreCloudBinding(phone: string, preferredDeviceId?: string): Promise<Binding | null> {
  const cached = await loadBinding(phone);
  const credential = await loadAccountCredential(phone) || cached;
  if (!credential) return null;
  const data = await api(credential.apiBase, '/api/devices', { headers: { 'X-Account-Token': credential.accountToken } });
  if (!Array.isArray(data.devices) || data.devices.some((d: any) => !d || typeof d.device_id !== 'string' || typeof d.claimed !== 'boolean')) {
    throw new Error('设备状态返回不完整，请重试');
  }
  if (data.account_reset_epoch) await applyAccountReset(phone, data.account_reset_epoch);
  const devices = await reconcileUnbind(phone, credential, data.devices.filter((d: DeviceStatus) => d.claimed));
  // During guest adoption, absence of the requested device means the transfer
  // is not confirmed. Do not silently install a different device or clear cache.
  if (preferredDeviceId && !devices.some(d => d.device_id === preferredDeviceId)) {
    throw new Error('云端尚未确认原设备归属，请稍后重试关联');
  }
  const device = devices.find(d => d.device_id === (preferredDeviceId || cached?.deviceId)) || devices[0];
  if (!device) { await removeBinding(phone); return null; }
  const binding = { deviceId: device.device_id, ...(device.binding_id ? { bindingId: device.binding_id } : {}), name: device.name || 'EchO 1.0', accountToken: credential.accountToken, apiBase: credential.apiBase };
  await saveBinding(phone, binding);
  return binding;
}
