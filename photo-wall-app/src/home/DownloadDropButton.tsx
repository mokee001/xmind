import { BrandLoading } from '../components/BrandLoading';
import React, { useRef, useState } from 'react';
import { Linking, Platform, Pressable, Text } from 'react-native';
import { Asset } from 'expo-asset';
import * as FileSystem from 'expo-file-system/legacy';
import * as MediaLibrary from 'expo-media-library';
import { AppAlert } from '../components/AppDialog';
import { useToast } from '../components/Toast';

export function DownloadDropButton({ source }: { source: number | { uri: string } }) {
  const lock = useRef(false);
  const [busy, setBusy] = useState(false);
  const toast = useToast();
  const save = async () => {
    if (lock.current) return;
    lock.current = true; setBusy(true);
    let temporary: string | undefined;
    try {
      if (Platform.OS === 'web') { toast.show('请在手机 App 中保存到相册'); return; }
      let permission = await MediaLibrary.getPermissionsAsync(true);
      if (!permission.granted && permission.canAskAgain) permission = await MediaLibrary.requestPermissionsAsync(true);
      if (!permission.granted) {
        AppAlert.alert('允许保存照片', '请在系统设置中允许将投屏图片添加到相册。', [
          { text: '取消', style: 'cancel' }, { text: '去设置', onPress: () => Linking.openSettings() },
        ]); return;
      }
      let uri: string;
      if (typeof source === 'number') {
        const asset = await Asset.fromModule(source).downloadAsync();
        uri = asset.localUri || asset.uri;
      } else uri = source.uri;
      if (/^https?:\/\//i.test(uri)) {
        const extension = /\.(png|jpe?g|heic|webp)(?:[?#]|$)/i.exec(uri)?.[1] || 'png';
        temporary = `${FileSystem.cacheDirectory}echo-save-${Date.now()}.${extension}`;
        const result = await FileSystem.downloadAsync(uri, temporary);
        if (result.status < 200 || result.status >= 300) throw new Error('download');
        uri = result.uri;
      }
      await MediaLibrary.saveToLibraryAsync(uri);
      toast.show('已保存到相册');
    } catch { toast.show('保存失败，请检查相册权限、网络和存储空间后重试'); }
    finally {
      if (temporary) await FileSystem.deleteAsync(temporary, { idempotent: true }).catch(() => {});
      lock.current = false; setBusy(false);
    }
  };
  return <Pressable accessibilityRole="button" accessibilityLabel="下载投屏图片到相册" accessibilityState={{ disabled: busy, busy }} disabled={busy} onPress={() => void save()} style={{ padding: 10 }}>
    {busy ? <BrandLoading color="#fff" /> : <Text style={{ color: '#fff', fontSize: 15 }}>下载</Text>}
  </Pressable>;
}
