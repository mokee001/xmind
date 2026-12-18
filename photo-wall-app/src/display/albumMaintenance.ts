import { clearMomentCache, maintainMoments } from './localMoments';
import * as MediaLibrary from 'expo-media-library';
import { DEVICE_LOCAL, loadLoginSession, restoreLogin } from '../login/loginSession';
import { ensureAlbumAccount } from './albumAccount';
import { loadAccountCredential } from './displayStorage';
import { api, headers } from './displayApi';
import { prepareLibraryInventory, readAlbumProgress, reconcileLibrarySources } from './albumLibrary';
import { selectionContract } from './recognizedContent';
import { albumTransfers, syncRecognizedAlbum } from './syncRecognizedAlbum';

let job: Promise<void> | undefined;
let controller: AbortController | undefined;
const retryAt = new Map<string, number>();
const idleUntil = new Map<string, number>();
// Permission changes must not be delayed by a network backoff or a Drop.
export async function pruneAlbumTransfers() { await albumTransfers?.prune(); }
export function wakeAlbumMaintenance(phone: string) { idleUntil.delete(phone); }
export const isAlbumMaintenanceRunning = () => !!job;
export async function pauseAlbumMaintenance() { controller?.abort(); await job; }
export function maintainAlbum(phone: string, forceInventory = false, backgroundWake = false): Promise<void> {
  if (job) return job;
  if (Date.now() < (retryAt.get(phone) || 0) || (!forceInventory && Date.now() < (idleUntil.get(phone) || 0))) return Promise.resolve();
  const abort = new AbortController(); controller = abort;
  // A bounded slice works in foreground and in the time iOS grants background tasks.
  const timeout = setTimeout(() => abort.abort(), 25000);
  let slice = false;
  job = (async () => {
    const current = await restoreLogin();
    if ((current !== phone && !(current === null && phone === DEVICE_LOCAL)) || abort.signal.aborted) return;
    // Check outstanding access even if the server is offline. A short, finite
    // allowance lets this batch finish handing reviewed files to the system.
    if (albumTransfers) {
      if (!backgroundWake) { await albumTransfers.begin(); slice = true; }
      await albumTransfers.prune();
    }
    await prepareLibraryInventory(phone, abort.signal, forceInventory);
    const permission = await MediaLibrary.getPermissionsAsync(false, ['photo']);
    if (abort.signal.aborted) return;
    if (!permission.granted && permission.accessPrivileges !== 'limited') {
      await albumTransfers?.cancel();
      const existing = await loadAccountCredential(phone);
      const owner = await loadLoginSession();
      const previous = owner?.phone === phone ? owner : existing;
      if (previous) await clearMomentCache(phone, previous).catch(() => {});
      if (previous) await reconcileLibrarySources(phone, async (client, removedAssets) => {
        const data = await api(previous.apiBase, '/api/selection/session', {
          method: 'POST', headers: { ...headers(previous), 'Content-Type': 'application/json' },
          body: JSON.stringify({ sources: ['all'], sourceClientId: client, removedAssets }), signal: abort.signal,
        });
        return data.contract === selectionContract && data.sourceSync === 'per-install-v1';
      });
      return;
    }
    const session = await loadLoginSession();
    const account = session?.phone === phone ? session : await ensureAlbumAccount(phone);
    const latest = await restoreLogin();
    if (abort.signal.aborted || (latest !== phone && !(latest === null && phone === DEVICE_LOCAL))) return;
    // A private guest library can be prepared before any hardware is paired.
    if (!account) {
      if (readAlbumProgress(phone)?.inventoryComplete) idleUntil.set(phone, Date.now() + 60000);
      return;
    }
    const photoKitExpires = session?.phone === phone && permission.accessPrivileges === 'all'
      && session.apiBase === 'https://api.mokeedesign.cn' ? session.expiresAt : undefined;
    if (!photoKitExpires) await albumTransfers?.stopExtension?.().catch(() => {});
    const complete = await syncRecognizedAlbum(phone, account, abort.signal, () => {}, false, false,
      { maxPages: 1, maxUploads: backgroundWake ? 24 : 8, pageSize: 60, background: true, inventoryPrepared: true, photoKitExpires });
    // Index a bounded slice during idle time as well as when preferences are open.
    // Indexing failures must not stall the upload cursor.
    const more = !abort.signal.aborted && await maintainMoments(phone, account, abort.signal).catch(() => false);
    if (complete && !more) idleUntil.set(phone, Date.now() + 60000);
    retryAt.delete(phone);
  })().catch(() => { if (!abort.signal.aborted) retryAt.set(phone, Date.now() + 60000); })
    .finally(async () => {
      clearTimeout(timeout);
      if (slice) await albumTransfers?.end().catch(() => {});
      controller = undefined; job = undefined;
    });
  return job;
}
