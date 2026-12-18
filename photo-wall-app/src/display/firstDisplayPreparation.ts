import { selectFirstPhotos, hasFirstPhotoDiversity, type FirstCandidate } from './firstDisplaySelection';
import { newTimingId, timingNow } from './displayTiming';
import { AppState, Platform } from 'react-native';
import * as MediaLibrary from 'expo-media-library';
import * as FileSystem from 'expo-file-system/legacy';
import { Asset } from 'expo-asset';
import { curateLocalPhotos, renderFirstDisplay, firstDisplayAssetIds, reviewUploadPhoto } from '../../modules/local-photo-curation';
import { withReviewedPhoto, photoReviewPolicy } from '../photoReview.cjs';

type Prepared = { version: 3; reviewPolicy: string; versions: Record<string, number>; uri: string; ids: string[]; createdAt: number; timing?: { id: string; selectionMs: number; renderMs: number; totalMs: number } };
const jobs = new Map<string, Promise<Prepared>>();
const epochs = new Map<string, number>();
const directory = (phone: string) => `${FileSystem.cacheDirectory}first-display-${encodeURIComponent(phone)}/`;
const authorized = (p: MediaLibrary.PermissionResponse) => p.granted || p.accessPrivileges === 'limited';
export function cancelFirstDisplayPreparation(phone: string) { epochs.set(phone, (epochs.get(phone) || 0)+1); jobs.delete(phone); }

async function valid(result: Prepared) {
  if (result.version !== 3 || result.reviewPolicy !== photoReviewPolicy || !result.versions || Date.now()-result.createdAt > 86400000 || result.ids.length !== 8 || !(await FileSystem.getInfoAsync(result.uri)).exists) return false;
  if (!authorized(await MediaLibrary.getPermissionsAsync(false, ['photo']))) return false;
  try { for (const id of result.ids) { const asset = await MediaLibrary.getAssetInfoAsync(id, { shouldDownloadFromNetwork: false }); if ((asset.modificationTime || asset.creationTime || 0) !== result.versions[id]) return false; } return true; } catch { return false; }
}
export async function prepareFirstDisplay(phone: string, progress: (text: string) => void = () => {}): Promise<Prepared> {
  if (Platform.OS !== 'ios') throw new Error('请在 iPhone 上准备首次画面');
  if (!authorized(await MediaLibrary.getPermissionsAsync(false, ['photo']))) throw new Error('请先开启照片访问权限');
  const existing = jobs.get(phone); if (existing) return existing;
  const epoch = epochs.get(phone) || 0;
  const check = () => { if ((epochs.get(phone) || 0) !== epoch || AppState.currentState !== 'active') throw new Error('首次画面准备已暂停，返回 App 后继续'); };
  const job = (async () => {
    const dir = directory(phone); const manifest = `${dir}ready.json`;
    if ((await FileSystem.getInfoAsync(manifest)).exists) {
      try { const saved = JSON.parse(await FileSystem.readAsStringAsync(manifest)); if (await valid(saved)) { check(); return saved as Prepared; } } catch { /* Rebuild stale preparation. */ }
    }
    check();
    await FileSystem.deleteAsync(dir, { idempotent: true });
    await FileSystem.makeDirectoryAsync(dir, { intermediates: true });
    const started = timingNow();
    const preparationId = newTimingId();
    const candidates: FirstCandidate[] = [];
    const reviewedFiles = new Map<string, string>();
    const versions: Record<string, number> = {};
    const sampledIds: string[] = await firstDisplayAssetIds();
    for (let offset = 0; offset < sampledIds.length; offset += 24) {
      check(); progress('正在提前准备首次画面：挑选照片…');
      const result = await curateLocalPhotos(sampledIds.slice(offset, offset + 24), { maximumCandidates: 24, diverse: 1 });
      for (const item of result.candidates || []) {
        if (candidates.some(c => c.id === item.id)) continue;
        check();
        let asset: MediaLibrary.AssetInfo;
        try { asset = await MediaLibrary.getAssetInfoAsync(item.id, { shouldDownloadFromNetwork: false }); }
        catch { continue; } // Deleted/revoked individual assets are not candidates.
        const source = asset.localUri || asset.uri;
        if (!source?.startsWith('file:')) continue;
        const accepted = await withReviewedPhoto(source, { review: reviewUploadPhoto,
          active: () => (epochs.get(phone) || 0) === epoch && AppState.currentState === 'active',
          upload: async (uri: string) => {
            const saved = `${dir}reviewed-${candidates.length}.jpg`;
            await FileSystem.copyAsync({ from: uri, to: saved }); reviewedFiles.set(item.id, saved); return true;
          }, remove: (uri: string) => FileSystem.deleteAsync(uri, { idempotent: true }).catch(() => {}) });
        if (accepted === true) { versions[item.id] = asset.modificationTime || asset.creationTime || 0; candidates.push({ ...item, category: item.category || 'other' }); }
      }
      if (hasFirstPhotoDiversity(candidates)) break;
    }
    check();
    const ids = selectFirstPhotos(candidates).map(item => item.id);
    if (ids.length < 8) throw new Error('本机可用且不重复的合格照片不足八张，请增加授权照片后重试');
    const selectionMs = Math.round(timingNow() - started);
    const renderStarted = timingNow();
    progress('正在提前生成首次投屏画面…');
    const background = Asset.fromModule(require('../../assets/first-display/bg.png'));
    const font = Asset.fromModule(require('../../assets/first-display/momo-zhuanji-handwriting-4.0.ttf'));
    await Promise.all([background.downloadAsync(), font.downloadAsync()]); check();
    const temporary = await renderFirstDisplay(ids.map(id => reviewedFiles.get(id)!), background.localUri, font.localUri, require('../../assets/first-display/template.json'));
    try {
      check();
      const uri = `${dir}wall.jpg`;
      await FileSystem.copyAsync({ from: temporary, to: uri });
      const result: Prepared = { version: 3, reviewPolicy: photoReviewPolicy, versions, uri, ids, createdAt: Date.now(), timing: { id: preparationId, selectionMs, renderMs: Math.round(timingNow() - renderStarted), totalMs: Math.round(timingNow() - started) } };
      if (!await valid(result)) throw new Error('照片授权或可用范围已变化，请重新准备');
      await FileSystem.writeAsStringAsync(manifest, JSON.stringify(result));
      progress('首次画面已准备好，连接设备后即可发送'); return result;
    } finally {
      await FileSystem.deleteAsync(temporary, { idempotent: true });
      await Promise.all([...reviewedFiles.values()].map(uri => FileSystem.deleteAsync(uri, { idempotent: true }).catch(() => {})));
    }
  })();
  jobs.set(phone, job);
  try { return await job; } finally { if (jobs.get(phone) === job) jobs.delete(phone); }
}
