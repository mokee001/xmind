import { Platform } from 'react-native';
import * as FileSystem from 'expo-file-system/legacy';
import type { Drop } from './HomeScreen';
import { DEVICE_LOCAL } from '../login/loginSession';
export type LocalHistory = { records: Drop[]; likes: string[] };
const key = (account: string) => `echo-history-${encodeURIComponent(account || DEVICE_LOCAL)}`;
const queue = new Map<string, Promise<unknown>>();
export function combineHistory(target: LocalHistory, source: LocalHistory): LocalHistory {
  const records = [...new Map([...source.records, ...target.records].map(record => [record.id, record])).values()].sort((a, b) => Date.parse(a.date) - Date.parse(b.date));
  return { records, likes: [...new Set([...target.likes, ...source.likes])] };
}
export async function readHistory(account: string): Promise<LocalHistory> {
  await queue.get(key(account))?.catch(() => {});
  return read(account);
}
async function read(account: string): Promise<LocalHistory> {
  const path = `${FileSystem.documentDirectory}${key(account)}.json`;
  const raw = Platform.OS === 'web' ? window.localStorage.getItem(key(account)) : (await FileSystem.getInfoAsync(path)).exists ? await FileSystem.readAsStringAsync(path) : null;
  if (!raw) return { records: [], likes: [] };
  const value = JSON.parse(raw);
  if (!Array.isArray(value.records) || !Array.isArray(value.likes)) throw new Error('投屏记录读取失败');
  return value;
}
function update(account: string, transform: (value: LocalHistory) => LocalHistory) {
  const id = key(account);
  const operation = (queue.get(id) || Promise.resolve()).catch(() => {}).then(async () => {
    const value = transform(await read(account));
    const raw = JSON.stringify(value);
    if (Platform.OS === 'web') window.localStorage.setItem(id, raw);
    else await FileSystem.writeAsStringAsync(`${FileSystem.documentDirectory}${id}.json`, raw);
    return value;
  });
  queue.set(id, operation);
  return operation;
}
export const archiveRecords = (account: string, records: Drop[]) => update(account, current => combineHistory(current, { records, likes: records.filter(item => item.liked).map(item => item.id) }));
export const storeLikes = (account: string, likes: string[]) => update(account, current => ({ ...current, likes }));
// Copy only confirmed history/favourites. Never copy credentials, pending tasks or ownership.
export async function mergeGuestHistory(account: string) {
  const guest = await readHistory(DEVICE_LOCAL);
  return update(account, current => combineHistory(current, guest));
}

export const clearGuestHistory = () => update(DEVICE_LOCAL, () => ({ records: [], likes: [] }));
