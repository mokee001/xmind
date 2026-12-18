import { Platform } from 'react-native';
import * as SecureStore from 'expo-secure-store';
import type { Binding } from './displayFlow';
export type PreferenceItem = { id: string; kind: 'person' | 'topic' | 'album' | 'collection'; label: string; filters: string[]; count: number; avatar?: string };
export type PhotoPreferences = { version: 2; selected: PreferenceItem[] };
export const defaultPreferences: PhotoPreferences = { version: 2, selected: [] };
export function normalizePreferences(value: any): PhotoPreferences {
  if (value?.version !== 2 || !Array.isArray(value.selected)) return { ...defaultPreferences };
  const seen = new Set<string>();
  return { version: 2, selected: value.selected.filter((item: any) => {
    if (!item || typeof item.id !== 'string' || !['person', 'topic', 'album', 'collection'].includes(item.kind) || typeof item.label !== 'string' || !Array.isArray(item.filters) || (!item.filters.length && !['album', 'collection'].includes(item.kind)) || !item.filters.every((tag: any) => typeof tag === 'string' && tag.length > 0) || seen.has(item.id)) return false;
    seen.add(item.id); return true;
  }).map((item: PreferenceItem) => ({ id: item.id, kind: item.kind, label: item.label, filters: item.filters, count: Number(item.count) || 0 })) };
}
const key = (phone: string) => `echo.photo-preferences.${phone === 'device-local' ? 'device-local' : phone.replace(/\D/g, '') || 'local'}`;
export async function loadPhotoPreferences(phone: string, binding?: Binding): Promise<PhotoPreferences> {
  const text = Platform.OS === 'web' ? window.localStorage.getItem(key(phone)) : await SecureStore.getItemAsync(key(phone));
  if (!text) return { ...defaultPreferences };
  const stored = JSON.parse(text);
  if (binding && (stored.deviceId !== binding.deviceId || stored.owner !== binding.accountToken)) return { ...defaultPreferences };
  return normalizePreferences(stored);
}
export async function savePhotoPreferences(phone: string, value: PhotoPreferences, binding?: Binding) {
  // Persist the local identity only. Never serialize face geometry or the member list.
  const normalized = normalizePreferences(value);
  const selected = normalized.selected.map(item => item.id.startsWith('moment-') ? { ...item, filters: [item.id] } : item);
  const text = JSON.stringify({ ...normalized, selected, ...(binding ? { deviceId: binding.deviceId, owner: binding.accountToken } : {}) });
  // Native credentials stay in secure storage. Web previews never persist a real binding.
  if (Platform.OS === 'web') { if (binding) throw new Error('请在手机上保存照片偏好'); window.localStorage.setItem(key(phone), text); }
  else await SecureStore.setItemAsync(key(phone), text, { keychainAccessible: SecureStore.AFTER_FIRST_UNLOCK_THIS_DEVICE_ONLY });
}
export function preferenceFilters(value: PhotoPreferences) {
  // The existing server treats person_<id> and collection_<id> as hard constraints.
  // Only pass known, soft topic tags. Never send individual photos, identities,
  // guesses or relationships. Explicit source permissions are handled separately.
  const tags = normalizePreferences(value).selected.flatMap(item => {
    if (item.kind === 'person') return ['local_people'];
    if (item.kind !== 'topic') return [];
    if (item.id === 'moment-trips') return ['travel'];
    if (item.id === 'moment-events') return ['group'];
    if (item.id === 'moment-family' || item.id === 'moment-friend') return ['local_people'];
    if (item.id.startsWith('moment-')) return [];
    return item.filters.filter(tag => !/^(person_|collection_|moment[-_])/.test(tag));
  });
  return { filters: [...new Set(tags)] };
}
export function preferenceSummary(value: PhotoPreferences) {
  return value.selected.length ? `已选择 ${value.selected.length} 项` : '自然安排';
}

export function preferredAlbumIds(value: PhotoPreferences) { return normalizePreferences(value).selected.filter(item => item.kind === 'album').map(item => item.id); }
export function preferredCollectionIds(value: PhotoPreferences) { return normalizePreferences(value).selected.filter(item => item.kind === 'collection').map(item => item.id); }
export function preferenceSources(value: PhotoPreferences) {
  const sources = [...preferredAlbumIds(value).map(id => `album:${id}`), ...preferredCollectionIds(value).map(id => `picked:${id}`)].sort();
  return sources.length ? sources : ['all'];
}
