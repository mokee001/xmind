import { BrandLoading } from '../components/BrandLoading';
import { prepareFirstDisplay, cancelFirstDisplayPreparation } from '../display/firstDisplayPreparation';
import { StateDrivenStack } from '../navigation/StateDrivenStack';
import { PairingScreen } from './PairingScreen';
import { AppAccessCheck } from '../permissions/AppAccessCheck';
import { BottomSheet } from '../components/BottomSheet';
import React, { useEffect, useRef, useState } from 'react';
import { Alert, AppState, BackHandler, Keyboard, KeyboardAvoidingView, Linking, Platform, Pressable, ScrollView, StyleSheet, Text, TextInput, View, useWindowDimensions } from 'react-native';
import { Image } from 'expo-image';
import { StatusBar } from 'expo-status-bar';
import * as MediaLibrary from 'expo-media-library';
import { useToast } from '../components/Toast';
import { HomeScreen } from '../home/HomeScreen';
import { useDisplay } from '../display/useDisplay';
import { AlbumPreview } from './AlbumPreview';
import * as ble from './bleProvisioning';
import type { WifiNetwork } from './bleProvisioning';
import { ProvisioningSession, type DeviceStage } from './provisioningSession';
import { useKnownDeviceReconnect } from './useKnownDeviceReconnect';


const deviceFlowPages = ['DeviceHome', 'DeviceConnection'];

export function DeviceOnboarding({ phone = '', onLogout, onLogin, onResetOnboarding, initialDeviceSearch = false, onInitialEntryHandled }: { initialDeviceSearch?: boolean; onInitialEntryHandled?: () => void; onResetOnboarding?: () => Promise<void>; onLogin?: () => void; phone?: string; onLogout?: () => Promise<void> }) {
  const toast = useToast();
  const searchAfterGuide = useRef(initialDeviceSearch);
  const [, render] = useState(0);
  const display = useDisplay(phone, message => toast.show(message), ensureThemePhotos);
  const bindRef = useRef(display.bind); bindRef.current = display.bind;
  const networkRef = useRef(display.networkConnected); networkRef.current = display.networkConnected;
  const lastStage = useRef<DeviceStage>('scanning');
  const bindingToastPending = useRef(false);
  const [session] = useState(() => new ProvisioningSession(ble, state => {
    if (lastStage.current === 'binding' && state.stage === 'photos') bindingToastPending.current = true;
    lastStage.current = state.stage; render(value => value + 1);
  }, message => toast.show(message), (device, signal) => bindRef.current(device, signal), id => networkRef.current(id)));
  const { stage } = session.state;
  useKnownDeviceReconnect(phone, stage, display.ready, display.binding);
  useEffect(() => {
    if (stage === 'done' && bindingToastPending.current) {
      bindingToastPending.current = false;
      toast.show('设备绑定成功🎉');
    }
  }, [stage]);
  const setStage = (next: 'scanning' | 'photos' | 'done') => next === 'scanning' ? void session.start() : session.move(next);
  const [selectedNetwork, setSelectedNetwork] = useState<WifiNetwork | null>(null);
  const [password, setPassword] = useState('');
  const [passwordOpen, setPasswordOpen] = useState(false);
  const [connectionHelpOpen, setConnectionHelpOpen] = useState(false);
  useEffect(() => { if (stage === 'done' || stage === 'photos') setConnectionHelpOpen(false); }, [stage]);
  const [permissionBusy, setPermissionBusy] = useState(false);
  const [permissionReady, setPermissionReady] = useState(false);
  const [needsSettings, setNeedsSettings] = useState(false);
  const [photoAccess, setPhotoAccess] = useState('');
  const mounted = useRef(true);
  const permissionLock = useRef(false);
  const permissionIntent = useRef(false);
  const themePermission = useRef<((granted: boolean) => void) | null>(null);
  function finishThemePermission(granted: boolean) {
    const answer = themePermission.current;
    themePermission.current = null;
    answer?.(granted);
  }
  async function ensureThemePhotos() {
    const permission = await MediaLibrary.getPermissionsAsync(false, ['photo']);
    if (!mounted.current || session.state.stage !== 'done') return false;
    if (permission.granted || permission.accessPrivileges === 'limited') return true;
    setNeedsSettings(!permission.canAskAgain);
    return new Promise<boolean>(resolve => {
      themePermission.current = resolve;
      setStage('photos');
    });
  }
  const promptOpen = useRef(false);
  const { width, height } = useWindowDimensions();
  const sheetWidth = Math.min(width - 10, 420);
  const sheetHeight = Math.min(406, height - 70);

  useEffect(() => {
    mounted.current = true;
    const listener = AppState.addEventListener('change', state => {
      if (state === 'active') void prepareFirstDisplay(phone).catch(() => {});
      else cancelFirstDisplayPreparation(phone);
    });
    return () => { mounted.current = false; finishThemePermission(false); listener.remove(); cancelFirstDisplayPreparation(phone); };
  }, [phone]);
  useEffect(() => {
    if (!display.ready) return;
    let active = true;
    void MediaLibrary.getPermissionsAsync(false, ['photo']).then(async permission => {
      if (!active) return;
      if (permission.granted || permission.accessPrivileges === 'limited') void prepareFirstDisplay(phone).catch(() => {});
      setNeedsSettings(!permission.canAskAgain);
      // Restored login lands at home. Pairing starts only from an explicit action.
      if (searchAfterGuide.current) void session.start(); else session.move('done');
      searchAfterGuide.current = false; onInitialEntryHandled?.();
      setPermissionReady(true);
    }).catch(() => {
      if (active) { if (searchAfterGuide.current) void session.start(); else session.move('done'); searchAfterGuide.current = false; onInitialEntryHandled?.(); setPermissionReady(true); }
    });
    return () => { active = false; session.dispose(); };
  }, [session, display.ready]);

  const applyPermission = (permission: MediaLibrary.PermissionResponse) => {
    if (!mounted.current || session.state.stage !== 'photos') return;
    if (permission.granted || permission.accessPrivileges === 'limited') {
      setPhotoAccess(permission.accessPrivileges === 'limited' ? '已授权访问选中的照片' : '相册已授权');
      if (themePermission.current) {
        setStage('done');
        finishThemePermission(true);
        return;
      }
      void prepareFirstDisplay(phone).catch(error => { if (mounted.current) toast.show(error.message || '首次画面准备失败，请稍后重试'); });
      setStage(display.binding ? 'done' : 'scanning');
      if (display.binding && display.taskOpen) display.resume();
      else if (display.binding && (permissionIntent.current || !display.records.some(record => !['默认画面（临时测试）', '开屏画面'].includes(record.title))) && !display.pending) void display.publish(true);
      permissionIntent.current = false;
    } else {
      setNeedsSettings(!permission.canAskAgain);
      toast.show('尚未开启相册权限，可稍后再开启');
    }
  };
  useEffect(() => {
    if (stage !== 'photos' || !needsSettings || Platform.OS === 'web') return;
    const subscription = AppState.addEventListener('change', state => {
      if (state === 'active') MediaLibrary.getPermissionsAsync(false, ['photo'])
        .then(permission => { if (permission.granted || permission.accessPrivileges === 'limited') applyPermission(permission); })
        .catch(() => { if (mounted.current) toast.show('无法读取相册权限，请重试'); });
    });
    return () => subscription.remove();
  }, [stage, needsSettings]);

  useEffect(() => {
    if (stage !== 'photos') return;
    let active = true;
    void MediaLibrary.getPermissionsAsync(false, ['photo']).then(permission => {
      if (!active) return;
      const authorized = permission.granted || permission.accessPrivileges === 'limited';
      setNeedsSettings(!authorized && !permission.canAskAgain);
      if (authorized) applyPermission(permission);
    }).catch(() => {});
    return () => { active = false; };
  }, [stage, display.binding]);

  const skip = () => {
    if (permissionLock.current) return;
    permissionIntent.current = false;
    finishThemePermission(false);
    Keyboard.dismiss(); toast.hide(); setPassword(''); setPasswordOpen(false);
    setStage('done');
  };
  useEffect(() => {
    const subscription = BackHandler.addEventListener('hardwareBackPress', () => {
      if (connectionHelpOpen) { setConnectionHelpOpen(false); return true; }
      if (passwordOpen) { setPasswordOpen(false); setPassword(''); return true; }
      if (stage !== 'done') { skip(); return true; }
      return false;
    });
    return () => subscription.remove();
  }, [stage, passwordOpen, connectionHelpOpen]);

  const connect = (network: WifiNetwork, value: string) => {
    if (!mounted.current) return;
    if (network.secure && (!value || value.length > 64)) {
      toast.show('请输入正确的 Wi-Fi 密码');
      return;
    }
    permissionIntent.current = false;
    finishThemePermission(false);
    Keyboard.dismiss(); toast.hide(); setPassword(''); setPasswordOpen(false);
    setSelectedNetwork(network); void session.connect(network, value);
  };
  const chooseNetwork = (network: WifiNetwork) => {
    if (promptOpen.current) return;
    toast.hide(); setSelectedNetwork(network);
    if (!network.secure) { connect(network, ''); return; }
    if (Platform.OS === 'ios') {
      promptOpen.current = true;
      Alert.prompt(`加入“${network.ssid}”`, '输入密码，为设备连接此无线局域网。', [
        { text: '取消', style: 'cancel', onPress: () => { promptOpen.current = false; } },
        { text: '加入', onPress: (value?: string) => { promptOpen.current = false; connect(network, value ?? ''); } },
      ], 'secure-text', '', 'default', { userInterfaceStyle: 'dark' });
    } else { setPassword(''); setPasswordOpen(true); }
  };
  const requestPhotos = async () => {
    if (permissionLock.current) return;
    if (Platform.OS === 'web') { toast.show('请在手机上开启系统相册权限'); return; }
    permissionLock.current = true; setPermissionBusy(true);
    try {
      if (needsSettings) { await Linking.openSettings(); return; }
      const current = await MediaLibrary.getPermissionsAsync(false, ['photo']);
      applyPermission(current.granted || current.accessPrivileges === 'limited' || !current.canAskAgain
        ? current : await MediaLibrary.requestPermissionsAsync(false, ['photo']));
    } catch { if (mounted.current) toast.show('相册授权失败，请重试'); }
    finally { permissionLock.current = false; if (mounted.current) setPermissionBusy(false); }
  };

  return <View style={s.root}>
    <StatusBar style="light" />
    {display.ready && permissionReady && <StateDrivenStack pages={deviceFlowPages} basePage="DeviceHome" activePage={stage !== 'done' && stage !== 'photos' ? 'DeviceConnection' : 'DeviceHome'} renderPage={page => page === 'DeviceHome' ? (
      <HomeScreen onConfigureDevice={() => { if (display.binding) void session.startNetwork(display.binding.deviceId); }} onResumeDisplay={display.resume} onResetOnboarding={onResetOnboarding} onLogin={onLogin} displayStatus={display.status} displayTaskOpen={display.taskOpen} onPublishTemplate={display.publishTemplate} onPublishDaily={display.publishDaily} bindingError={display.bindingError} onRefreshBinding={() => void display.refreshBinding()} onLogout={onLogout} binding={display.binding || undefined} onUnbind={display.unbind} deviceId={display.binding?.deviceId} phone={phone} drops={display.records} deviceName={display.binding?.name} displayDays={new Set(display.records.map(record => new Date(record.date).toLocaleDateString())).size} displayMessage={display.error || display.message} displayBusy={display.busy} displayButtonLabel={display.buttonLabel} displayPending={display.pending} onPublish={() => void display.publish()} onPublishPet={display.publishPet} onPublishDefault={() => void display.publishDefault()} onRefreshDisplay={() => void display.refresh()} onTestSchedule={date => void display.testSchedule(date)} onAddDevice={() => { void session.start(null); }} onPhotoPermission={() => { permissionIntent.current = true; setStage('photos'); }} />
    ) : <PairingScreen helpOpen={connectionHelpOpen} onHelpChange={setConnectionHelpOpen} session={session} onBack={skip} chooseNetwork={chooseNetwork} />} />}
    {(!display.ready || !permissionReady) && <View style={[StyleSheet.absoluteFillObject, { backgroundColor: '#000', alignItems: 'center', justifyContent: 'center' }]}><BrandLoading color="#fff" /></View>}
    <AppAccessCheck enabled={display.ready && permissionReady && stage === 'done'} />
    <BottomSheet inline dismissible={!permissionBusy} visible={display.ready && permissionReady && stage === 'photos'} onClose={skip}>
      <View accessibilityViewIsModal style={[s.sheet, { width: sheetWidth, height: sheetHeight, alignSelf: 'center', marginBottom: 5 }]}>
        <View style={s.handle} />
        <Text accessibilityRole="header" style={s.title}>{themePermission.current ? '开启相册权限' : '为你准备首次EchO'}</Text>
        <Text numberOfLines={2} style={[s.subtitle, { paddingHorizontal: 28 }]}>{themePermission.current ? '允许访问照片后，即可使用所选主题投屏' : needsSettings ? '请在系统设置中允许访问照片，为你准备首次画面' : '仅使用你授权的照片提前准备首次画面，连接设备即可发送'}</Text>
        <AlbumPreview />
        <Pressable accessibilityRole="button" disabled={permissionBusy} onPress={requestPhotos} style={s.primary}>
          {permissionBusy ? <BrandLoading color="#000" /> : <Text style={s.primaryText}>{needsSettings ? '去设置开启' : '去开启'}</Text>}
        </Pressable>
      </View>
    </BottomSheet>
    {passwordOpen && <KeyboardAvoidingView behavior={Platform.OS === 'ios' ? 'padding' : undefined} style={s.passwordOverlay}>
      <View accessibilityViewIsModal style={s.passwordDialog}>
        <Text style={s.passwordTitle}>加入“{selectedNetwork?.ssid}”</Text>
        <Text style={s.subtitle}>输入密码，为设备连接此无线局域网。</Text>
        <TextInput accessibilityLabel="Wi-Fi 密码" autoFocus secureTextEntry autoCapitalize="none" autoCorrect={false} value={password} onChangeText={setPassword} placeholder="密码" placeholderTextColor="#888" style={s.passwordInput} onSubmitEditing={() => selectedNetwork && connect(selectedNetwork, password)} />
        <View style={s.passwordActions}>
          <Pressable accessibilityRole="button" onPress={() => { setPasswordOpen(false); setPassword(''); }} style={s.dialogButton}><Text style={s.white}>取消</Text></Pressable>
          <Pressable accessibilityRole="button" onPress={() => selectedNetwork && connect(selectedNetwork, password)} style={s.dialogButton}><Text style={s.white}>加入</Text></Pressable>
        </View>
      </View>
    </KeyboardAvoidingView>}
  </View>;
}

export function DeviceNotFound({ onRetry }: { onRetry: () => void }) {
  return <>
    <Image source={require('../../assets/device/b3d42.svg')} contentFit="contain" accessibilityElementsHidden
      style={{ position: 'absolute', left: '34.2%', top: 149, width: 147.517578125, height: 98.05078125 }} />
    <Pressable accessibilityRole="button" onPress={onRetry} style={s.primary}><Text style={s.primaryText}>重新查找</Text></Pressable>
  </>;
}

const s = StyleSheet.create({
  root: { flex: 1, backgroundColor: '#000' }, home: { flex: 1, alignItems: 'center', paddingTop: 72 },
  logo: { width: 85, height: 24 }, homeActions: { flex: 1, justifyContent: 'center', alignItems: 'center', gap: 16 },
  restart: { paddingHorizontal: 24, paddingVertical: 16, backgroundColor: '#19191e', borderRadius: 28 }, white: { color: '#fff', fontSize: 16 },
  overlay: { ...StyleSheet.absoluteFillObject, alignItems: 'center', justifyContent: 'flex-end', paddingBottom: 5 },
  mask: { ...StyleSheet.absoluteFillObject, backgroundColor: 'rgba(0,0,0,.75)' },
  sheet: { backgroundColor: '#141418', borderRadius: 50, overflow: 'hidden', paddingTop: 40, alignItems: 'center' },
  handle: { position: 'absolute', top: 8, width: 33, height: 4, borderRadius: 10, backgroundColor: '#ffffff21' },
  title: { fontSize: 20, lineHeight: 25, fontWeight: '600', color: '#fff', textAlign: 'center' },
  subtitle: { fontSize: 12, lineHeight: 15, color: '#ffffff8f', textAlign: 'center', marginTop: 8 },
  primary: { position: 'absolute', bottom: 36, height: 56, width: 245, maxWidth: '80%', borderRadius: 100, backgroundColor: '#fff', alignItems: 'center', justifyContent: 'center' },
  primaryText: { color: '#000', fontSize: 16, lineHeight: 24, fontWeight: '500' },
  networks: { position: 'absolute', top: 112, bottom: 0, left: 16, right: 16, borderRadius: 24, backgroundColor: '#19191e' },
  networkContent: { paddingVertical: 4 }, networkRow: { flexDirection: 'row', alignItems: 'center', paddingHorizontal: 16, paddingVertical: 12, gap: 12 },
  networkName: { flex: 1, fontSize: 16, lineHeight: 24, color: '#ffffffd6', fontFamily: 'ClashRegular' }, icon: { width: 16, height: 16 },
  reconnect: { position: 'absolute', bottom: 16, padding: 12, backgroundColor: '#303034', borderRadius: 24 },
  connecting: { marginTop: 100 },
  passwordOverlay: { ...StyleSheet.absoluteFillObject, backgroundColor: '#0009', alignItems: 'center', justifyContent: 'center', padding: 24 },
  passwordDialog: { width: 300, maxWidth: '100%', padding: 24, backgroundColor: '#252529', borderRadius: 24 },
  passwordTitle: { color: '#fff', fontSize: 18, fontWeight: '600', textAlign: 'center' },
  passwordInput: { height: 44, backgroundColor: '#ffffff12', borderRadius: 12, color: '#fff', paddingHorizontal: 12, marginTop: 24 },
  passwordActions: { flexDirection: 'row', marginTop: 16 }, dialogButton: { flex: 1, padding: 12, alignItems: 'center' },
});
