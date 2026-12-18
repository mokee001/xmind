import * as FS from 'expo-file-system/legacy';
import { Platform } from 'react-native';
import { momentStateDirectory, reviewMomentKeys, visibleMomentKeys } from 'local-photo-curation';
import { albumCredentialMarker, albumDirectory, albumSourceClientId, type AccountCredential } from './displayStorage';
import { readRecognizedContent, type RecognizedContent } from './recognizedContent';
import { editPeople, emptyEdits, groupMoments, type CatalogPhoto, type Edit,
  type Edits, type Groups, type RecordPhoto, type Scan } from './momentGroups';

type StoredScan = Scan & { sha: string };
type State = { corrections: Edits; prior: Record<string, string> };
type Cache = { revision: number; scans: Record<string, StoredScan>; retry: Record<string, number> };
export type MomentResult = { groups: Groups; more: boolean };
const initialState = (): State => ({ corrections: emptyEdits(), prior: {} });
const scanRevision = 3;
const initialCache = (): Cache => ({ revision: scanRevision, scans: {}, retry: {} });
// At most one active account is retained in memory. Never reuse a result without
// first comparing the approved catalog against the current PhotoKit versions.
let recent: { path: string; cache: Cache; fingerprint?: string; groups?: Groups } | undefined;
let eviction: ReturnType<typeof setTimeout> | undefined;
let queue = Promise.resolve();
function serialized<T>(operation: () => Promise<T>) {
  const next = queue.then(operation);
  queue = next.then(() => {}, () => {});
  return next;
}
async function read<T>(file: string, fallback: () => T): Promise<T> {
  for (const candidate of [file, file + '.next']) {
    if ((await FS.getInfoAsync(candidate)).exists) return JSON.parse(await FS.readAsStringAsync(candidate)) as T;
  }
  return fallback();
}
async function write(file: string, value: unknown) {
  await FS.writeAsStringAsync(file + '.next', JSON.stringify(value));
  await FS.moveAsync({ from: file + '.next', to: file });
}
function matches(a: number, b: number) { return Number.isFinite(a) && Number.isFinite(b) && Math.abs(a-b) < 1; }
export async function preferenceContent(account: AccountCredential, signal: AbortSignal) {
  return readRecognizedContent(account, signal, Platform.OS === 'ios' ? await albumSourceClientId() : undefined);
}

// Keep biometric features and coarse locations out of cloud requests, preferences,
// and backed-up documents. Revalidate authorization and edits even on cache hits.
export function indexMoments(phone: string, account: AccountCredential, catalog: CatalogPhoto[], signal: AbortSignal,
  options: { edit?: Edit; batches?: number } = {}): Promise<MomentResult> {
  return serialized(async () => {
    const check = () => { if (signal.aborted) throw new Error('照片整理已暂停'); };
    check();
    const folder = await albumDirectory(phone), marker = await albumCredentialMarker(phone, account);
    const slot = folder.split('/').filter(Boolean).pop();
    const statePath = (await momentStateDirectory()) + slot + '-people-v1-' + marker + '.json';
    const cachePath = FS.cacheDirectory + 'moments-v1-' + slot + '-' + marker + '.json';
    const state = await read(statePath, initialState);
    const persisted = recent?.path === cachePath ? recent.cache : await read(cachePath, initialCache).catch(initialCache);
    const cache = persisted.revision === scanRevision ? persisted : initialCache();
    if (eviction) clearTimeout(eviction);
    eviction = setTimeout(() => { recent = undefined; }, 45000);
    const versions = new Map<string, number>((await visibleMomentKeys(catalog.map(p => p.key))).map(v => [v.key, v.version]));
    check();
    const approved = new Map(catalog.filter(p => matches(versions.get(p.key)!, p.version)).map(p => [p.key,p]));
    let changed = persisted !== cache;
    for (const [key, value] of Object.entries(cache.scans)) {
      const photo = approved.get(key);
      if (!photo || photo.sha !== value.sha || !matches(photo.version, value.version)) {
        delete cache.scans[key]; changed = true;
      }
    }
    const known = new Set(Object.keys(state.prior).map(face => face.slice(0,32)));
    const priority = (p: CatalogPhoto) => Number(known.has(p.sha.slice(0,32))) * 2 + Number(p.categories.includes('people'));
    const pending = [...approved.values()].filter(p => !cache.scans[p.key] && !(cache.retry[p.key] > Date.now()))
      .sort((a,b) => priority(b) - priority(a) || b.taken-a.taken);
    const limit = 12 * (options.batches ?? 1);
    for (let offset = 0; offset < Math.min(limit,pending.length); offset += 12) {
      check();
      const batch = pending.slice(offset,offset+12);
      const rows = await reviewMomentKeys(batch.map(p => p.key));
      check();
      for (const p of batch) {
        const scan = rows.find(r => r.key === p.key && matches(r.version, p.version));
        if (scan) {
          cache.scans[p.key] = { ...scan, sha: p.sha };
          delete cache.retry[p.key];
        } else cache.retry[p.key] = Date.now() + 60_000;
      }
      changed = true;
    }
    if (limit && pending.length) {
      const visible = new Map<string,number>((await visibleMomentKeys([...approved.keys()])).map(v => [v.key,v.version]));
      check();
      for (const [key,p] of approved) if (!matches(visible.get(key)!, p.version)) {
        approved.delete(key); delete cache.scans[key]; delete cache.retry[key]; changed = true;
      }
    }
    const fingerprint = JSON.stringify([...approved.values()].map(p => [p.key,p.sha,p.version,p.people,p.categories]));
    if (!changed && !options.edit && recent?.path === cachePath && recent.fingerprint === fingerprint && recent.groups)
      return { groups: recent.groups, more: pending.length > limit };
    const records: RecordPhoto[] = [];
    for (const p of approved.values()) {
      const scan = cache.scans[p.key];
      if (scan) records.push({ ...p, ...scan, taken: scan.taken || p.taken });
    }
    let groups = groupMoments(records, state.corrections, state.prior);
    if (options.edit) {
      state.corrections = editPeople(groups, state.corrections, options.edit);
      groups = groupMoments(records, state.corrections, state.prior);
    }
    check();
    if (changed) await write(cachePath, cache);
    // During a model upgrade, do not let a partial batch claim an old group ID
    // or overwrite the votes for a saved preference before all known faces return.
    const restoring = pending.slice(limit).some(p => known.has(p.sha.slice(0,32)));
    if (options.edit || (records.length && !restoring)) {
      const prior: Record<string,string> = {};
      for (const person of groups.people) for (const member of person.members) prior[member.face] = person.id;
      if (options.edit || JSON.stringify(prior) !== JSON.stringify(state.prior)
        || JSON.stringify(groups.aliases) !== JSON.stringify(state.corrections.aliases)) {
        state.corrections.aliases = groups.aliases;
        // A temporary loss of access must not overwrite a user's corrections.
        state.prior = { ...state.prior, ...prior };
        await write(statePath, state);
      }
    }
    recent = { path: cachePath, cache, fingerprint, groups };
    return { groups, more: pending.length > limit };
  });
}

export async function maintainMoments(phone: string, account: AccountCredential, signal: AbortSignal) {
  if (Platform.OS !== 'ios' || signal.aborted) return false;
  const content: RecognizedContent = await preferenceContent(account, signal);
  if (!content.catalog || signal.aborted) return false;
  const result = await indexMoments(phone, account, content.catalog, signal, { batches: 2 });
  return result.more;
}

export function clearMomentCache(phone: string, account: AccountCredential) {
  return serialized(async () => {
    const marker = await albumCredentialMarker(phone, account);
    const slot = (await albumDirectory(phone)).split('/').filter(Boolean).pop();
    const path = FS.cacheDirectory + 'moments-v1-' + slot + '-' + marker + '.json';
    if (recent?.path === path) recent = undefined;
    for (const file of [path, path + '.next']) await FS.deleteAsync(file, { idempotent: true });
  });
}
