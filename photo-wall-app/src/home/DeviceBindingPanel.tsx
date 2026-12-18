import { BrandLoading } from '../components/BrandLoading';
import { AppDialog } from '../components/AppDialog';
import React, { useRef, useState } from 'react';
import { Pressable, StyleSheet, Text, View } from 'react-native';
import { Image } from 'expo-image';
export function DeviceBindingPanel({ onCheck, name, busy, error, onConnect, onRefresh, onUnbind }: { onCheck?: () => void; name?: string; busy: boolean; error?: string; onConnect: () => void; onRefresh?: () => void; onUnbind?: () => Promise<void> }) {
  const [confirming, setConfirming] = useState(false);
  const submitting = useRef(false);
  const confirm = async () => {
    if (submitting.current || busy || !onUnbind) return;
    submitting.current = true;
    try { await onUnbind(); setConfirming(false); } catch { /* Parent presents the shared error toast. */ }
    finally { submitting.current = false; }
  };
  return <View style={s.root}>
    <Text style={s.title}>设备绑定</Text>
    <Text style={s.subtitle}>{name ? '更换账号或转交设备前，请先解绑' : '连接设备，将照片投到屏幕上'}</Text>
    <Image source={require('../../assets/device/echo-device-rotation.gif')} contentFit="contain" style={s.device} />
    <Text style={s.name}>{name || '还没有绑定设备'}</Text>
    {!!name && !error && <Pressable accessibilityRole="button" disabled={busy} onPress={onCheck} style={{ position: 'absolute', top: 252, padding: 10 }}><Text style={{ color: '#bbb', fontSize: 13 }}>检查设备连接 ›</Text></Pressable>}
    {!!error && <Pressable disabled={busy} onPress={onRefresh} style={s.error}><Text numberOfLines={2} style={s.errorText}>{error} · 点击重试</Text></Pressable>}
    <Pressable accessibilityRole="button" accessibilityState={{ disabled: busy || (!!name && !onUnbind), busy }} disabled={busy || (!!name && !onUnbind)} onPress={() => name ? setConfirming(true) : onConnect()} style={s.button}>{busy ? <BrandLoading color="#000" /> : <Text style={s.buttonText}>{name ? '解绑设备' : '连接设备'}</Text>}</Pressable>
    <AppDialog visible={confirming} title="解绑须知" message="解绑后本账号将停止这台设备的照片同步。设备联网收到指令后需重新配网，屏幕会暂时保留原画面" busy={busy} onClose={() => { if (!busy) setConfirming(false); }} actions={[
      { text: '取消', style: 'cancel', onPress: () => setConfirming(false) },
      { text: '解绑', style: 'destructive', onPress: confirm },
    ]} />
  </View>;
}
const s = StyleSheet.create({
  root: { height: 350, alignItems: 'center' }, title: { position: 'absolute', top: 20, fontSize: 20, fontWeight: '600', color: '#fff' }, subtitle: { position: 'absolute', top: 53, color: '#ffffff8f', fontSize: 12, textAlign: 'center' },
  device: { position: 'absolute', top: 80, width: 147, height: 147, transform: [{ scale: 1.1583 }] }, name: { position: 'absolute', top: 231, fontSize: 14, fontFamily: 'ClashRegular', color: '#fff' },
  error: { position: 'absolute', top: 256, width: '90%' }, errorText: { color: '#aaa', fontSize: 11, textAlign: 'center' },
  button: { position: 'absolute', top: 294, width: 245, maxWidth: '90%', height: 56, borderRadius: 100, backgroundColor: '#fff', alignItems: 'center', justifyContent: 'center' }, buttonText: { fontSize: 16, color: '#000', fontWeight: '500' },
});
