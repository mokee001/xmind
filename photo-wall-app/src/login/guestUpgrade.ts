import * as SecureStore from 'expo-secure-store';
import { authRequest } from './smsAuth';
import { isAlbumSyncRunning } from '../display/automation';
import { pauseAlbumMaintenance } from '../display/albumMaintenance';
import * as FileSystem from 'expo-file-system/legacy';
import { DEVICE_LOCAL } from './loginSession';
import type { LoginSession } from './authTypes';
import { removeBinding, removeAccountCredential, loadBinding, loadAccountCredential, saveBinding, ledgerDirectory, loadLedger } from '../display/displayStorage';
import { restoreCloudBinding } from '../display/restoreBinding';
import { mergeGuestHistory, clearGuestHistory } from '../home/localHistory';

// Only continue an ownership transfer the server has already authenticated.
// Different cloud accounts must never be joined by copying local credentials.
export async function completeGuestUpgrade(session: LoginSession, consent = false): Promise<boolean> {
  const guest = await loadAccountCredential(DEVICE_LOCAL);
  if (!guest || guest.apiBase !== session.apiBase) return false;
  const pendingKey = `echo.guest-upgrade.${session.userId}`;
  if (guest.accountToken !== session.accountToken) {
    const pending = await SecureStore.getItemAsync(pendingKey);
    if (!consent && pending !== guest.accountToken) return false;
    if (consent) await SecureStore.setItemAsync(pendingKey, guest.accountToken);
  }
  if (isAlbumSyncRunning()) throw new Error('投屏任务进行中，稍后继续衔接');
  await pauseAlbumMaintenance();
  const previous = await loadBinding(DEVICE_LOCAL);
  if (previous && (previous.accountToken !== guest.accountToken || previous.apiBase !== guest.apiBase)) throw new Error('游客设备凭据已变化，请重新确认');
  if (guest.accountToken !== session.accountToken) {
    const result = await authRequest('/api/auth/guest/merge', { phone: session.phone, guest_account_token: guest.accountToken }, session.accessToken, 120000);
    if (result?.merged !== true) throw new Error('云端尚未确认数据合并，请重试');
  }
  const confirmed = await restoreCloudBinding(session.phone, previous?.deviceId);
  if (previous && confirmed?.deviceId !== previous.deviceId) throw new Error('云端尚未确认原设备归属，游客凭据已保留');
  if (previous?.bindingId && confirmed?.bindingId && previous.bindingId !== confirmed.bindingId) throw new Error('设备绑定已变化，原记录已保留');
  if (previous && confirmed?.deviceId === previous.deviceId) {
    const source = await ledgerDirectory(DEVICE_LOCAL, previous);
    const destination = await ledgerDirectory(session.phone, confirmed);
    const ledger = await loadLedger(destination);
    // A partial copy can be retried; do not overwrite an established account journal.
    if (!ledger.records.length && !ledger.pending) {
      for (const file of await FileSystem.readDirectoryAsync(source)) {
        if (file === 'history.json') continue;
        if (!(await FileSystem.getInfoAsync(destination + file)).exists)
          await FileSystem.copyAsync({ from: source + file, to: destination + file });
      }
      const history = JSON.stringify(await loadLedger(source)).split(source).join(destination);
      await FileSystem.writeAsStringAsync(destination + 'history.json', history);
      // Other JSON journals contain references to the previous preview directory.
      for (const file of await FileSystem.readDirectoryAsync(destination)) {
        if (!file.endsWith('.json')) continue;
        const raw = await FileSystem.readAsStringAsync(destination + file);
        if (raw.includes(source)) await FileSystem.writeAsStringAsync(destination + file, raw.split(source).join(destination));
      }
    }
    await saveBinding(session.phone, confirmed);
  }
  await mergeGuestHistory(session.phone);
  // Once ownership is attached, logout must not resurrect that account as a guest.
  await clearGuestHistory();
  await removeBinding(DEVICE_LOCAL);
  await removeAccountCredential(DEVICE_LOCAL);
  await SecureStore.deleteItemAsync(pendingKey);
  return true;
}
