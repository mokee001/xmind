import { DEVICE_LOCAL } from '../login/loginSession';
import { provisionApiBase } from '../device/provisioningSession';
import { api } from './displayApi';
import { loadAccountCredential, saveAccountCredential, type AccountCredential } from './displayStorage';
import { selectionContract } from './recognizedContent';

let pending: Promise<AccountCredential> | undefined;
export async function ensureAlbumAccount(phone: string): Promise<AccountCredential | null> {
  const saved = await loadAccountCredential(phone);
  if (saved || phone !== DEVICE_LOCAL) return saved;
  // Shared by permission preparation and pairing so they cannot create different owners.
  if (!pending) pending = (async () => {
    const data = await api(provisionApiBase, '/api/selection/session', {
      method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ initializeGuest: true }),
    });
    if (data.contract !== selectionContract || typeof data.accountToken !== 'string' || data.accountToken.length < 32)
      throw new Error('照片服务准备未完成，请稍后重试');
    const credential = { apiBase: provisionApiBase, accountToken: data.accountToken };
    await saveAccountCredential(phone, credential);
    return credential;
  })().finally(() => { pending = undefined; });
  return pending;
}
