import { requireOptionalNativeModule } from 'expo-modules-core';
import { Platform } from 'react-native';

const NativeCuration = Platform.OS === 'ios'
  ? requireOptionalNativeModule('LocalPhotoCuration')
  : null;

export function isLocalPhotoCurationAvailable() {
  return Boolean(NativeCuration);
}

/**
 * Local hints for already approved, uploaded assets only. A missing result is
 * retryable (e.g. the original is in iCloud). Never send this payload to the API.
 * @param {string[]} keys Lowercase SHA-256 of the Expo asset IDs.
 * @returns {Promise<Array<{key:string,version:number,taken:number,lat?:number,lon?:number,flags:string[],faces:Array<{model?:string,print:number[],quality:number,box:number[]}>}>>}
 */
export async function reviewMomentKeys(keys) {
  if (!NativeCuration?.reviewMomentKeysAsync || !keys.length) return [];
  const requested = [...new Set(keys.filter(key => /^[a-f0-9]{64}$/.test(key)))];
  const results = [];
  for (let start = 0; start < requested.length; start += 12) {
    results.push(...await NativeCuration.reviewMomentKeysAsync(requested.slice(start, start + 12)));
  }
  return results;
}

/** @param {string[]} keys @returns {Promise<Array<{key:string,version:number}>>} */
export async function visibleMomentKeys(keys) {
  if (!NativeCuration?.visibleMomentKeysAsync || !keys.length) return [];
  return NativeCuration.visibleMomentKeysAsync([...new Set(keys.filter(key => /^[a-f0-9]{64}$/.test(key)))]);
}

/**
 * In-memory portrait only. Do not persist, prefetch or send the result to the server.
 * @param {string} key
 * @param {number} version
 * @param {number[]} box Normalized [left, top, right, bottom] of the upright photo.
 * @returns {Promise<string | null>}
 */
export async function momentPortrait(key, version, box) {
  if (!NativeCuration?.momentPortraitAsync || !/^[a-f0-9]{64}$/.test(key) ||
      !Number.isFinite(version) || !Array.isArray(box) || box.length !== 4 ||
      !box.every(n => Number.isFinite(n) && n >= 0 && n <= 1) ||
      box[0] >= box[2] || box[1] >= box[3]) return null;
  try { return (await NativeCuration.momentPortraitAsync(key, version, box)) ?? null; }
  catch { return null; }
}

/** @returns {Promise<string>} File URL ending in /, deliberately excluded from device backup. */
export async function momentStateDirectory() {
  if (!NativeCuration?.momentStateDirectoryAsync) throw new Error();
  return NativeCuration.momentStateDirectoryAsync();
}

export async function observeLocalPhotoFile(uri) {
  if (!NativeCuration?.observeFileAsync) throw new Error('当前安装包缺少统一选片的照片分析模块');
  return NativeCuration.observeFileAsync(uri);
}

export async function curateLocalPhotos(assetIds, options = {}) {
  if (!NativeCuration) throw new Error('当前安装包不包含设备端照片识别模块');
  return NativeCuration.curateAsync(assetIds, {
    diverse: options.diverse ?? 0,
    minimumScore: options.minimumScore ?? 0.52,
    maximumCandidates: options.maximumCandidates ?? 160,
    textLineLimit: options.textLineLimit ?? 5,
  });
}

/** @param {{sources: string[], filters?: string[], exclude_filters?: string[], automatic?: boolean, deadlineAt?: number}} selection */
export async function generatePetTrial(base, token, progress, selection = { sources: ['all'], filters: [], exclude_filters: [] }) {
  if (!NativeCuration?.generatePetTrialAsync) throw new Error('请安装支持宠物模板的新版 App');
  const subscription = NativeCuration.addListener('onPetTrialProgress', event => progress(event.message));
  try { return await NativeCuration.generatePetTrialAsync(base, token, JSON.stringify(selection)); }
  finally { subscription.remove(); }
}

export async function prepareFirstDisplayPhoto(uri, preserveCameraMetadata = false) {
  if (!NativeCuration?.prepareDisplayPhotoAsync) throw new Error('请安装支持首次投屏加速的新版 App');
  return NativeCuration.prepareDisplayPhotoAsync(uri, preserveCameraMetadata);
}

export async function generateFivePetTrial(base, token, progress, request) {
  if (!NativeCuration?.generateFivePetTrialAsync) throw new Error('请安装支持五宠拼贴的新版 App');
  const subscription = NativeCuration.addListener('onPetTrialProgress', event => progress(event.message));
  try { return await NativeCuration.generateFivePetTrialAsync(base, token, JSON.stringify(request)); }
  finally { subscription.remove(); }
}

export async function generateDailyTemplate(base, token, progress, request, signal) {
  if (!NativeCuration?.generateDailyTemplateAsync) throw new Error('请安装支持日常模板的新版 App');
  if (signal?.aborted) throw new Error('本次投屏已暂停，可稍后继续');
  const subscription = NativeCuration.addListener('onPetTrialProgress', event => progress(event.message));
  const cancel = () => { void NativeCuration.cancelDailyTemplateAsync(); };
  signal?.addEventListener('abort', cancel, { once: true });
  try {
    const result = await NativeCuration.generateDailyTemplateAsync(base, token, JSON.stringify(request));
    if (result?.terminalError) throw Object.assign(new Error(result.terminalError), { code: 'daily_template_terminal' });
    return result;
  }
  finally { subscription.remove(); signal?.removeEventListener('abort', cancel); }
}

export async function renderFirstDisplay(ids, background, font, config) {
  if (!NativeCuration?.renderFirstDisplayAsync) throw new Error('请安装支持提前生成首次画面的新版 App');
  return NativeCuration.renderFirstDisplayAsync(ids, background, font, JSON.stringify(config));
}

export async function firstDisplayAssetIds() {
  if (!NativeCuration?.firstDisplayAssetIdsAsync) throw new Error('请安装支持分类选片的新版 App');
  return NativeCuration.firstDisplayAssetIdsAsync();
}

export async function filterUploadTypes(assetIds) {
  if (!NativeCuration?.filterUploadTypesAsync) throw new Error('请安装支持云端选片的新版 App');
  return NativeCuration.filterUploadTypesAsync(assetIds);
}

export async function reviewUploadPhoto(uri) {
  if (!NativeCuration?.reviewUploadPhotoAsync) throw new Error('请更新 App 后同步照片');
  try { return await NativeCuration.reviewUploadPhotoAsync(uri); }
  catch { throw new Error('照片安全检查暂不可用，请稍后重试'); }
}

export async function isUploadPhotoFile(uri) {
  if (!NativeCuration?.isUploadPhotoFileAsync) throw new Error('请安装支持云端选片的新版 App');
  return NativeCuration.isUploadPhotoFileAsync(uri);
}

// Older installs and non-iOS platforms retain synchronous acknowledged uploads.
export const albumTransfers = NativeCuration?.albumUploadSnapshotAsync ? {
  async snapshot(base, token, client) {
    return JSON.parse(await NativeCuration.albumUploadSnapshotAsync(base, token, client));
  },
  async enqueue(base, token, client, uri, metadata) {
    const result = await NativeCuration.enqueueAlbumUploadAsync(base, token, client, uri, metadata);
    return result === 'queued' || result === 'full' ? result : false;
  },
  finish: ids => NativeCuration.finishAlbumUploadsAsync(ids),
  async exchange(base, token, client, expires, candidates, reserve) {
    if (!NativeCuration.exchangePhotoKitWorkAsync) return [];
    const json = await NativeCuration.exchangePhotoKitWorkAsync(base, token, client, expires, JSON.stringify(candidates), reserve);
    return JSON.parse(json);
  },
  stopExtension: async () => NativeCuration.stopPhotoKitWorkAsync?.(),
  async prune() {
    await NativeCuration.prunePhotoKitWorkAsync?.();
    await NativeCuration.pruneAlbumUploadsAsync();
  },
  async cancel() {
    try { await NativeCuration.stopPhotoKitWorkAsync?.(); }
    finally { await NativeCuration.cancelAlbumUploadsAsync(); }
  },
  begin: () => NativeCuration.beginAlbumSliceAsync(),
  end: () => NativeCuration.endAlbumSliceAsync(),
} : undefined;
