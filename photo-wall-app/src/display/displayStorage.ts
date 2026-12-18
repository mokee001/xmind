import * as SecureStore from 'expo-secure-store';
import * as FileSystem from 'expo-file-system/legacy';
import { cancelFirstDisplayPreparation } from './firstDisplayPreparation';
import type { Binding, DisplayLedger } from './displayFlow';
const key = (phone: string) => `echo.binding.${phone === 'device-local' ? 'device-local' : phone.replace(/[^0-9]/g, '') || 'local'}`;
export async function loadBinding(phone: string): Promise<Binding | null> {
  const text = await SecureStore.getItemAsync(key(phone));
  if (!text) return null;
  const value = JSON.parse(text);
  if (!value.deviceId || !value.accountToken || !value.apiBase) throw new Error('设备绑定信息损坏，请重新绑定');
  return value;
}
export type AccountCredential = Pick<Binding, 'accountToken' | 'apiBase'>;
let sourceClient: Promise<string> | undefined;
export function albumSourceClientId(): Promise<string> {
  if (!sourceClient) sourceClient = (async () => {
    const key = 'echo.album-source-install-v1';
    const saved = await SecureStore.getItemAsync(key);
    if (saved) return saved;
    const value = `photos-${Date.now()}-${Math.random().toString(36).slice(2)}-${Math.random().toString(36).slice(2)}`;
    await SecureStore.setItemAsync(key, value, { keychainAccessible: SecureStore.AFTER_FIRST_UNLOCK_THIS_DEVICE_ONLY });
    return value;
  })().catch(error => { sourceClient = undefined; throw error; });
  return sourceClient;
}
export async function loadAccountCredential(phone: string): Promise<AccountCredential | null> {
  const raw = await SecureStore.getItemAsync(`${key(phone)}.account`);
  if (!raw) return null;
  const value = JSON.parse(raw);
  if (!value.accountToken || !value.apiBase) throw new Error('账号凭据读取失败');
  return value;
}
export async function saveAccountCredential(phone: string, credential: AccountCredential): Promise<void> {
  await SecureStore.setItemAsync(`${key(phone)}.account`, JSON.stringify(credential), { keychainAccessible: SecureStore.AFTER_FIRST_UNLOCK_THIS_DEVICE_ONLY });
}
export async function saveBinding(phone: string, binding: Binding): Promise<void> {
  // Keep the credential independent of the selected device, including across logout/unbind.
  await saveAccountCredential(phone, { accountToken: binding.accountToken, apiBase: binding.apiBase });
  await SecureStore.setItemAsync(key(phone), JSON.stringify(binding), { keychainAccessible: SecureStore.AFTER_FIRST_UNLOCK_THIS_DEVICE_ONLY });
}
// Credential namespaces keep a newly claimed owner from inheriting another binding's local history.
export async function ledgerDirectory(phone: string, binding: Binding) {
  const slot = `${key(phone)}.${binding.deviceId.replace(/[^a-zA-Z0-9_-]/g, '_')}`;
  let saved = await SecureStore.getItemAsync(slot);
  let entry = saved ? JSON.parse(saved) : null;
  const resetEpoch = await SecureStore.getItemAsync(`${key(phone)}.resetEpoch`);
  if (!entry || entry.token !== binding.accountToken || (entry.resetEpoch || null) !== resetEpoch) {
    entry = { token: binding.accountToken, resetEpoch, directory: `echo-display-${Date.now()}-${Math.random().toString(36).slice(2)}` };
    await SecureStore.setItemAsync(slot, JSON.stringify(entry), { keychainAccessible: SecureStore.AFTER_FIRST_UNLOCK_THIS_DEVICE_ONLY });
  }
  await SecureStore.setItemAsync(slot, JSON.stringify(entry), { keychainAccessible: SecureStore.AFTER_FIRST_UNLOCK_THIS_DEVICE_ONLY });
  const directory = `${FileSystem.documentDirectory}${entry.directory}/`;
  await FileSystem.makeDirectoryAsync(directory, { intermediates: true });
  return directory;
}
export async function loadLedger(directory: string): Promise<DisplayLedger> {
  const path = `${directory}history.json`;
  if (!(await FileSystem.getInfoAsync(path)).exists) return { records: [] };
  const data = JSON.parse(await FileSystem.readAsStringAsync(path));
  if (!Array.isArray(data.records)) throw new Error('投屏记录读取失败');
  return data;
}
export const saveLedger = (directory: string, ledger: DisplayLedger) => FileSystem.writeAsStringAsync(`${directory}history.json`, JSON.stringify(ledger));
export async function cachePreview(directory: string, uri: string, token: string, signal?: AbortSignal) {
  if (signal?.aborted) throw new Error('画面保存已暂停，请重试');
  const path = `${directory}${Date.now()}-${Math.random().toString(36).slice(2)}.png`;
  const download = FileSystem.createDownloadResumable(uri, path, { headers: { 'X-Account-Token': token } });
  let interrupt!: (error: Error) => void;
  const interrupted = new Promise<never>((_, reject) => { interrupt = reject; });
  const abort = () => {
    interrupt(new Error('画面保存超时或已暂停，请检查网络后重试'));
    void download.cancelAsync().then(() => FileSystem.deleteAsync(path, { idempotent: true })).catch(() => {});
  };
  const timeout = setTimeout(abort, 120000);
  signal?.addEventListener('abort', abort, { once: true });
  try {
    const result = await Promise.race([download.downloadAsync(), interrupted]);
    const info = await FileSystem.getInfoAsync(path);
    if (signal?.aborted || result?.status !== 200 || !info.exists || !info.size) throw new Error('投屏图片保存失败，请重试');
    return path;
  } catch (error) {
    await FileSystem.deleteAsync(path, { idempotent: true }).catch(() => {});
    throw error;
  } finally { clearTimeout(timeout); signal?.removeEventListener('abort', abort); }
}

export const removeBinding = (phone: string) => SecureStore.deleteItemAsync(key(phone));

// Reuse the authenticated devices response to invalidate only this account's local
// display state after an explicit server-side test reset. Logout alone never resets it.
export async function applyAccountReset(phone: string, epoch: unknown) {
  if (typeof epoch !== 'string' || !/^[a-zA-Z0-9_-]{16,80}$/.test(epoch)) return;
  const marker = `${key(phone)}.resetEpoch`;
  if (await SecureStore.getItemAsync(marker) === epoch) return;
  cancelFirstDisplayPreparation(phone);
  await FileSystem.deleteAsync(`${FileSystem.cacheDirectory}first-display-${encodeURIComponent(phone)}/`, { idempotent: true });
  await SecureStore.deleteItemAsync(`echo.photo-preferences.${phone === 'device-local' ? 'device-local' : phone.replace(/\D/g, '') || 'local'}`);
  await SecureStore.setItemAsync(marker, epoch, { keychainAccessible: SecureStore.AFTER_FIRST_UNLOCK_THIS_DEVICE_ONLY });
}

export const removeAccountCredential = (phone: string) => SecureStore.deleteItemAsync(`${key(phone)}.account`);

// Album progress belongs to an account, never to the selected hardware device.
export async function albumDirectory(phone: string) {
  const slot = `${key(phone)}.albumDirectory`;
  const resetEpoch = await SecureStore.getItemAsync(`${key(phone)}.resetEpoch`);
  const raw = await SecureStore.getItemAsync(slot);
  let entry = raw ? JSON.parse(raw) : null;
  if (!entry || entry.resetEpoch !== resetEpoch) {
    entry = { resetEpoch, directory: `echo-album-${Date.now()}-${Math.random().toString(36).slice(2)}` };
    await SecureStore.setItemAsync(slot, JSON.stringify(entry), { keychainAccessible: SecureStore.AFTER_FIRST_UNLOCK_THIS_DEVICE_ONLY });
  }
  const directory = `${FileSystem.documentDirectory}${entry.directory}/`;
  await FileSystem.makeDirectoryAsync(directory, { intermediates: true });
  return directory;
}

export async function albumCredentialMarker(phone: string, account: AccountCredential) {
  const slot = `${key(phone)}.albumCredential`;
  const raw = await SecureStore.getItemAsync(slot);
  const saved = raw ? JSON.parse(raw) : null;
  if (saved?.token === account.accountToken && saved?.apiBase === account.apiBase) return saved.marker as string;
  const marker = `${Date.now()}-${Math.random().toString(36).slice(2)}`;
  await SecureStore.setItemAsync(slot, JSON.stringify({ token: account.accountToken, apiBase: account.apiBase, marker }), { keychainAccessible: SecureStore.AFTER_FIRST_UNLOCK_THIS_DEVICE_ONLY });
  return marker;
}
