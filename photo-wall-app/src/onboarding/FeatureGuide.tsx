import { BrandLoading } from '../components/BrandLoading';
import { maintainAlbum } from '../display/albumMaintenance';
import { prepareFirstDisplay } from '../display/firstDisplayPreparation';
import { DEVICE_LOCAL } from '../login/loginSession';
import { AppAlert } from '../components/AppDialog';
import { saveGuideProgress, hasPhotoAccess, type GuideStep } from './guideProgress';
import React, { useEffect, useRef, useState } from 'react';
import { AppState, Image as NativeImage, Linking, Platform, Pressable, Settings, StyleSheet, Text, View, useWindowDimensions } from 'react-native';
import { Image } from 'expo-image';
import { LinearGradient } from 'expo-linear-gradient';
import * as MediaLibrary from 'expo-media-library';
import { createNativeStackNavigator } from '@react-navigation/native-stack';
import { useIsFocused } from '@react-navigation/native';
import { pushScreenOptions } from '../navigation/options';
import { useToast } from '../components/Toast';

export const guideAssets = [require('../../assets/guide/welcome-pets.png'), require('../../assets/guide/welcome-device.png')];
const pages = [
  ['多样主题随机的精彩', '自动或手动匹配合适的照片模板'],
  ['连接你的EchO', '拿出手机与EchO屏幕配对联网，即刻探索'],
];
const GuideStack = createNativeStackNavigator<{ Photos: undefined; Device: undefined }>();
const PHOTO_PAGE = 0;
export function FeatureGuide({ onBack, onFinish, identity = DEVICE_LOCAL, initialStep = 'Photos' }: { identity?: string; initialStep?: GuideStep; onBack: () => void; onFinish: () => Promise<void> }) {
  const [photoAllowed, setPhotoAllowed] = useState(false);
  const updatePhotoAccess = (allowed: boolean) => {
    setPhotoAllowed(allowed);
    if (allowed) { void prepareFirstDisplay(identity).catch(() => {}); void maintainAlbum(identity).catch(() => {}); }
  };
  const refreshPhotos = async () => {
    if (Platform.OS === 'web') return;
    try { updatePhotoAccess(hasPhotoAccess(await MediaLibrary.getPermissionsAsync(false, ['photo']))); } catch {}
  };
  useEffect(() => { void refreshPhotos(); }, []);
  return <GuideStack.Navigator initialRouteName={initialStep === 'Device' ? 'Device' : 'Photos'} screenListeners={({ route }) => ({ focus: () => { void saveGuideProgress(route.name as GuideStep); } })} screenOptions={pushScreenOptions}>
    <GuideStack.Screen name="Photos">{({ navigation }) => <GuidePage page={0} onBack={() => { void saveGuideProgress(null).then(onBack); }} photoAllowed={photoAllowed} onPhotoAccess={updatePhotoAccess} onNext={async () => navigation.navigate('Device')} />}</GuideStack.Screen>
    <GuideStack.Screen name="Device">{() => <GuidePage page={1} onNext={onFinish} />}</GuideStack.Screen>
  </GuideStack.Navigator>;
}
function GuidePage({ page, onBack, onNext, photoAllowed = false, onPhotoAccess }: { page: number; onBack?: () => void; onNext: () => Promise<void>; photoAllowed?: boolean; onPhotoAccess?: (allowed: boolean) => void }) {
  const { width, height } = useWindowDimensions();
  const scale = width / 393;
  const [busy, setBusy] = useState(false);
  const [checkingPhotos, setCheckingPhotos] = useState(page === PHOTO_PAGE && Platform.OS !== 'web');
  const roundButton = page === PHOTO_PAGE && photoAllowed;
  const lock = useRef(false), mounted = useRef(true);
  const advancing = useRef(false);
  const advancePhotos = async () => {
    if (advancing.current || !mounted.current) return;
    advancing.current = true;
    Settings.set({ 'echo.guide-awaiting-photos': false });
    await saveGuideProgress('Device');
    await onNext();
  };
  const focused = useIsFocused();
  const toast = useToast();
  useEffect(() => { mounted.current = true; return () => { mounted.current = false; }; }, []);
  useEffect(() => { if (focused) { lock.current = false; advancing.current = false; setBusy(false); } }, [focused]);
  useEffect(() => {
    if (page !== PHOTO_PAGE || !focused || Platform.OS === 'web') return;
    let live = true, sequence = 0;
    const check = async () => {
      const id = ++sequence;
      setCheckingPhotos(true);
      try { const permission = await MediaLibrary.getPermissionsAsync(false, ['photo']); if (live && id === sequence) {
        const allowed = hasPhotoAccess(permission); onPhotoAccess?.(allowed);
        if (allowed && Settings.get('echo.guide-awaiting-photos')) await advancePhotos();
      } }
      catch { if (live && id === sequence) onPhotoAccess?.(false); }
      finally { if (live && id === sequence) setCheckingPhotos(false); }
    };
    void check();
    const listener = AppState.addEventListener('change', state => { if (state === 'active') void check(); });
    return () => { live = false; listener.remove(); };
  }, [page, focused]);
  const openSettings = () => { if (page === PHOTO_PAGE) Settings.set({ 'echo.guide-awaiting-photos': true }); void saveGuideProgress(page === PHOTO_PAGE ? 'Photos' : 'Device').then(() => Linking.openSettings()).catch(() => toast.show('请手动打开系统设置')); };
  const next = async () => {
    if (lock.current || checkingPhotos) return;
    lock.current = true; setBusy(true);
    try {
      if (page === PHOTO_PAGE && Platform.OS !== 'web') {
        let p = await MediaLibrary.getPermissionsAsync(false, ['photo']);
        if (!hasPhotoAccess(p) && p.canAskAgain) {
          await saveGuideProgress('Photos');
          p = await MediaLibrary.requestPermissionsAsync(false, ['photo']);
          if (mounted.current && hasPhotoAccess(p)) { onPhotoAccess?.(true); await advancePhotos(); return; }
        }
        if (!mounted.current) return;
        onPhotoAccess?.(hasPhotoAccess(p));
        if (!hasPhotoAccess(p)) {
          AppAlert.alert('开启相册授权', '仅使用你授权的照片生成投屏画面。你可以在设置中开启，也可以稍后再授权。', [
            { text: '稍后开启', onPress: () => { if (mounted.current) void onNext(); } },
            { text: '去设置', onPress: openSettings },
          ]);
          return;
        }
      }
      // Connecting is the explicit Bluetooth-consent boundary. The search
      // flow initializes the radio and handles denial/power-off on its own page.
      if (mounted.current) await onNext();
    } catch { toast.show('无法完成准备，请重试'); }
    finally { lock.current = false; if (mounted.current) setBusy(false); }
  };
  return <View style={s.root}>
    <View pointerEvents="none" style={StyleSheet.absoluteFillObject}>
      <NativeImage source={guideAssets[page]} resizeMode="cover" fadeDuration={0} style={s.backgroundImage} />
      <LinearGradient colors={['rgba(0,0,0,.2)', 'rgba(0,0,0,.8)']} style={StyleSheet.absoluteFillObject} />
    </View>
    {onBack && <Pressable accessibilityRole="button" accessibilityLabel="返回" disabled={busy} onPress={onBack} style={s.back}><Image source={require('../../assets/guide/e16db.svg')} style={{ width: 24, height: 24 }} /></Pressable>}
    <View style={[s.caption, { top: height * 629 / 852 - 4 * scale }]}>
      <Text style={[s.title, { fontSize: 32 * scale, lineHeight: 40 * scale }]}>{pages[page][0].split(/([A-Za-z0-9]+)/).filter(Boolean).map((part, index) => <Text key={index} style={/^[A-Za-z0-9]+$/.test(part) ? s.latinTitle : s.chineseTitle}>{part}</Text>)}</Text><Text style={s.subtitle}>{pages[page][1]}</Text>
    </View>
    <View style={[s.actions, { bottom: height * (roundButton ? 55 : 63) / 852 }]}>
      <Pressable accessibilityRole="button" accessibilityLabel={roundButton ? '下一步' : page === PHOTO_PAGE ? '开启相册授权' : '连接设备'} accessibilityState={{ busy: busy || checkingPhotos, disabled: busy || checkingPhotos }} disabled={busy || checkingPhotos} onPress={() => void next()} style={[s.next, !roundButton && s.add]}>
        {busy ? <BrandLoading color="#000" /> : !roundButton ? <><Image source={page === PHOTO_PAGE ? require('../../assets/guide/c5f63.svg') : require('../../assets/guide/9e415.svg')} style={{ width: 20, height: 20 }} /><Text style={s.label}>{page === PHOTO_PAGE ? '开启相册授权' : '连接设备'}</Text></> : <Image source={require('../../assets/guide/6fed4.svg')} style={{ width: 32, height: 32 }} />}
      </Pressable>
    </View>
  </View>;
}
const s = StyleSheet.create({
  // Native Image injects the asset pixel dimensions; edge constraints alone do not override them.
  backgroundImage: { position: 'absolute', top: 0, left: 0, width: '100%', height: '100%' },
  root: { flex: 1, backgroundColor: '#000', overflow: 'hidden' },
  back: { position: 'absolute', left: 20, top: 54, width: 40, height: 40, borderRadius: 16, backgroundColor: '#ffffff1a', alignItems: 'center', justifyContent: 'center' },
  caption: { position: 'absolute', left: 12, right: 12, alignItems: 'center', gap: 8 },
  title: { fontFamily: 'ClashSemibold', fontSize: 32, lineHeight: 40, color: '#fff', textAlign: 'center' },
  latinTitle: { fontFamily: 'ClashSemibold' },
  chineseTitle: { fontFamily: Platform.OS === 'ios' ? 'PingFangSC-Semibold' : undefined, fontWeight: '600' },
  subtitle: { fontSize: 16, lineHeight: 24, color: '#ffffffd6', textAlign: 'center' },
  actions: { position: 'absolute', left: 48, right: 48, alignItems: 'center' },
  next: { width: 64, height: 64, borderRadius: 100, backgroundColor: '#fff', borderWidth: .5, borderColor: '#0003', alignItems: 'center', justifyContent: 'center', flexDirection: 'row', gap: 12 },
  add: { width: '100%', height: 56, paddingLeft: 24, paddingRight: 32 }, label: { fontFamily: 'ClashMedium', color: '#000', fontSize: 16, lineHeight: 24 },
});
