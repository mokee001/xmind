import * as FileSystem from 'expo-file-system/legacy';
import type { PreferenceItem } from './photoPreferences';

export type PickedPhoto = { id: string; uri: string; filename: string; width: number; height: number };
type StoredPhoto = Omit<PickedPhoto, 'uri'>;
const folder = (phone: string, id: string) => {
  if (!/^picked-[a-z0-9-]+$/.test(id)) throw new Error('所选照片记录无效，请重新选择');
  return `${FileSystem.documentDirectory}photo-preferences/${phone === 'device-local' ? 'device-local' : phone.replace(/\D/g, '') || 'local'}/${id}/`;
};

export async function readPickedCollection(phone: string, id: string): Promise<PickedPhoto[]> {
  const directory = folder(phone, id);
  const file = `${directory}photos.json`;
  if (!(await FileSystem.getInfoAsync(file)).exists) throw new Error('所选照片不在这台手机上，请在照片偏好中重新选择');
  const photos: StoredPhoto[] = JSON.parse(await FileSystem.readAsStringAsync(file));
  if (!Array.isArray(photos) || !photos.length || photos.some(photo => !photo.id || !/^[a-zA-Z0-9_-]+\.[a-zA-Z0-9]+$/.test(photo.filename))) throw new Error('所选照片记录不完整，请重新选择');
  return photos.map(photo => ({ ...photo, uri: directory + photo.filename }));
}

// Persist explicit picker exports, including assets outside limited PhotoKit access.
// A fresh immutable scope ensures removed photos cannot leak back from a cached pool.
export async function savePickedCollection(phone: string, photos: PickedPhoto[]): Promise<PreferenceItem> {
  if (!photos.length) throw new Error('请先选择照片');
  const id = `picked-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 10)}`;
  const directory = folder(phone, id);
  await FileSystem.makeDirectoryAsync(directory, { intermediates: true });
  try {
    const records: StoredPhoto[] = [];
    for (const [index, photo] of photos.entries()) {
      if (!photo.uri.startsWith('file:')) throw new Error('照片尚未下载完成，请重新选择');
      const extension = /\.([a-zA-Z0-9]{2,5})(?:\?|$)/.exec(photo.uri)?.[1] || 'jpg';
      const filename = `${index}.${extension}`;
      await FileSystem.copyAsync({ from: photo.uri, to: directory + filename });
      records.push({ id: photo.id, filename, width: photo.width, height: photo.height });
    }
    await FileSystem.writeAsStringAsync(`${directory}photos.json`, JSON.stringify(records));
    return { id, kind: 'collection', label: '从系统分类选择的照片', count: records.length, filters: [] };
  } catch (error) {
    await FileSystem.deleteAsync(directory, { idempotent: true }).catch(() => {});
    throw error;
  }
}

export async function discardPickedCollection(phone: string, id: string) {
  await FileSystem.deleteAsync(folder(phone, id), { idempotent: true });
}
