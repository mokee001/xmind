import type { CatalogPhoto } from './momentGroups';
import { api } from './displayApi';
import type { Binding } from './displayFlow';
import type { PreferenceItem } from './photoPreferences';
export const selectionContract = 'unified-recollections-v1';
type RecognitionAccount = Pick<Binding, 'apiBase' | 'accountToken'>;
export type RecognizedContent = { catalog?: CatalogPhoto[]; total: number; syncProgress?: { uploaded: number; pendingAnalysis: number }; peopleAvailable: boolean; people: PreferenceItem[]; topics: PreferenceItem[] };
function safeCover(cover: unknown, base: string): string | undefined {
  if (typeof cover !== 'string') return;
  try { const url = new URL(cover, base); if (url.origin === new URL(base).origin && url.pathname.startsWith('/api/selection/thumb/')) return url.toString(); } catch {}
}
export function parseRecognizedContent(data: any, base: string): RecognizedContent {
  if (!Array.isArray(data?.people) || !Array.isArray(data?.albums) || typeof data.peopleAvailable !== 'boolean') throw new Error('识别结果不完整，请重试');
  const people: PreferenceItem[] = data.people.filter((p: any) => typeof p.id === 'string' && p.id).map((p: any, index: number) => {
    let avatar: string | undefined;
    if (typeof p.cover === 'string') { const url = new URL(p.cover, base); if (url.origin === new URL(base).origin && url.pathname.startsWith('/api/selection/thumb/')) avatar = url.toString(); }
    return { id: `person-${p.id}`, kind: 'person', label: p.label || p.title || `人物 ${index + 1}`, count: Number(p.count) || 0, filters: [p.id], avatar };
  });
  const topics: PreferenceItem[] = (Array.isArray(data.categories) ? data.categories : data.albums).filter((a: any) => typeof a.id === 'string' && a.id && Array.isArray(a.filter) && a.filter.length && a.filter.every((tag: any) => typeof tag === 'string')).map((a: any) => ({ id: `cloud-${a.id}`, kind: 'topic', label: String(a.label || '精选回忆'), count: Number(a.count) || 0, filters: a.filter, avatar: safeCover(a.cover, base) }));
  const report = data.syncProgress;
  const syncProgress = report && Number.isSafeInteger(report.uploaded) && report.uploaded >= 0 && Number.isSafeInteger(report.pendingAnalysis) && report.pendingAnalysis >= 0
    ? { uploaded: report.uploaded, pendingAnalysis: report.pendingAnalysis } : undefined;
  const catalog: CatalogPhoto[] | undefined = data.deviceCatalog?.version === 1 && Array.isArray(data.deviceCatalog.photos)
    ? data.deviceCatalog.photos.flatMap((p: any) => {
      const cover = safeCover(p?.cover, base);
      if (!cover || !/^[a-f0-9]{64}$/.test(p.key) || !/^[a-f0-9]{64}$/.test(p.sha) || !cover.endsWith('/' + p.sha)
        || !Number.isFinite(p.version) || !Array.isArray(p.categories) || !Array.isArray(p.people)) return [];
      return [{ key: p.key, sha: p.sha, cover, taken: Number(p.taken) || 0, version: p.version,
        categories: p.categories, people: p.people.filter((id: unknown) => typeof id === 'string' && /^person_[a-f0-9]+$/.test(id)) }];
    }) : undefined;
  return { catalog, syncProgress, total: Number(data.total) || 0, peopleAvailable: data.peopleAvailable, people: data.peopleAvailable ? people.sort((a, b) => b.count - a.count) : [], topics };
}
export async function readRecognizedContent(binding: RecognitionAccount, signal?: AbortSignal, sourceClientId?: string) {
  const data = await api(binding.apiBase, '/api/selection/content', { method: 'POST', headers: { 'X-Account-Token': binding.accountToken, 'Content-Type': 'application/json' }, body: JSON.stringify({ sources: ['all'], sourceClientId }), signal });
  return parseRecognizedContent(data, binding.apiBase);
}
