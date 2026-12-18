import * as MediaLibrary from 'expo-media-library';
import { api, headers } from './displayApi';
import type { Binding } from './displayFlow';
import { syncRecognizedAlbum } from './syncRecognizedAlbum';
import { defaultPreferences, PhotoPreferences, preferenceSources, preferenceFilters, preferredAlbumIds, preferredCollectionIds } from './photoPreferences';

// A current server list authorizes the pool; never substitute a saved selection list.
export async function preparePetPool(phone: string, binding: Binding, signal: AbortSignal, progress: (text: string) => void, preferences: PhotoPreferences = defaultPreferences) {
  const albumIds = preferredAlbumIds(preferences), collectionIds = preferredCollectionIds(preferences);
  const permission = await MediaLibrary.getPermissionsAsync(false, ['photo']);
  if ((!collectionIds.length || albumIds.length) && !permission.granted && permission.accessPrivileges !== 'limited') throw new Error('请先开启照片访问权限');
  const selection = { sources: preferenceSources(preferences), ...preferenceFilters(preferences), exclude_filters: [] };
  let existingCount = 0;
  const readPool = () => api(binding.apiBase, '/api/selection/pet-trial/photos', { headers: { ...headers(binding), 'X-Echo-Selection': JSON.stringify(selection) }, signal });
  try {
    const candidates = await readPool();
    if (!Array.isArray(candidates.photos)) throw new Error('宠物照片列表返回异常，请重试');
    existingCount = candidates.photos.length;
  } catch (error: any) {
    // A newly reset account has no library yet. Allow the first bounded upload;
    // authentication, cancellation and other failures remain fatal.
    if (signal.aborted || error.status !== 409) throw error;
  }

  // The renderer supports reduced layouts; five is capacity, not admission.
  if (existingCount > 0) return;
  // Walk the persisted historical cursor, not just the newest two pages. Each
  // bounded attempt can resume later without uploading acknowledged photos again.
  for (let batch = 0; batch < 6; batch++) {
    if (signal.aborted) throw new Error('宠物照片准备已暂停');
    progress(`正在查找更多已授权的宠物照片（${batch + 1}/6）…`);
    await syncRecognizedAlbum(phone, binding, signal, progress, false, false,
      { albumIds, collectionIds, maxPages: 1, maxUploads: 12, pageSize: 24 });
    for (let attempt = 0; ; attempt++) {
      try {
        const pool = await readPool();
        if (!Array.isArray(pool.photos)) throw new Error('宠物照片列表返回异常，请重试');
        if (pool.photos.length > 0) return;
        break;
      } catch (error: any) {
        if (signal.aborted || error.status !== 409) throw error;
        if (attempt >= 10) throw new Error('已上传的照片仍在识别，进度已保留，请稍后继续宠物投屏');
        progress('照片已上传，正在整理宠物候选…');
        await new Promise<void>((resolve, reject) => {
          const abort = () => { clearTimeout(timer); reject(new Error('宠物照片准备已暂停')); };
          const timer = setTimeout(() => { signal.removeEventListener('abort', abort); resolve(); }, 2000);
          if (signal.aborted) abort(); else signal.addEventListener('abort', abort, { once: true });
        });
      }
    }
  }
  throw new Error('本轮已检查的照片中宠物素材还不足，查找进度已保存；再次尝试会继续检查后续照片');
}
