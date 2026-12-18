import { BrandLoading } from './src/components/BrandLoading';
import { useAlbumMaintenance } from './src/display/useAlbumMaintenance';
import { completeGuestUpgrade } from './src/login/guestUpgrade';
import { loadLoginSession } from './src/login/loginSession';
import { AppAlertHost } from './src/components/AppDialog';
import { completeGuide, resetGuide } from './src/onboarding/guideProgress';
import { sessionEntry } from './src/navigation/sessionEntry';
import { PhoneLogin } from './src/login/PhoneLogin';
import { PairingPreview } from './src/device/PairingPreview';
import { SafeAreaProvider } from 'react-native-safe-area-context';
import { NavigationContainer, DarkTheme, useIsFocused } from '@react-navigation/native';
import { createNativeStackNavigator } from '@react-navigation/native-stack';
import { pushScreenOptions } from './src/navigation/options';
import React, { useEffect, useRef, useState } from 'react';
import { AppState, Platform, Pressable, StyleSheet, Text, View } from 'react-native';
import { Asset } from 'expo-asset';
import { useFonts } from 'expo-font';
import { StatusBar } from 'expo-status-bar';
import { MotionPreview } from './src/opening/MotionPreview';
import { HomePreview } from './src/home/HomePreview';
import { DeviceOnboarding } from './src/device/DeviceOnboarding';
import { ToastProvider } from './src/components/Toast';
import { logoutAccount } from './src/display/automation';
import { FeatureGuide, guideAssets } from './src/onboarding/FeatureGuide';
import { DEVICE_LOCAL, restoreLogin } from './src/login/loginSession';
import { refreshLoginSession } from './src/login/sessionLifecycle';
import { PhoneLoginEntrance } from './src/opening/PhoneLoginEntrance';
import { prepareVectorArtwork } from './src/components/VectorArtwork';
import { prepareOpeningImages } from './src/opening/preparedImages';
import { PhoneLoginPreview } from './src/login/PhoneLoginPreview';
import { artwork, fonts } from './src/opening/assets';
import { useOpeningPlayer } from './src/opening/useOpeningPlayer';

const RootStack = createNativeStackNavigator<{ Opening: undefined; Guide: undefined; Home: undefined }>();

export default function OpeningApp() {
  return <SafeAreaProvider><ToastProvider><NavigationContainer theme={DarkTheme}><AppFlow /></NavigationContainer><AppAlertHost /></ToastProvider></SafeAreaProvider>;
}

function AppFlow() {
  const [entry, setEntry] = useState(() => sessionEntry(null));
  const phone = entry.phone;
  const setPhone = (identity: string | null) => { loginPageOpen.current = false; setEntry(sessionEntry(identity)); };
  const [openingVisit, setOpeningVisit] = useState(0);
  const loginPageOpen = useRef(false);
  const [searchAfterGuide, setSearchAfterGuide] = useState(false);
  const [restoring, setRestoring] = useState(true);
  const [restoreError, setRestoreError] = useState(false);
  const [restoreAttempt, setRestoreAttempt] = useState(0);
  const [fontsReady, fontError] = useFonts(fonts);
  useEffect(() => {
    let active = true;
    setRestoring(true); setRestoreError(false);
    restoreLogin().then(saved => { if (active) setEntry(sessionEntry(saved)); })
      .catch(() => { if (active) setRestoreError(true); })
      .finally(() => { if (active) setRestoring(false); });
    return () => { active = false; };
  }, [restoreAttempt]);
  useEffect(() => {
    if (!phone || phone === DEVICE_LOCAL) return;
    let active = true, refreshing = false;
    const refresh = async () => {
      if (refreshing) return;
      refreshing = true;
      try { if (!await refreshLoginSession() && active) setPhone(null); else { const session = await loadLoginSession(); if (session) await completeGuestUpgrade(session); } }
      catch { /* A temporarily unavailable keychain is not a logout. */ }
      finally { refreshing = false; }
    };
    void refresh();
    const listener = AppState.addEventListener('change', state => { if (state === 'active') void refresh(); });
    return () => { active = false; listener.remove(); };
  }, [phone]);
  useEffect(() => {
    if (phone) return;
    let backgrounded = false;
    const listener = AppState.addEventListener('change', state => {
      if (state === 'background') backgrounded = true;
      else if (state === 'active' && backgrounded) { backgrounded = false; if (!loginPageOpen.current) setOpeningVisit(value => value + 1); }
    });
    return () => listener.remove();
  }, [phone]);
  useAlbumMaintenance(phone, !!phone && !restoring && !restoreError);
  if (__DEV__ && fontsReady && Platform.OS === 'web' && typeof window !== 'undefined' && new URLSearchParams(window.location.search).has('guidePreview')) return <FeatureGuide onBack={() => {}} onFinish={async () => {}} />;
  if (__DEV__ && Platform.OS === 'web' && typeof window !== 'undefined' && new URLSearchParams(window.location.search).has('pairingPreview')) return <PairingPreview />;
  if (__DEV__ && process.env.EXPO_PUBLIC_MOTION_PREVIEW === '1') return <MotionPreview />;
  if (__DEV__ && Platform.OS === 'web' && typeof window !== 'undefined' && new URLSearchParams(window.location?.search).has('motionPreview')) return <MotionPreview />;
  if (__DEV__ && Platform.OS === 'web' && typeof window !== 'undefined' && new URLSearchParams(window.location?.search).has('homePreview')) return <HomePreview />;
  if (__DEV__ && Platform.OS === 'web' && typeof window !== 'undefined' && new URLSearchParams(window.location?.search).has('loginPreview')) return <PhoneLoginPreview />;
  if (restoring || restoreError || !fontsReady) return <View style={styles.loading}>
    <StatusBar style="light" />
    {restoreError || fontError ? <>
      <Text style={styles.text}>{restoreError ? '登录状态读取失败，请重试' : '字体加载失败，请重新打开应用'}</Text>
      {restoreError && <Pressable onPress={() => setRestoreAttempt(value => value + 1)}><Text style={styles.action}>重试</Text></Pressable>}
    </> : <BrandLoading size={44} color="#f5f5f5" accessibilityLabel="正在恢复登录状态" />}
  </View>;
  return <><RootStack.Navigator screenOptions={pushScreenOptions}>
    {!phone ? <RootStack.Screen name="Opening">{() => <Opening key={openingVisit} onContinue={setPhone} onLoginPageChange={open => { loginPageOpen.current = open; }} />}</RootStack.Screen>
      : entry.screen === 'Guide' ? <RootStack.Screen name="Guide">{() => <FeatureGuide identity={phone} onBack={async () => { await logoutAccount(); setPhone(null); }} onFinish={async () => {
        await completeGuide();
        setSearchAfterGuide(true); setEntry({ phone, screen: 'Home' });
      }} />}</RootStack.Screen>
      : <RootStack.Screen name="Home" options={{ gestureEnabled: false }}>{() => <DeviceOnboarding initialDeviceSearch={searchAfterGuide} onInitialEntryHandled={() => setSearchAfterGuide(false)} key={phone} phone={phone} onResetOnboarding={async () => { await resetGuide(); setEntry({ phone, screen: 'Guide' }); }} onLogin={() => setPhone(null)} onLogout={async () => { await logoutAccount(); setSearchAfterGuide(false); setPhone(null); }} />}</RootStack.Screen>}
  </RootStack.Navigator></>;
}

function Opening({ onContinue, onLoginPageChange }: { onContinue: (phone: string) => void; onLoginPageChange: (open: boolean) => void }) {
  const focused = useIsFocused();
  const [loaded, fontError] = useFonts(fonts);
  const [assetsReady, setAssetsReady] = useState(false);
  const [openingImageReady, setOpeningImageReady] = useState(false);
  const [assetError, setAssetError] = useState(false);
  const [retry, setRetry] = useState(0);
  const ready = loaded && assetsReady;
  const player = useOpeningPlayer(ready && openingImageReady);

  useEffect(() => {
    let active = true;
    setAssetError(false);
    Asset.loadAsync([...Object.values(artwork), ...guideAssets])
      .then(() => Promise.all([
        prepareVectorArtwork([artwork.openingEch, artwork.openingEcho, artwork.openingEcho0, artwork.openingBlack, artwork.openingWhite]),
        prepareOpeningImages(),
      ]))
      .then(() => { if (active) setAssetsReady(true); })
      .catch(() => { if (active) setAssetError(true); });
    return () => { active = false; };
  }, [retry]);

  if (!ready) return <View style={styles.loading}>
    {fontError || assetError ? <>
      <Text style={styles.text}>{assetError ? '素材加载失败，请重试。' : '字体加载失败，请重新打开应用。'}</Text>
      {assetError && <Pressable onPress={() => setRetry(value => value + 1)}><Text style={styles.action}>重试</Text></Pressable>}
    </> : <BrandLoading size={44} color="#f5f5f5" accessibilityLabel="正在准备开场素材" />}
  </View>;

  return <View style={styles.container}>
    <StatusBar style={player.finished ? 'light' : 'dark'} />
    <PhoneLoginEntrance time={player.time} finished={player.finished} active={focused} onOpeningReady={() => setOpeningImageReady(true)} onContinue={onContinue} onLoginPageChange={onLoginPageChange} />

  </View>;
}

const styles = StyleSheet.create({
  container: { flex: 1, backgroundColor: '#000' },
  loading: { flex: 1, backgroundColor: '#000', alignItems: 'center', justifyContent: 'center' },
  text: { color: '#fff', textAlign: 'center' },
  action: { color: '#fdff44', padding: 16, textAlign: 'center' },
});
