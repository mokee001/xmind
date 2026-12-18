import { albumTransfers } from '../../modules/local-photo-curation';
import { Platform } from 'react-native';
import * as SecureStore from 'expo-secure-store';
import { isValidPhone } from './phoneNumber';
import type { LoginSession } from './authTypes';
import { provisionApiBase } from '../device/provisioningSession';

const KEY = 'echo.login-session.v2';
const DEVICE_SESSION = 'echo.device-session.v1';
export const DEVICE_LOCAL = 'device-local';
export async function beginDeviceSession(): Promise<string> {
  if (Platform.OS === 'web') window.localStorage.setItem(DEVICE_SESSION, 'active');
  else await SecureStore.setItemAsync(DEVICE_SESSION, 'active', { keychainAccessible: SecureStore.AFTER_FIRST_UNLOCK_THIS_DEVICE_ONLY });
  return DEVICE_LOCAL;
}
export async function loadLoginSession(): Promise<LoginSession | null> {
  const raw = Platform.OS === 'web' ? window.localStorage.getItem(KEY) : await SecureStore.getItemAsync(KEY);
  if (!raw) return null;
  try {
    const value = JSON.parse(raw);
    return valid(value) && value.apiBase === provisionApiBase && value.expiresAt > Date.now() ? value : null;
  } catch { return null; }
}
function valid(value: any): value is LoginSession {
  return value?.version === 2 && typeof value.phone === 'string' && isValidPhone(value.phone) &&
    typeof value.userId === 'string' && !!value.userId && typeof value.accessToken === 'string' && value.accessToken.length >= 32 &&
    typeof value.accountToken === 'string' && value.accountToken.length >= 24 &&
    typeof value.apiBase === 'string' && value.apiBase.startsWith('https://') && Number.isFinite(value.expiresAt);
}
// The old v1 record was only a local demo phone number and is never authentication.
export async function restoreLogin(): Promise<string | null> {
  const verified = await loadLoginSession();
  // Legacy device-local markers are data migration state, never authentication.
  return verified?.phone ?? null;
}
export async function rememberLogin(session: LoginSession): Promise<void> {
  if (!valid(session) || session.expiresAt <= Date.now()) throw new Error('登录状态无效，请重新获取验证码');
  try {
    const previous = await loadLoginSession();
    if (previous && (previous.accountToken !== session.accountToken || previous.phone !== session.phone))
      await albumTransfers?.cancel().catch(() => {});
    const raw = JSON.stringify(session);
    if (Platform.OS === 'web') window.localStorage.setItem(KEY, raw);
    else await SecureStore.setItemAsync(KEY, raw, { keychainAccessible: SecureStore.AFTER_FIRST_UNLOCK_THIS_DEVICE_ONLY });
  } catch { throw new Error('登录状态保存失败，请重新获取验证码后重试'); }
}
export async function clearLogin(): Promise<void> {
  await albumTransfers?.cancel().catch(() => {});
  if (Platform.OS === 'web') window.localStorage.removeItem(DEVICE_SESSION);
  else await SecureStore.deleteItemAsync(DEVICE_SESSION);
  if (Platform.OS === 'web') window.localStorage.removeItem(KEY);
  else await SecureStore.deleteItemAsync(KEY);
}
