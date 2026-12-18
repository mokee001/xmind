import { BrandLoading } from '../components/BrandLoading';
// Development-only visual harness; never requests photos, Bluetooth, SMS or a login session.
import React, { useEffect, useRef, useState } from 'react';
import { Animated, Platform, Pressable, StyleSheet, Text, View, useWindowDimensions } from 'react-native';
import { useFonts } from 'expo-font';
import { useIsFocused } from '@react-navigation/native';
import { createNativeStackNavigator } from '@react-navigation/native-stack';
import { BottomSheet } from '../components/BottomSheet';
import { AlbumPreview } from '../device/AlbumPreview';
import { DeviceNotFound } from '../device/DeviceOnboarding';
import { PhoneLoginEntrance } from './PhoneLoginEntrance';
import { OpeningScene } from './OpeningScene';
import { fonts } from './assets';
import { DURATION } from './timeline';
import { useOpeningPlayer } from './useOpeningPlayer';
import { pushScreenOptions } from '../navigation/options';

const Stack = createNativeStackNavigator<{ Landing: undefined }>();
const noRequest = async () => { throw new Error('动效预览不会发送短信'); };
function Landing({ start }: { start: number }) {
  const active = useIsFocused();
  const time = useRef(new Animated.Value(DURATION)).current;
  return <PhoneLoginEntrance time={time} finished active={active} idleStart={start} request={noRequest} onContinue={() => {}} />;
}
function StillOpening({ at = DURATION, exitAt = 0 }: { at?: number; exitAt?: number }) {
  const time = useRef(new Animated.Value(at)).current;
  const exit = useRef(new Animated.Value(0)).current;
  useEffect(() => { exit.setValue(exitAt); }, [exit, exitAt]);
  const { width, height } = useWindowDimensions();
  return <OpeningScene time={time} initialTime={at} exitProgress={exit} width={width} height={height} finished={at >= DURATION} journey animateIdle={false} onLogin={() => {}} />;
}
function PlayingOpening() {
  const [imageReady, setImageReady] = useState(false);
  const player = useOpeningPlayer(imageReady);
  const { width, height } = useWindowDimensions();
  return <OpeningScene time={player.time} width={width} height={height} finished={player.finished} active={!player.playing} journey animateIdle={false} onReady={() => setImageReady(true)} onLogin={() => player.replay()} />;
}
function AlbumSheet({ emptyDevice = false }: { emptyDevice?: boolean }) {
  const [visible, setVisible] = useState(true);
  return <View style={s.root}>
    <Pressable accessibilityRole="button" onPress={() => setVisible(true)} style={s.reopen}><Text style={s.white}>{emptyDevice ? '打开设备空态' : '打开相册授权浮层'}</Text></Pressable>
    <BottomSheet visible={visible} inline dragFromContent onClose={() => setVisible(false)}>
      <View style={s.sheet}>
        <View style={s.handle} /><Text style={s.title}>{emptyDevice ? '未发现可连接设备' : '开启相册权限'}</Text>
        <Text style={s.subtitle}>{emptyDevice ? '请确认设备已开启配对模式' : '仅使用你授权的照片提前准备首次画面，连接设备即可发送'}</Text>
        {emptyDevice ? <DeviceNotFound onRetry={() => setVisible(false)} /> : <><AlbumPreview active={visible} />
        <Pressable accessibilityRole="button" onPress={() => setVisible(false)} style={s.primary}><Text style={s.primaryText}>开启</Text></Pressable></>}
      </View>
    </BottomSheet>
  </View>;
}
export function MotionPreview() {
  const [ready] = useFonts(fonts);
  if (!ready) return <View style={{ flex: 1, alignItems: 'center', justifyContent: 'center', backgroundColor: '#000' }}><BrandLoading /></View>;
  const query = new URLSearchParams(Platform.OS === 'web' ? window.location.search : '');
  if (query.get('motionPreview') === 'album') return <AlbumSheet />;
  if (query.get('motionPreview') === 'device-empty') return <AlbumSheet emptyDevice />;
  if (query.get('motionPreview') === 'opening-still') {
    const requested = Number(query.get('at') ?? DURATION);
    const exitAt = Number(query.get('exit') ?? 0);
    return <StillOpening at={Number.isFinite(requested) ? Math.max(0, Math.min(DURATION, requested)) : DURATION}
      exitAt={Number.isFinite(exitAt) ? Math.max(0, Math.min(1, exitAt)) : 0} />;
  }
  if (query.get('motionPreview') === 'opening-play') return <PlayingOpening />;
  const start = query.has('seam') ? .98 : 0;
  return <Stack.Navigator screenOptions={pushScreenOptions}>
    <Stack.Screen name="Landing">{() => <Landing start={start} />}</Stack.Screen>
  </Stack.Navigator>;
}
const s = StyleSheet.create({
  root: { flex: 1, backgroundColor: '#000' }, white: { color: '#fff' }, reopen: { padding: 28, marginTop: 80 },
  sheet: { width: '97.5%', maxWidth: 420, height: 406, alignSelf: 'center', marginBottom: 5, backgroundColor: '#141418', borderRadius: 50, overflow: 'hidden', paddingTop: 40, alignItems: 'center' },
  handle: { position: 'absolute', top: 8, width: 33, height: 4, borderRadius: 10, backgroundColor: '#ffffff21' },
  title: { color: '#fff', fontSize: 20, fontWeight: '600', lineHeight: 25 },
  subtitle: { marginTop: 8, paddingHorizontal: 28, color: '#ffffff8f', textAlign: 'center', fontSize: 12, lineHeight: 15 },
  primary: { position: 'absolute', bottom: 36, width: 245, height: 56, backgroundColor: '#fff', borderRadius: 100, justifyContent: 'center', alignItems: 'center' },
  primaryText: { fontSize: 16, color: '#000' },
});
