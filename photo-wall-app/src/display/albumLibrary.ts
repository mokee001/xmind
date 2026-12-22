import * as FileSystem from 'expo-file-system/legacy';
import * as MediaLibrary from 'expo-media-library';
import { createLibrary, applyChanges, inventoryBatch, uploadBatch, libraryCounts, upsert, nextSourceInventory } from '../albumLibrary.cjs';
import { applyUploadReviewPolicy } from '../photoReview.cjs';
import { albumCredentialMarker, albumDirectory, albumSourceClientId, type AccountCredential } from './displayStorage';

export type AlbumProgress = { uploaded: number; pendingUpload: number; inventoryComplete: boolean; pendingRemoval: number; waitingForAccount?: boolean; error?: string };
const locks = new Map<string, Promise<unknown>>();
const progress = new Map<string, AlbumProgress>();
const subscribers = new Set<() => void>();
export const readAlbumProgress = (phone: string) => progress.get(phone);
export function subscribeAlbumProgress(listener: () => void) { subscribers.add(listener); return () => { subscribers.delete(listener); }; }
function publish(phone: string, state: any) { progress.set(phone, { ...libraryCounts(state), waitingForAccount: !state.accountMarker }); subscribers.forEach(listener => listener()); }
// Every event, scanner and uploader takes the same lock, including foreground preflight.
export function withAlbumLibrary<T>(phone: string, operation: (state: any, save: () => Promise<void>) => Promise<T>): Promise<T> {
  const next = (locks.get(phone) || Promise.resolve()).catch(() => {}).then(async () => {
    const path = `${await albumDirectory(phone)}library-v1.json`;
    // Legacy iOS move removes the destination before renaming. Recover the
    // complete temporary checkpoint if the process stopped in that gap.
    const mainExists = (await FileSystem.getInfoAsync(path)).exists;
    const tempExists = (await FileSystem.getInfoAsync(`${path}.tmp`)).exists;
    let state = createLibrary();
    if (mainExists) {
      try { state = JSON.parse(await FileSystem.readAsStringAsync(path)); }
      catch (error) { if (!tempExists) throw error; state = JSON.parse(await FileSystem.readAsStringAsync(`${path}.tmp`)); }
    } else if (tempExists) state = JSON.parse(await FileSystem.readAsStringAsync(`${path}.tmp`));
    const save = async () => {
      const temp = `${path}.tmp`;
      await FileSystem.writeAsStringAsync(temp, JSON.stringify(state));
      await FileSystem.moveAsync({ from: temp, to: path });
      publish(phone, state);
    };
    publish(phone, state);
    return operation(state, save);
  });
  locks.set(phone, next);
  return next;
}
export function recordAlbumChanges(phone: string, event: MediaLibrary.MediaLibraryAssetsChangeEvent) {
  return withAlbumLibrary(phone, async (state, save) => { applyChanges(state, event); await save(); });
}
export type SourceInventory = { id: string; offset: number; total: number; assets: string[] };
async function ensureUploadScope(state: any, save: () => Promise<void>, marker: string) {
  if (applyUploadReviewPolicy(state)) await save();
  // Changed account credentials require fresh acknowledgements; never inherit another owner's uploads.
  if (state.accountMarker !== marker) {
    Object.values(state.assets).forEach((row: any) => { delete row.uploadedVersion; });
    state.accountMarker = marker; delete state.manifest; await save();
  }
}
export async function reconcileLibrarySources(phone: string, reconcile: (client: string, removed: string[], inventory?: SourceInventory) => Promise<boolean>, account?: AccountCredential) {
  return withAlbumLibrary(phone, async (state, save) => {
    // If this Drop must distinguish zero from pending, initialize the account
    // before acknowledging an empty manifest so upload does not invalidate it.
    if (account) await ensureUploadScope(state, save, await albumCredentialMarker(phone, account));
    const client = await albumSourceClientId();
    const removed = Object.keys(state.removed).slice(0, 500);
    const inventory: SourceInventory | undefined = nextSourceInventory(state);
    if ((removed.length || inventory) && await reconcile(client, removed, inventory)) {
      for (const id of removed) delete state.removed[id];
      if (inventory) {
        state.manifest.offset += inventory.assets.length;
        state.manifest.complete = state.manifest.offset === inventory.total;
      }
      await save();
    }
    return client;
  });
}
export async function prepareLibraryInventory(phone: string, signal: AbortSignal, force = false, headOnly = false) {
  const permission = await MediaLibrary.getPermissionsAsync(false, ['photo']);
  const allowed = permission.granted || permission.accessPrivileges === 'limited';
  return withAlbumLibrary(phone, async (state, save) => {
    const access = `${permission.status}:${permission.accessPrivileges}`;
    if (state.access !== access || force) { applyChanges(state, { hasIncrementalChanges: false }); state.access = access; await save(); }
    if (!allowed) {
      for (const id of Object.keys(state.assets)) { state.removed[id] = true; delete state.assets[id]; }
      state.scan = null; state.lastFullScan = 0; await save(); return;
    }
    if (signal.aborted) return;
    // One cheap head check on each run picks up new AND edited historical photos.
    const head = await MediaLibrary.getAssetsAsync({ first: 60, mediaType: ['photo'], sortBy: [[MediaLibrary.SortBy.modificationTime, false]] });
    if (signal.aborted) return;
    head.assets.forEach(asset => upsert(state, asset)); await save();
    if (headOnly) return;
    if (!state.scan && Date.now() - state.lastFullScan < 24 * 60 * 60000) return;
    try { await inventoryBatch(state, { active: () => !signal.aborted, save: () => save(), maxPages: 4,
      readPage: (after: string | null) => MediaLibrary.getAssetsAsync({ first: 300, after: after || undefined, mediaType: ['photo'], sortBy: [[MediaLibrary.SortBy.creationTime, false]] }) }); }
    catch (error) {
      // PhotoKit cursors can expire after changes while the app is suspended.
      // Restart inventory without treating the interrupted scan as deletions.
      state.scan = null; state.lastFullScan = 0; await save(); throw error;
    }
  });
}
type TransferQueue = {
  staging: boolean;
  exchange?: (items: { asset: string; version: number }[], reserve: number) =>
    Promise<{ asset: string; version: number; status: 'busy' | 'uploaded' | 'excluded' }[]>;
  snapshot: () => Promise<{ capacity: number; entries: Array<{
    id: string; asset: string; version: number; status: 'queued' | 'waiting' | 'uploaded' | 'excluded' | 'failed';
  }> }>;
  finish: (ids: string[]) => Promise<void>;
};
export async function uploadLibraryBatch(phone: string, account: AccountCredential, signal: AbortSignal,
  upload: (asset: MediaLibrary.Asset) => Promise<boolean | 'excluded' | 'queued' | 'full'>, maxUploads = 8, transfers?: TransferQueue) {
  const marker = await albumCredentialMarker(phone, account);
  return withAlbumLibrary(phone, async (state, save) => {
    await ensureUploadScope(state, save, marker);
    await uploadBatch(state, { upload, maxUploads, transfers, active: () => !signal.aborted, save: () => save() });
    const counts = libraryCounts(state);
    return counts.inventoryComplete && counts.pendingUpload === 0 && counts.pendingRemoval === 0
      && state.manifest?.complete === true;
  });
}
