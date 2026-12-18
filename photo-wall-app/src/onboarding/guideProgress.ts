import { Platform, Settings } from 'react-native';
import * as FileSystem from 'expo-file-system/legacy';
export type GuideStep = 'Welcome' | 'Photos' | 'Device';
const key = 'echo.guide-progress.v1';
const path = `${FileSystem.documentDirectory}guide-progress.json`;
const completedKey = 'echo.guide-completed.v1';
const completedPath = `${FileSystem.documentDirectory}guide-completed.json`;

// Installation-local state, deliberately independent of login/Keychain state.
// Legacy installs without this marker must complete the guide once.
export async function isGuideCompleted(): Promise<boolean> {
  if (Platform.OS === 'ios') return Settings.get(completedKey) === true;
  if (Platform.OS === 'web') return window.localStorage.getItem(completedKey) === 'true';
  return (await FileSystem.getInfoAsync(completedPath)).exists &&
    await FileSystem.readAsStringAsync(completedPath) === 'true';
}
async function saveGuideCompleted(completed: boolean): Promise<void> {
  if (Platform.OS === 'ios') { Settings.set({ [completedKey]: completed }); return; }
  if (Platform.OS === 'web') { window.localStorage.setItem(completedKey, String(completed)); return; }
  await FileSystem.writeAsStringAsync(completedPath, String(completed));
}
export async function completeGuide(): Promise<void> {
  await saveGuideProgress(null);
  await saveGuideCompleted(true);
}
export async function resetGuide(): Promise<void> {
  await saveGuideCompleted(false);
  await saveGuideProgress(null);
}
export function validGuideStep(value: unknown): GuideStep | null {
  return value === 'Welcome' ? 'Photos' : value === 'Photos' || value === 'Device' ? value : null;
}
export async function readGuideProgress(): Promise<GuideStep | null> {
  if (Platform.OS === 'ios') return validGuideStep(Settings.get(key));
  if (Platform.OS === 'web') return validGuideStep(window.localStorage.getItem(key));
  return (await FileSystem.getInfoAsync(path)).exists ? validGuideStep(JSON.parse(await FileSystem.readAsStringAsync(path))) : null;
}
export async function saveGuideProgress(step: GuideStep | null): Promise<void> {
  // UserDefaults survives the process restart iOS may perform after permission changes.
  if (Platform.OS === 'ios') { Settings.set({ [key]: step || '', ...(!step ? { 'echo.guide-awaiting-photos': false } : {}) }); return; }
  if (Platform.OS === 'web') { if (step) window.localStorage.setItem(key, step); else window.localStorage.removeItem(key); return; }
  await FileSystem.writeAsStringAsync(path, JSON.stringify(step));
}
export function hasPhotoAccess(permission: { granted: boolean; accessPrivileges?: string }): boolean {
  return permission.granted || permission.accessPrivileges === 'limited' || permission.accessPrivileges === 'all';
}
