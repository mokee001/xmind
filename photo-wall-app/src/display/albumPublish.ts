import * as MediaLibrary from 'expo-media-library';
import { generateFivePetTrial, generatePetTrial } from 'local-photo-curation';
import type { createDisplayTiming } from './displayTiming';
import { defaultPreferences, PhotoPreferences, preferenceFilters, preferenceSources, preferredAlbumIds, preferredCollectionIds } from './photoPreferences';
import type { DisplayPhase } from './displayStatus';
import { Platform } from 'react-native';
import { syncRecognizedAlbum } from './syncRecognizedAlbum';
import { selectionContract } from './recognizedContent';
import type { Binding } from './displayFlow';
import { api, headers, imageUrl } from './displayApi';

const petDropCandidateTarget = 5;
const petDropBatchLimit = 6;
const petScanVersion = 'complete-v1';

export function selectAlbumTemplate(catalog: any): string {
  if (!Array.isArray(catalog?.templates)) throw new Error('服务没有返回可用模板，请稍后重试');
  const template = catalog.templates.find((item: any) =>
    item.id === 'template_1' && item.qualified === true && item.height > item.width);
  if (!template) throw new Error('模板一暂不可用，请稍后重试');
  return template.id;
}

export async function prepareAlbumWall(binding: Binding, signal: AbortSignal, progress: (message: string) => void, onPhase: (phase: DisplayPhase) => void = () => {}, preferences: PhotoPreferences = defaultPreferences, phone = '', firstDisplay = false, timing?: ReturnType<typeof createDisplayTiming>, selection: { deadlineAt?: number; previousTemplate?: string; requestedTemplate?: 'template_1'; requireFivePet?: boolean; chooseGeneral?: boolean } = {}) {
  const measure = <T,>(event: string, work: () => Promise<T>) => timing ? timing.measure(event, work) : work();
  if (Platform.OS !== 'ios') throw new Error('请在 iPhone 上读取相册并投屏');
  selectAlbumTemplate(await api(binding.apiBase, '/api/templates', { headers: headers(binding), signal }));
  const effectivePreferences = firstDisplay || selection.requestedTemplate === 'template_1' ? defaultPreferences : preferences;
  const albumIds = preferredAlbumIds(effectivePreferences);
  const collectionIds = preferredCollectionIds(effectivePreferences);
  const payload = { template: firstDisplay || selection.requestedTemplate ? 'template_1' : 'auto', title: '我的一天', device_id: binding.deviceId, ...preferenceFilters(effectivePreferences), exclude_filters: [], selection_contract: selectionContract, selection_sources: preferenceSources(effectivePreferences) };
  const requestHeaders = { ...headers(binding), 'Content-Type': 'application/json', 'X-Selection-Contract': selectionContract, 'X-Echo-Native-Renderer': 'five-pet-0.3.0', ...(selection.requireFivePet ? { 'X-Echo-Requested-Template': 'pets.five_pet_collage' } : {}), ...(timing ? { 'X-Echo-Trace-Id': timing.id } : {}) };
  // A recent-only check or reaching the upload budget cannot confirm exhaustion.
  let scanComplete = false;
  const readiness = () => api(binding.apiBase, '/api/selection/readiness', {
    method: 'POST', body: JSON.stringify(payload), signal,
    headers: selection.requireFivePet && scanComplete
      ? { ...requestHeaders, 'X-Echo-Pet-Scan': petScanVersion } : requestHeaders,
  });
  if (!collectionIds.length || albumIds.length) {
    const permission = await MediaLibrary.getPermissionsAsync(false, ['photo']);
    if (!permission.granted && permission.accessPrivileges !== 'limited') throw new Error('请先开启照片访问权限');
  }
  // Only template admission and explicit source scopes can gate a Drop. Local classification is optional.
  let ready: any;
  try { ready = await measure('cached_readiness', readiness); }
  catch (error: any) { if (signal.aborted || error.status !== 409) throw error; }
  // Freshness is separate from readiness. A small bounded head upload must not turn
  // a usable cloud library into a full-album blocking sync on every Drop.
  if (!firstDisplay && !collectionIds.length && !albumIds.length) {
    const refresh = new AbortController();
    const cancel = () => refresh.abort();
    signal.addEventListener('abort', cancel, { once: true });
    if (signal.aborted) cancel();
    const timer = setTimeout(cancel, 12000);
    try {
      await measure('album_freshness', () => syncRecognizedAlbum(phone, binding, refresh.signal, progress, false, false,
        { maxPages: 1, maxUploads: 3, pageSize: 60, recentOnly: true }));
      ready = await readiness();
    } catch (error: any) {
      if (signal.aborted || [401, 403].includes(error?.status) || /权限|授权/.test(String(error?.message))) throw error;
      // Reuse only previously confirmed readiness. Normal admission below still
      // blocks generation if the cached library is insufficient.
      await timing?.mark('album_freshness_deferred');
    } finally { clearTimeout(timer); signal.removeEventListener('abort', cancel); }
  }
  const petCandidateCount = () => {
    const count = ready?.contract === selectionContract ? ready.match?.petCount : undefined;
    return Number.isSafeInteger(count) && count >= 0 ? count as number : undefined;
  };
  const hasEnoughPetCandidates = () => {
    if (ready?.ready !== true || ready.template !== 'pets.five_pet_collage' || ready.renderer !== 'native-five-pet') return false;
    const count = petCandidateCount();
    if (count === undefined || count === 0) return false;
    return count >= petDropCandidateTarget || (scanComplete && ready.currentRevisionComplete === true
      && ready.stage === 'ready' && ready.code === 'pet_candidates_exhausted'
      && ready.petScanVersion === petScanVersion && ready.action === 'generate');
  };
  if (selection.requireFivePet && !hasEnoughPetCandidates()) {
    onPhase('syncing');
    for (let batch = 0; batch < petDropBatchLimit && !hasEnoughPetCandidates(); batch++) {
      const count = petCandidateCount();
      progress(count === undefined ? '正在同步并识别宠物照片…' : `已找到 ${count} 张宠物候选，正在补传照片…`);
      scanComplete = await measure('album_sync', () => syncRecognizedAlbum(phone, binding, signal, progress, false, false,
        { albumIds, collectionIds, maxPages: 1, maxUploads: 12, pageSize: 24, requireConfirmedScan: true }));
      ready = await readiness();
      if (scanComplete) break;
    }
  } else if (ready?.contract !== selectionContract || ready?.ready !== true) {
    onPhase('syncing');
    await measure('album_sync', () => syncRecognizedAlbum(phone, binding, signal, progress, false, firstDisplay, { albumIds, collectionIds }));
    ready = await readiness();
  } else await timing?.mark('album_sync_skipped_ready');
  // Cloud indexing can finish after the upload response. Poll without re-uploading.
  for (let attempt = 0; ready?.contract === selectionContract &&
    (firstDisplay && !ready.ready && attempt < 8 ||
      selection.requireFivePet && !hasEnoughPetCandidates() && attempt < 12); attempt++) {
    progress(firstDisplay ? '首批照片已同步，正在整理首次画面…' : '照片已同步，云端正在筛选宠物照片…');
    await new Promise<void>((resolve, reject) => {
      const abort = () => { clearTimeout(timer); reject(new Error('投屏已暂停')); };
      const timer = setTimeout(() => { signal.removeEventListener('abort', abort); resolve(); }, firstDisplay ? 2000 : 3000);
      if (signal.aborted) abort(); else signal.addEventListener('abort', abort, { once: true });
    });
    ready = await readiness();
  }
  if (selection.requireFivePet && ready?.contract === selectionContract && !hasEnoughPetCandidates()) {
    const count = petCandidateCount();
    if (ready.code === 'pet_renderer_unavailable') throw new Error('宠物模板服务暂不可用，请稍后重试');
    if (ready.stage === 'failed') throw new Error('照片识别本次未完成，请重试；已同步的照片会保留');
    if (count === undefined || ready.currentRevisionComplete !== true) {
      throw new Error('宠物照片尚未识别完成，请稍后重试；已同步的照片会保留');
    }
    if (count >= petDropCandidateTarget) throw new Error('云端五宠拼贴暂未就绪，请稍后重试');
    // Upload completion does not establish recognition completion. Only a
    // confirmed current cloud revision may establish an insufficient count.
    const next = !scanComplete ? '重试可继续补传'
      : albumIds.length || collectionIds.length ? '可扩大已选照片范围后重试'
      : '可添加更多宠物照片后重试';
    throw new Error(`已整理的照片中有 ${count} 张宠物候选，需要至少 ${petDropCandidateTarget} 张。${next}`);
  }
  if (ready?.contract !== selectionContract || ready.ready !== true) throw new Error(ready?.reason || '照片正在识别整理中，请稍后再更新投屏');
  if (!firstDisplay && !selection.requestedTemplate && ready.matchingVersion !== 'photo-fit-v1') throw new Error('云端自动模板匹配尚未更新，请稍后重试');
  if (selection.requestedTemplate) ready = { ...ready, template: 'template_1', renderer: 'cloud' };
  if (!firstDisplay && ready.template === 'pets.five_pet_collage' && ready.renderer === 'native-five-pet') {
    await timing?.mark('template_matched', { templateId: ready.template, petCandidateCount: petCandidateCount() });
    onPhase('generating');
    const generated = await measure('pet_generation', async () => {
      const result = await generateFivePetTrial(
        binding.apiBase, binding.accountToken, progress, { ...payload, deadlineAt: selection.deadlineAt },
      );
      const failure = result?.petFailure;
      if (failure || !result?.wallId || !result.imagePath || result.selectedCount === '0') {
        const petReason = failure === 'no_eligible' || failure === 'pending' || failure === 'analysis_failed'
          ? failure : 'invalid_plan';
        await timing?.mark('pet_selection_failed', { templateId: ready.template, petReason });
        const code = petReason === 'no_eligible' ? 'pet_no_eligible' : 'pet_analysis';
        throw Object.assign(new Error(code), { code });
      }
      const selectedCount = Number(result.selectedCount);
      if (Number.isInteger(selectedCount) && selectedCount >= 1 && selectedCount <= 5) {
        await timing?.mark('pet_selection_confirmed', { templateId: ready.template, selectedCount });
      }
      return result;
    });
    if (signal.aborted) throw new Error('投屏准备已暂停');
    return { wallId: generated.wallId, uri: imageUrl(binding, generated.imagePath),
      title: generated.title, templateId: generated.templateId };
  }
  // Both templates must pass their own admission. Never make unsuitable photos
  // eligible just to increase variety. A repeat request keeps this task's seed.
  if (!firstDisplay && ready.template === 'pets.blue-sky-green-field' &&
      (selection.previousTemplate === 'pets.blue-sky-green-field' ||
       (!selection.previousTemplate && (selection.chooseGeneral ?? (parseInt((timing?.id || '0').slice(-1), 36) % 2 === 1))))) {
    const general = await api(binding.apiBase, '/api/selection/readiness', {
      method: 'POST', headers: requestHeaders, body: JSON.stringify({ ...payload, template: 'template_1' }), signal,
    });
    if (general.contract === selectionContract && general.ready === true) ready = { ...general, template: 'template_1', renderer: 'cloud' };
  }
  if (!firstDisplay && ['template_1', 'pets.blue-sky-green-field'].includes(ready.template)) await timing?.mark('template_matched', { templateId: ready.template });
  if (!firstDisplay && ready.template === 'pets.blue-sky-green-field' && ready.renderer === 'native-pet') {
    onPhase('generating'); progress('正在按宠物照片匹配画面…');
    try {
      const generated = await measure('pet_generation', () => generatePetTrial(binding.apiBase, binding.accountToken, progress, {
        automatic: true, ...(selection.deadlineAt ? { deadlineAt: selection.deadlineAt } : {}), sources: payload.selection_sources, filters: payload.filters, exclude_filters: payload.exclude_filters,
      }));
      if (signal.aborted) throw new Error('投屏准备已暂停');
      if (generated.unsuitable !== 'true') return { wallId: generated.wallId, uri: imageUrl(binding, generated.imagePath), title: generated.title, templateId: 'pets.blue-sky-green-field' };
    } catch (error) {
      // Automatic matching may recover with the same photos in a general collage.
      // Cancellation and the overall deadline must never start another generation.
      if (signal.aborted || (selection.deadlineAt && Date.now() >= selection.deadlineAt)) throw error;
      await timing?.mark('pet_generation_fallback');
    }
    progress('这组照片更适合综合拼贴，正在调整画面…');
    payload.template = 'template_1';
    const fallback = await api(binding.apiBase, '/api/selection/readiness', { method: 'POST', headers: requestHeaders, body: JSON.stringify(payload), signal });
    if (fallback.contract !== selectionContract || fallback.ready !== true) throw new Error(fallback.reason || '当前照片暂不满足模板要求');
    ready = { ...fallback, template: 'template_1', renderer: 'cloud' };
  }
  if (!firstDisplay && (ready.template !== 'template_1' || ready.renderer !== 'cloud')) throw new Error('云端返回了尚未支持的模板');
  payload.template = 'template_1';
  onPhase('generating'); progress(firstDisplay ? '正在生成首次投屏画面…' : '正在按照片偏好生成画面…');
  const wall = await measure('cloud_generation', () => api(binding.apiBase, '/api/generate', {
    method: 'POST', headers: requestHeaders, body: JSON.stringify(payload), signal,
  }, 120000));
  if (wall.template && wall.template !== payload.template) throw new Error('云端返回了尚未支持的模板');
  if (!wall.wall_id || !wall.image_url) throw new Error('服务没有返回可投屏的画面');
  return { wallId: String(wall.wall_id), uri: imageUrl(binding, wall.image_url), title: String(wall.title || '我的一天'), templateId: 'template_1' };
}
