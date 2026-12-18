import { Platform } from 'react-native';
import * as SecureStore from 'expo-secure-store';
import * as FileSystem from 'expo-file-system/legacy';
export type Profile = { nickname: string; avatar?: string };
const key = (phone: string) => `echo.profile.${phone === 'device-local' ? 'device-local' : phone.replace(/\D/g, '') || 'local'}`;
export async function loadProfile(phone: string): Promise<Profile | null> {
  const text = Platform.OS === 'web' ? window.localStorage.getItem(key(phone)) : await SecureStore.getItemAsync(key(phone));
  if (!text) return null;
  const profile: Profile = JSON.parse(text);
  if (profile.avatar?.startsWith('file://') && Platform.OS !== 'web') {
    const filename = profile.avatar.split('/profile-avatars/')[1];
    const uri = filename && !filename.includes('/') ? `${FileSystem.documentDirectory}profile-avatars/${filename}` : profile.avatar;
    profile.avatar = (await FileSystem.getInfoAsync(uri)).exists ? uri : undefined;
  }
  return profile;
}
export async function saveProfile(phone: string, profile: Profile) {
  const value = JSON.stringify(profile);
  if (Platform.OS === 'web') window.localStorage.setItem(key(phone), value);
  else await SecureStore.setItemAsync(key(phone), value, { keychainAccessible: SecureStore.AFTER_FIRST_UNLOCK_THIS_DEVICE_ONLY });
}
export async function keepAvatar(uri: string, base64?: string | null) {
  if (Platform.OS === 'web') {
    if (!base64) throw new Error('无法读取头像，请换一张照片重试');
    return `data:image/jpeg;base64,${base64}`;
  }
  const directory = `${FileSystem.documentDirectory}profile-avatars/`;
  await FileSystem.makeDirectoryAsync(directory, { intermediates: true });
  const path = `${directory}${Date.now()}-${Math.random().toString(36).slice(2)}.jpg`;
  await FileSystem.copyAsync({ from: uri, to: path });
  return path;
}
