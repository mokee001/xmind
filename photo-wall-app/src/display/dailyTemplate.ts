import { generateDailyTemplate } from 'local-photo-curation';
import type { Binding } from './displayFlow';
import { api, headers, imageUrl } from './displayApi';
import { preferredAlbumIds, preferredCollectionIds, preferenceFilters, preferenceSources, type PhotoPreferences } from './photoPreferences';
import { selectionContract } from './recognizedContent';
import { syncRecognizedAlbum } from './syncRecognizedAlbum';
import type { DailyTemplateId } from './dailyTemplateModes';

export type { DailyTemplateId } from './dailyTemplateModes';

// A staged template may be present in the app before its dedicated service goes live.
export async function dailyTemplateAvailable(binding: Binding, signal: AbortSignal, template: DailyTemplateId): Promise<boolean> {
  let catalog;
  try {
    catalog = await api(binding.apiBase, '/api/selection/daily-template/catalog', { headers: headers(binding), signal });
  } catch (error: any) {
    if (error?.status === 404 && !signal.aborted) return false;
    throw error;
  }
  return catalog?.contract === 'daily-template-v1' && Array.isArray(catalog.templates)
    && catalog.templates.some((item: any) => item?.id === template && item.available !== false && item.qualified === true);
}

export async function prepareDailyTemplate(binding: Binding, signal: AbortSignal, progress: (text: string) => void,
  phone: string, preferences: PhotoPreferences, template: DailyTemplateId, taskId: string, deadlineAt: number,
  onGeneration?: () => void) {
  if (!await dailyTemplateAvailable(binding, signal, template)) {
    throw new Error('此日常模板暂不可用，请稍后重试');
  }
  if (signal.aborted) throw new Error('本次投屏已暂停，可稍后继续');
  // Reuse resumable, permission-scoped upload and the existing cloud admission.
  await syncRecognizedAlbum(phone, binding, signal, progress, false, false, {
    albumIds: preferredAlbumIds(preferences), collectionIds: preferredCollectionIds(preferences),
    maxPages: 1, maxUploads: 12, pageSize: 24,
  });
  if (signal.aborted) throw new Error('本次投屏已暂停，可稍后继续');
  onGeneration?.();
  const wall = await generateDailyTemplate(binding.apiBase, binding.accountToken, progress, {
    template: 'auto', daily_template: template, task_id: taskId, device_id: binding.deviceId,
    selection_contract: selectionContract, selection_sources: preferenceSources(preferences),
    ...preferenceFilters(preferences), exclude_filters: [], deadlineAt,
  }, signal);
  if (signal.aborted) throw new Error('本次投屏已暂停，可稍后继续');
  if (!wall?.wallId || !wall.imagePath || wall.templateId !== template) throw new Error('模板任务不匹配，请重新生成');
  return { wallId: wall.wallId, uri: imageUrl(binding, wall.imagePath), title: wall.title, templateId: wall.templateId };
}
