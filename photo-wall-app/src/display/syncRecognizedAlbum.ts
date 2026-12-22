import { prepareLibraryInventory, uploadLibraryBatch, reconcileLibrarySources } from './albumLibrary';
import { Platform } from 'react-native';
import * as MediaLibrary from 'expo-media-library';
import * as FileSystem from 'expo-file-system/legacy';
import { fetch as expoFetch } from 'expo/fetch';
import { albumTransfers, filterUploadTypes, isUploadPhotoFile, reviewUploadPhoto } from '../../modules/local-photo-curation';
import { photoReviewPolicy, withReviewedPhoto } from '../photoReview.cjs';
import { runSelectionSync } from '../selectionSync.cjs';
import { appendLocalFetchFile } from '../fetchUpload';
import { api, headers } from './displayApi';
import { albumDirectory } from './displayStorage';
import { selectionContract } from './recognizedContent';
import type { Binding } from './displayFlow';
import { readPickedCollection } from './pickedPhotoCollection';
export { albumTransfers };

// PhotoKit may still be fetching an iCloud original after the maintenance slice
// expires. Release the album lock immediately and ignore that late result.
function readPhoto(asset: MediaLibrary.Asset, download: boolean, signal: AbortSignal) {
  return new Promise<MediaLibrary.AssetInfo | undefined>((resolve, reject) => {
    const cancelled = () => resolve(undefined);
    if (signal.aborted) return cancelled();
    signal.addEventListener('abort', cancelled, { once: true });
    MediaLibrary.getAssetInfoAsync(asset, { shouldDownloadFromNetwork: download })
      .then(resolve, reject).finally(() => signal.removeEventListener('abort', cancelled));
  });
}

export async function syncRecognizedAlbum(phone: string, binding: Pick<Binding, 'apiBase' | 'accountToken'>, signal: AbortSignal, progress: (text: string) => void, requestPermission = false, firstDisplay = false, limits: { photoKitExpires?: number; background?: boolean; inventoryPrepared?: boolean; maxPages?: number; maxUploads?: number; pageSize?: number; recentOnly?: boolean; albumIds?: string[]; collectionIds?: string[]; requireConfirmedScan?: boolean } = {}) {
  if (Platform.OS !== 'ios') throw new Error('请在 iPhone 上同步并识别相册');
  const albumIds = [...new Set(limits.albumIds || [])].sort();
  const collectionIds = [...new Set(limits.collectionIds || [])].sort();
  const needsLibrary = albumIds.length > 0 || !collectionIds.length;
  let permission = await MediaLibrary.getPermissionsAsync(false, ['photo']);
  if (requestPermission && !permission.granted && permission.accessPrivileges !== 'limited' && permission.canAskAgain) {
    permission = await MediaLibrary.requestPermissionsAsync(false, ['photo']);
  }
  if (needsLibrary && !permission.granted && permission.accessPrivileges !== 'limited') throw new Error('请先开启照片访问权限');
  if (albumIds.length) {
    const available = await MediaLibrary.getAlbumsAsync({ includeSmartAlbums: true });
    if (albumIds.some(id => !available.some(album => album.id === id))) throw new Error('所选系统相册已不可访问，请重新选择照片偏好');
  }
  const selectedSources = [...albumIds.map(id => `album:${id}`), ...collectionIds.map(id => `picked:${id}`)].sort();
  const scoped = selectedSources.length > 0;
  const sources = scoped ? selectedSources : ['all'];
  const picked = new Map<string, MediaLibrary.Asset[]>();
  for (const id of collectionIds) {
    const photos = await readPickedCollection(phone, id);
    picked.set(id, photos.map(photo => ({ ...photo, id: `picked:${id}:${photo.filename}`, mediaType: 'photo' as const, duration: 0, creationTime: 1, modificationTime: 1 })));
  }
  const pickedById = new Map([...picked.values()].flat().map(photo => [photo.id, photo]));
  const inputs = [...collectionIds.map(id => ({ kind: 'picked', id })), ...albumIds.map(id => ({ kind: 'album', id }))];
  const session = await api(binding.apiBase, '/api/selection/session', { method: 'POST', headers: { ...headers(binding), 'Content-Type': 'application/json' }, body: JSON.stringify({ sources, photoReviewPolicy }), signal });
  if (session.photoReviewPolicy !== photoReviewPolicy) throw new Error('照片安全检查服务尚未更新，请稍后重试');
  if (session.uploadAnalysis !== 'cloud-tagger-v1') throw new Error('云端照片分析服务尚未更新，请稍后重试');
  if (session.contract !== selectionContract) throw new Error('相册识别服务版本不匹配');
  if (!scoped && !limits.inventoryPrepared) await prepareLibraryInventory(phone, signal, false, !!limits.recentOnly);
  const sourceClientId = await reconcileLibrarySources(phone, async (client, removedAssets, inventory) => {
    if (scoped || session.sourceSync !== 'per-install-v1') return false;
    const result = await api(binding.apiBase, '/api/selection/session', {
      method: 'POST', headers: { ...headers(binding), 'Content-Type': 'application/json' },
      body: JSON.stringify({ sources, sourceClientId: client, removedAssets, inventory }), signal,
    });
    return result.contract === selectionContract && result.sourceSync === 'per-install-v1' &&
      (!inventory || result.inventoryComplete === (inventory.offset + inventory.assets.length === inventory.total));
  }, !scoped && limits.requireConfirmedScan ? binding : undefined);
  const queue = !scoped && binding.apiBase === 'https://api.mokeedesign.cn' ? albumTransfers : undefined;
  const staging = !!limits.background && !firstDisplay;
  const directory = await albumDirectory(phone);
  let suffix = '';
  if (scoped) {
    const indexPath = `${directory}album-scope-index.json`;
    const index: Record<string, string> = (await FileSystem.getInfoAsync(indexPath)).exists ? JSON.parse(await FileSystem.readAsStringAsync(indexPath)) : {};
    const scope = JSON.stringify(sources);
    if (!index[scope]) { index[scope] = `albums-${Date.now()}-${Math.random().toString(36).slice(2)}`; await FileSystem.writeAsStringAsync(indexPath, JSON.stringify(index)); }
    suffix = '-' + index[scope];
  }
  const path = `${directory}${firstDisplay ? 'first-display-photo-review-v1' : 'recognized-upload-photo-review-v1'}${suffix}.json`;
  const active = () => !signal.aborted;
  let uploaded = 0;
  const upload = async (asset: MediaLibrary.Asset): Promise<boolean | 'excluded' | 'queued' | 'full'> => {
      const explicitPhoto = pickedById.get(asset.id);
      let uri: string;
      if (explicitPhoto) {
        uri = explicitPhoto.uri;
        if (!(await FileSystem.getInfoAsync(uri)).exists) throw new Error('所选照片已不可用，请在照片偏好中重新选择');
      } else {
        const fresh = await MediaLibrary.getPermissionsAsync(false, ['photo']);
        if (fresh.status !== permission.status || fresh.accessPrivileges !== permission.accessPrivileges) throw new Error('照片访问权限已变化，请重新同步');
        const filtered = await filterUploadTypes([asset.id]);
        if (filtered.reviewedIds.includes(asset.id) && !filtered.acceptedIds.includes(asset.id)) return 'excluded';
        if (!filtered.acceptedIds.includes(asset.id)) return false;
        const info = await readPhoto(asset, !firstDisplay, signal);
        if (!info || signal.aborted) return false;
        uri = info.localUri || info.uri;
      }
      if (!uri?.startsWith('file:')) return false;
      if (!await isUploadPhotoFile(uri)) return 'excluded';
      if (signal.aborted) return false;
      return withReviewedPhoto(uri, {
      review: reviewUploadPhoto, active,
      remove: (prepared: string) => FileSystem.deleteAsync(prepared, { idempotent: true }).catch(() => {}),
      upload: async (uploadUri: string, uploadReview: { policy: string; state: string; categories: string[] }) => {
      if (signal.aborted) throw new Error('相册同步已暂停');
      progress(`正在上传照片 ${uploaded + 1}…`);
      const metadata = JSON.stringify([{ local_engine: 'media-types-only-v1', analysis: 'cloud-tagger-v1', uploadReview, creationTime: asset.creationTime || null, sourceClientId, sourceAssetId: asset.id, sourceVersion: asset.modificationTime || asset.creationTime || 0 }]);
      if (staging && queue) return queue.enqueue(binding.apiBase, binding.accountToken, sourceClientId, uploadUri, metadata);
      const form = new FormData();
      appendLocalFetchFile(form, 'files', { uri: uploadUri, name: `${asset.id.replace(/[^a-zA-Z0-9_-]/g, '_')}.jpg`, type: 'image/jpeg' });
      form.append('metadata', metadata);
      form.append('sources', JSON.stringify(sources));
      const response = await expoFetch(`${binding.apiBase}/api/selection/upload`, { method: 'POST', headers: headers(binding), body: form, signal });
      const result = await response.json();
      if (!response.ok) {
        const code = response.headers.get('X-Photo-Error-Code');
        if (response.status === 422 && ['unsupported_photo_format', 'unreadable_photo'].includes(code || '')) return 'excluded';
        throw new Error(typeof result.detail === 'string' ? result.detail : `照片同步失败（${response.status}）`);
      }
      if (result.contract !== selectionContract || result.saved !== 1) throw new Error('云端尚未确认照片同步');
      uploaded++;
      return true;
      }});
  };

  const scanComplete = !scoped ? await uploadLibraryBatch(phone, binding, signal, upload, limits.maxUploads ?? (firstDisplay ? 12 : 8), queue && {
    staging,
    snapshot: () => queue.snapshot(binding.apiBase, binding.accountToken, sourceClientId),
    finish: ids => queue.finish(ids),
    exchange: staging && limits.photoKitExpires && limits.photoKitExpires > Date.now()
      && permission.accessPrivileges === 'all' && session.sourceSync === 'per-install-v1'
      ? (items, reserve) => queue.exchange(binding.apiBase, binding.accountToken, sourceClientId,
          limits.photoKitExpires, items, reserve) : undefined,
  }) : await runSelectionSync({ requireConfirmedScan: limits.requireConfirmedScan,
    active, recentOnly: limits.recentOnly ?? false, maxPages: limits.maxPages ?? (firstDisplay ? 3 : 2), maxUploads: limits.maxUploads ?? (firstDisplay ? 12 : 40),
    load: async () => (await FileSystem.getInfoAsync(path)).exists ? JSON.parse(await FileSystem.readAsStringAsync(path)) : null,
    save: async (state: any) => FileSystem.writeAsStringAsync(path, JSON.stringify(state)),
    readPage: async (after: string | null) => {
      progress('正在读取已授权照片…');
      const cursor = scoped && after ? JSON.parse(after) as { index: number; cursor?: string } : { index: 0, cursor: after || undefined };
      const input = inputs[cursor.index];
      const size = limits.pageSize ?? (firstDisplay ? 24 : 60);
      const offset = Number(cursor.cursor || 0);
      const photos = input?.kind === 'picked' ? picked.get(input.id)! : [];
      const page = input?.kind === 'picked'
        ? { assets: photos.slice(offset, offset + size), endCursor: String(offset + size), hasNextPage: offset + size < photos.length }
        : await MediaLibrary.getAssetsAsync({ first: size, after: cursor.cursor, album: input?.id, mediaType: ['photo'], sortBy: [[MediaLibrary.SortBy.creationTime, false]] });
      if (!scoped) return page;
      const next = page.hasNextPage ? { index: cursor.index, cursor: page.endCursor } : { index: cursor.index + 1 };
      return { ...page, endCursor: JSON.stringify(next), hasNextPage: page.hasNextPage || next.index < inputs.length };
    },
    curate: async (assets: MediaLibrary.Asset[]) => {
      if (!assets.length) return { assets: [], reviewedIds: [] };
      const eligible = assets.filter(asset => asset.mediaType !== 'video' && !/\.gif$/i.test(asset.filename || '') && !asset.mediaSubtypes?.includes('screenshot'));
      const libraryAssets = eligible.filter(asset => !pickedById.has(asset.id));
      const result = libraryAssets.length ? await filterUploadTypes(libraryAssets.map(asset => asset.id)) : { acceptedIds: [], reviewedIds: [] };
      const accepted = new Set(result.acceptedIds);
      return {
        assets: eligible.filter(asset => pickedById.has(asset.id) || accepted.has(asset.id)),
        reviewedIds: [...assets.filter(asset => !eligible.includes(asset) || pickedById.has(asset.id)).map(asset => asset.id), ...result.reviewedIds],
      };
    },
    upload,
  });
  if (signal.aborted) throw new Error('相册同步已暂停');
  progress('照片已同步，云端正在整理人物和回忆主题');
  return scanComplete;
}
