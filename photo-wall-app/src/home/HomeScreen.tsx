import { BrandLoading } from '../components/BrandLoading';
import { VectorArtwork } from '../components/VectorArtwork';
import { DeviceCheckPanel } from './DeviceCheckPanel';
import { NetworkHelpPanel } from './NetworkHelpPanel';
import { displayAction } from '../display/displayStatus';
import { taskNeedsReceipt } from '../display/displayRecovery';
import { DownloadDropButton } from './DownloadDropButton';
import { AppAlert } from '../components/AppDialog';
import { archiveRecords, combineHistory, readHistory, storeLikes, type LocalHistory } from './localHistory';
import { DEVICE_LOCAL } from '../login/loginSession';
import { DeviceBindingPanel } from './DeviceBindingPanel';
import { BlurView } from 'expo-blur';
import { DropCalendar } from './DropCalendar';
import { FixedNavigation } from '../components/FixedNavigation';
import { DisplayProgress } from './DisplayProgress';
import type { DisplayStatus } from '../display/displayStatus';
import { dailyThemes, MoreThemes, type DropTheme } from './MoreThemes';
import { dailyTemplateForMode } from '../display/dailyTemplateModes';
import { StatusBar } from 'expo-status-bar';
import { Avatar, DefaultAvatar } from './DefaultAvatar';
import { useSafeAreaInsets } from 'react-native-safe-area-context';
import type { Binding } from '../display/displayFlow';
import * as ImagePicker from 'expo-image-picker';
import { keepAvatar, loadProfile, saveProfile } from './profileStorage';
import { BottomSheet } from '../components/BottomSheet';
import { PhotoPreferencesPanel, PhotoPreferencesTitle } from './PhotoPreferencesPanel';
import { preferenceSheetHeight } from './preferenceLayout';
import { defaultPreferences, loadPhotoPreferences, savePhotoPreferences, preferenceSummary } from '../display/photoPreferences';
import { createNativeStackNavigator } from '@react-navigation/native-stack';
import { pushScreenOptions } from '../navigation/options';
import { DisplayButton } from '../components/DisplayButton';
import React, { useEffect, useMemo, useRef, useState } from 'react';
import {  AppState, BackHandler, Linking, Platform, Pressable, SafeAreaView, ScrollView, Settings, StyleSheet, Text, TextInput, View, useWindowDimensions } from 'react-native';
import { Image } from 'expo-image';
import { LinearGradient } from 'expo-linear-gradient';
import * as MediaLibrary from 'expo-media-library';
import { useToast } from '../components/Toast';
import { artwork } from '../opening/assets';
import { homeArt as a } from './assets';

export type Drop = { id: string; image: number | { uri: string }; date: string; title?: string; templateId?: string; liked?: boolean };
type Props = { onConfigureDevice?: () => void; onResumeDisplay?: () => void; onResetOnboarding?: () => Promise<void>; onLogin?: () => void; displayStatus?: DisplayStatus; displayTaskOpen?: boolean; onPublishTemplate?: () => void | Promise<void>; onPublishDaily?: (template: Exclude<DropTheme, 'dogs' | 'polaroid'>) => void | Promise<void>; bindingError?: string; onRefreshBinding?: () => void; onLogout?: () => Promise<void>; binding?: Binding; deviceId?: string; onUnbind?: () => Promise<void>; phone?: string; drops?: Drop[]; displayDays?: number; deviceName?: string; onAddDevice: () => void; onPhotoPermission: () => void; preview?: boolean; displayButtonLabel?: string; displayMessage?: string; displayBusy?: boolean; displayPending?: boolean; onTestSchedule?: (date: Date) => void; onPublish?: () => void; onPublishPet?: () => void | Promise<void>; onPublishDefault?: () => void; onRefreshDisplay?: () => void };
const HomeStack = createNativeStackNavigator<{ HomeFeed: undefined; Profile: undefined; Calendar: undefined; DropDetail: { id: string } }>();
const noDrops: Drop[] = [];
function readNickname() {
  try { return Platform.OS === 'ios' ? Settings.get('echo.nickname') : Platform.OS === 'web' ? window.localStorage.getItem('echo.nickname') : null; } catch { return null; }
}


function ThemeCard() {
  const theme = dailyThemes.christmas_model_1;
  const [width, setWidth] = useState(383);
  const scale = width / 383;
  return <View onLayout={event => setWidth(event.nativeEvent.layout.width)} style={[s.theme, { height: 255 * scale }]}>
    <View style={{ width: 383, height: 255, transformOrigin: 'top left', transform: [{ scale }] }}>
      <Image source={a.theme} contentFit="cover" style={{ position: 'absolute', left: -258, top: -19, width: 670, height: 377 }} />
      <Image source={a.stocking} style={{ position: 'absolute', left: 318.46, top: 179.85, width: 46, height: 70, opacity: 0.8, transform: [{ rotate: '15.39deg' }] }} />
      <Image source={a.bells} style={{ position: 'absolute', left: 154, top: 28, width: 73.032, height: 74.325 }} />
      <Image source={a.cookie} style={{ position: 'absolute', left: 234.18, top: 146.59, width: 60.215, height: 64.399, transform: [{ rotate: '-26.62deg' }] }} />
      <Image source={a.tree} style={{ position: 'absolute', left: 129.5, top: 173.28, width: 45.779, height: 59.2, transform: [{ rotate: '-125.78deg' }] }} />
      <Image source={a.snowman} style={{ position: 'absolute', left: 14, top: 132, width: 36, height: 58 }} />
      <LinearGradient colors={['#14141800', '#141418']} style={{ position: 'absolute', top: 55, width: 383, height: 200 }} />
      <View style={s.themeTop}><View style={s.themeDate}><Text style={s.black}>10</Text><Text style={s.monthDark}>DEC</Text></View><Text style={s.pics}>{theme.count} pics</Text></View>
      <View style={s.themeCaption}><Text style={s.bold14}>{theme.title}</Text><Text style={s.caption}>{theme.english}</Text></View>
    </View>
  </View>;
}
function Heading({ title, onPress }: { title: string; onPress: () => void }) {
  return <Pressable accessibilityRole="button" onPress={onPress} style={s.heading}><Text style={s.headingText}>{title}</Text><Image source={a.arrow} style={{ width: 8, height: 8, transform: [{ rotate: '-135deg' }] }} /></Pressable>;
}
function Row({ label, value, avatar, avatarUri, disabled = false, onPress }: { label: string; value?: string; avatar?: boolean; avatarUri?: string; disabled?: boolean; onPress: () => void }) {
  return <Pressable accessibilityRole="button" disabled={disabled} accessibilityState={{ disabled }} onPress={onPress} style={s.row}><Text style={s.rowLabel}>{label}</Text>{avatar ? <View style={{ marginLeft: 'auto' }}>{<Avatar uri={avatarUri} size={24} />}</View> : <Text numberOfLines={1} style={s.rowValue}>{value}</Text>}<Image source={a.back} style={{ width: 16, height: 16, opacity: 0.2, transform: [{ rotate: '180deg' }] }} /></Pressable>;
}

export function HomeScreen({ onConfigureDevice, onResumeDisplay, onResetOnboarding, onLogin, displayStatus, displayTaskOpen = false, onPublishTemplate, onPublishDaily, bindingError = '', onRefreshBinding, onLogout, binding, deviceId, onUnbind, phone = '', drops: incomingDrops = noDrops, displayDays: incomingDisplayDays = 0, deviceName, onAddDevice, onPhotoPermission, preview = false, displayButtonLabel = '更新投屏', displayMessage = '', displayBusy = false, displayPending = false, onPublish, onPublishPet, onPublishDefault, onRefreshDisplay, onTestSchedule }: Props) {
  const toast = useToast();
  const signedIn = !!phone && phone !== DEVICE_LOCAL;
  const [history, setHistory] = useState<LocalHistory>({ records: [], likes: [] });
  const [historyReady, setHistoryReady] = useState(preview);
  useEffect(() => {
    if (preview) return;
    let active = true;
    setHistoryReady(false);
    readHistory(phone).then(value => { if (active) { setHistory(value); setLikes(value.likes); setHistoryReady(true); } }).catch(() => toast.show('本机投屏记录读取失败，请重新打开页面'));
    return () => { active = false; };
  }, [phone, preview]);
  useEffect(() => {
    if (preview || !historyReady || !incomingDrops.length) return;
    let active = true;
    archiveRecords(phone, incomingDrops).then(value => { if (active) setHistory(value); }).catch(() => toast.show('投屏记录保存失败，请重试'));
    return () => { active = false; };
  }, [phone, incomingDrops, historyReady, preview]);
  const drops = useMemo(() => combineHistory(history, { records: incomingDrops, likes: [] }).records, [history, incomingDrops]);
  const displayDays = Math.max(incomingDisplayDays, new Set(drops.map(item => new Date(item.date).toLocaleDateString())).size);
  const login = () => {
    onLogin?.();
  };
  const requireLogin = () => AppAlert.alert('登录后使用照片偏好', '登录后可以保存偏好，让之后的投屏优先选择你偏好的照片。', [{ text: '暂不登录', style: 'cancel' }, { text: '去登录', onPress: login }]);

  const displayInFlight = displayStatus?.task ? displayStatus.task.state === 'active' : displayBusy;
  const needsReceipt = displayPending || taskNeedsReceipt(displayStatus?.task);
  const action = displayStatus ? displayAction(displayStatus) : 'publish';
  const primaryAction = () => {
    if (!deviceName) { onAddDevice(); return; }
    if (action === 'network') { setPanel('连接网络'); return; }
    if (action === 'device') { setPanel('检查设备'); return; }
    if (action === 'device_network') { onConfigureDevice?.(); return; }
    if (action === 'permission' || (photoPermission === '未开启' && !needsReceipt && displayStatus?.task?.mode !== 'default')) { onPhotoPermission(); return; }
    onPublish?.();
  };
  const displayLocked = displayInFlight || displayTaskOpen;
  const profileOperation = useRef(false);
  const logoutOperation = useRef(false);
  const unbindOperation = useRef(false);
  const [checkingTheme, setCheckingTheme] = useState<DropTheme>();
  const mode = displayStatus?.task?.mode;
  const activeTheme = mode === 'pet' ? 'dogs' : mode === 'template' ? 'polaroid'
    : dailyTemplateForMode(mode);
  const themeDrop = async (id: DropTheme) => {
    if (displayInFlight || checkingTheme || needsReceipt) return;
    if (!deviceName) { onAddDevice(); return; }
    setCheckingTheme(id);
    try {
      if (id === 'dogs') await onPublishPet?.();
      else if (id === 'polaroid') await onPublishTemplate?.();
      else await onPublishDaily?.(id);
    } finally { setCheckingTheme(undefined); }
  };
  const insets = useSafeAreaInsets();
  const [loggingOut, setLoggingOut] = useState(false);
  const logout = async () => {
    if (!onLogout || logoutOperation.current) return;
    logoutOperation.current = true; setLoggingOut(true);
    try { await onLogout(); }
    catch (error) { toast.show(error instanceof Error ? error.message : '退出登录失败，请重试'); setLoggingOut(false); logoutOperation.current = false; }
  };
  const requestOnboardingReset = () => {
    if (!onResetOnboarding || logoutOperation.current) return;
    if (displayInFlight) {
      toast.show('投屏任务正在进行，请完成后再重置引导');
      return;
    }
    AppAlert.alert('恢复首次使用状态？', '将退出本机登录并重新播放开场和两页引导。投屏记录、收藏和云端设备绑定保留；系统已授予的权限不会重置。', [
      { text: '取消', style: 'cancel' },
      { text: '重置', onPress: async () => {
        if (logoutOperation.current) return;
        logoutOperation.current = true; setLoggingOut(true);
        try { await onResetOnboarding(); }
        catch (error) { toast.show(error instanceof Error ? error.message : '重置失败，请重试'); }
        finally { logoutOperation.current = false; setLoggingOut(false); }
      } },
    ]);
  };
  const [simulatedTime, setSimulatedTime] = useState('05:00');
  const { width, height } = useWindowDimensions();
  const [nickname, setNickname] = useState<string>(() => preview ? 'KOSHYLin' : readNickname() || 'EchO 用户');
  const [draft, setDraft] = useState('');
  const nicknameInput = useRef<TextInput>(null);
  const [avatarUri, setAvatarUri] = useState<string>();
  const [profileReady, setProfileReady] = useState(false);
  const [profileBusy, setProfileBusy] = useState(false);
  const [preferencesBusy, setPreferencesBusy] = useState(false);
  useEffect(() => { let active = true; setProfileReady(false); void loadProfile(phone).then(profile => { if (!active) return; setNickname(profile?.nickname || 'EchO 用户'); setAvatarUri(profile?.avatar); setProfileReady(true); }).catch(() => toast.show('个人资料读取失败，请重新打开页面')); return () => { active = false; }; }, [phone]);
  async function changeAvatar() {
    if (profileOperation.current || !profileReady) return;
    profileOperation.current = true; setProfileBusy(true);
    try {
      const result = await ImagePicker.launchImageLibraryAsync({ mediaTypes: ['images'], allowsEditing: false, quality: 0.8, base64: Platform.OS === 'web' });
      if (result.canceled || !result.assets[0]) return;
      const uri = await keepAvatar(result.assets[0].uri, result.assets[0].base64);
      await saveProfile(phone, { nickname, avatar: uri });
      setAvatarUri(uri); setPanel(''); toast.show('头像已更新');
    } catch { toast.show('头像更新失败，请重试'); }
    finally { profileOperation.current = false; setProfileBusy(false); }
  }
  async function updateNickname() {
    if (profileOperation.current || !profileReady) return;
    const value = draft.trim();
    if (!value) { toast.show('请输入昵称'); return; }
    profileOperation.current = true; setProfileBusy(true);
    try { await saveProfile(phone, { nickname: value, avatar: avatarUri }); setNickname(value); setPanel(''); toast.show('昵称已更新'); }
    catch { toast.show('昵称保存失败，请重试'); }
    finally { profileOperation.current = false; setProfileBusy(false); }
  }
  const [panel, setPanel] = useState('');
  const [preferences, setPreferences] = useState(defaultPreferences);
  const [preferencesReady, setPreferencesReady] = useState(false);
  const [unbinding, setUnbinding] = useState(false);
  useEffect(() => { if (!signedIn) { setPreferences(defaultPreferences); setPreferencesReady(false); return; } let active = true; setPreferencesReady(false); void loadPhotoPreferences(phone, binding).then(value => { if (active) { setPreferences(value); setPreferencesReady(true); } }).catch(() => toast.show('照片偏好读取失败，请重新打开页面')); return () => { active = false; }; }, [phone, binding]);
  const [photoPermission, setPhotoPermission] = useState(preview ? '全部照片' : '未开启');
  const [likes, setLikes] = useState<string[]>(drops.filter(d => d.liked).map(d => d.id));
  const calendar = useRef<ScrollView>(null);
  const calendarPosition = useRef<string | undefined>(undefined);
  const homeScroll = useRef<ScrollView>(null);
  const date = preview ? new Date(2026, 11, 20) : new Date();
  const updatePermission = async () => {
    if (Platform.OS === 'web') return;
    try { const result = await MediaLibrary.getPermissionsAsync(false, ['photo']); setPhotoPermission(result.accessPrivileges === 'limited' ? '部分照片' : result.granted ? '全部照片' : '未开启'); } catch { /* Keep the last known status. */ }
  };
  useEffect(() => { void updatePermission(); const listener = AppState.addEventListener('change', state => { if (state === 'active') void updatePermission(); }); return () => listener.remove(); }, []);
  useEffect(() => { const listener = BackHandler.addEventListener('hardwareBackPress', () => { if (panel) { if (!unbinding) setPanel(''); return true; } return false; }); return () => listener.remove(); }, [panel, unbinding]);
  const openDeviceBinding = () => {
    // A confirmed empty binding goes straight to the same full-screen flow as
    // onboarding. Existing/uncertain bindings keep their management sheet.
    if (!binding && !deviceId && !deviceName && !bindingError) {
      setPanel(''); onAddDevice(); return;
    }
    onRefreshBinding?.(); open('设备绑定');
  };
  const open = (name: string) => { if (!signedIn && name === '照片偏好') { requireLogin(); return; } if (!signedIn && name === '账号与安全') { login(); return; } setDraft(nickname); setPanel(name); };
  const permissionAction = () => {
    if (Platform.OS === 'web') { toast.show('请在手机上管理照片访问权限'); return; }
    if (photoPermission === '未开启') onPhotoPermission();
    else void Linking.openSettings().catch(() => toast.show('无法打开系统设置，请手动前往设置'));
  };
  const likesRef = useRef(likes); likesRef.current = likes;
  const toggleLike = (id: string) => {
    if (!historyReady && !preview) return;
    const previous = likesRef.current;
    const next = previous.includes(id) ? previous.filter(item => item !== id) : [...previous, id];
    likesRef.current = next; setLikes(next);
    if (!preview) void storeLikes(phone, next).catch(() => { toast.show('收藏保存失败，请重试'); });
  };
  const renderDrop = (drop: Drop, onOpen?: () => void) => <View key={drop.id} style={s.photoCard}><Pressable accessibilityRole="button" accessibilityLabel="查看投屏详情" onPress={onOpen} style={StyleSheet.absoluteFillObject}><Image source={drop.image} contentFit="cover" style={[StyleSheet.absoluteFillObject, preview && { transform: [{ scaleX: -1 }] }]} /></Pressable><Pressable accessibilityRole="button" accessibilityLabel={likes.includes(drop.id) ? '取消收藏' : '收藏这次EchO'} accessibilityState={{ selected: likes.includes(drop.id) }} onPress={() => toggleLike(drop.id)} hitSlop={8} style={s.heart}>{likes.includes(drop.id) ? <Text style={{ color: '#fff', fontSize: 18 }}>♥</Text> : <Image source={a.heart} style={{ width: 14.4, height: 14.4 }} />}</Pressable></View>;
  const pendingCard = !!displayStatus?.task && displayStatus.task.state !== 'succeeded';
  const pendingDate = new Date(displayStatus?.task?.startedAt || date);
  const calendarKey = pendingCard ? displayStatus!.task!.id : drops.at(-1)?.id || '';
  const calendarOffset = preview ? (drops.length > 1 ? 183 : 0) : Math.max(0, drops.length - 1 + (pendingCard ? 1 : 0)) * 183;
  const progressCard = <View accessibilityLabel="本次投屏进度" style={{ marginTop: 14, width: 155, height: 220, borderRadius: 26, backgroundColor: '#141418', overflow: 'hidden' }}>{displayStatus?.task?.previewUri && <Image source={{ uri: displayStatus.task.previewUri }} contentFit="cover" style={StyleSheet.absoluteFillObject} />}<View style={[StyleSheet.absoluteFillObject, displayStatus?.task?.previewUri ? { backgroundColor: '#0009' } : undefined]}><DisplayProgress status={displayStatus} /></View></View>;
  const days = [-1, 0, 1].map(offset => { const day = new Date(date); day.setDate(day.getDate() + offset); return day; });
  return <View style={s.root}>
    <StatusBar style="light" />
    <HomeStack.Navigator screenOptions={pushScreenOptions}>
    <HomeStack.Screen name="HomeFeed">{({ navigation }) => <View style={[s.root, { backgroundColor: '#141418' }]}>

      <ScrollView bounces={false} alwaysBounceVertical={false} overScrollMode="never" ref={homeScroll} showsVerticalScrollIndicator={false} contentInsetAdjustmentBehavior="never" contentContainerStyle={{ flexGrow: 1 }}>
        <View style={{ backgroundColor: '#000', paddingTop: insets.top + 66 }}>
        <View pointerEvents="none" style={s.dotField}>{Array.from({ length: 1100 }, (_, i) => <View key={i} style={{ position: 'absolute', left: (i % Math.ceil(width / 19)) * 19, top: Math.floor(i / Math.ceil(width / 19)) * 19, width: 3, height: 3, borderRadius: 2, backgroundColor: '#ffffff14' }} />)}</View>
        <Heading title="我的EchO日历" onPress={() => navigation.navigate('Calendar')} />
        <View style={s.timeline}><View style={s.timelineRule} />{!historyReady ? <View style={{ flex: 1, alignItems: 'center', justifyContent: 'center' }}><BrandLoading /></View> : drops.length ? <ScrollView ref={calendar} contentOffset={{ x: calendarOffset, y: 0 }} onContentSizeChange={() => { if (calendarPosition.current === undefined) { calendarPosition.current = calendarKey; return; } if (calendarPosition.current !== calendarKey) { calendarPosition.current = calendarKey; calendar.current?.scrollTo({ x: calendarOffset, animated: true }); } }} horizontal showsHorizontalScrollIndicator={false} snapToInterval={183} decelerationRate="fast" contentContainerStyle={{ paddingHorizontal: (width - 155) / 2, gap: 28 }}>{drops.map(drop => { const day = new Date(drop.date); return <View key={drop.id} style={{ width: 155, alignItems: 'center' }}><Image source={a.dot} style={{ width: 4, height: 4 }} /><Text style={s.day}>{String(day.getDate()).padStart(2, '0')}</Text><Text style={s.calendarMonth}>{day.getMonth() + 1}月</Text><View style={{ marginTop: 14 }}>{renderDrop(drop, () => navigation.navigate('DropDetail', { id: drop.id }))}</View></View>; })}{pendingCard && <View style={{ width: 155, alignItems: 'center' }}><Image source={a.dot} style={{ width: 4, height: 4 }} /><Text style={s.day}>{String(pendingDate.getDate()).padStart(2, '0')}</Text><Text style={s.calendarMonth}>{pendingDate.getMonth() + 1}月</Text>{progressCard}</View>}</ScrollView> : <ScrollView horizontal bounces={false} showsHorizontalScrollIndicator={false} snapToInterval={183} decelerationRate="fast" contentOffset={{ x: 183, y: 0 }} contentContainerStyle={{ paddingHorizontal: (width - 155) / 2, gap: 28 }}>{days.map((day, index) => <View key={day.toISOString()} style={{ width: 155, alignItems: 'center' }}><Image source={a.dot} style={{ width: 4, height: 4 }} /><Text style={s.day}>{String(day.getDate()).padStart(2, '0')}</Text><Text style={s.calendarMonth}>{day.getMonth() + 1}月</Text>{index === 1 && pendingCard ? progressCard : <View accessibilityLabel="等待首次投屏" style={{ marginTop: 14, width: 155, height: 220, borderRadius: 26, backgroundColor: '#141418' }} />}</View>)}</ScrollView>}</View>
        {onPublish && <View style={{ marginHorizontal: 20, marginTop: 0, marginBottom: 32 }}>
          <DisplayButton loading={displayInFlight}
            label={displayInFlight ? displayButtonLabel : !deviceName ? '连接设备' : displayTaskOpen || displayPending ? displayButtonLabel : photoPermission === '未开启' ? '开启相册权限' : '更新投屏'}
            onPress={primaryAction} />
        </View>}
        <View style={s.heading}><Text style={s.headingText}>精选主题 Themes</Text></View>
        <ThemeCard />
        </View>
        <View style={{ backgroundColor: '#000', flexGrow: 1 }}><MoreThemes bottomInset={insets.bottom} preview={preview} loading={displayInFlight || !!checkingTheme} busy={displayInFlight || !!checkingTheme || needsReceipt} activeTheme={displayInFlight ? activeTheme : checkingTheme} progressLabel={displayInFlight ? displayButtonLabel : ''} onDrop={themeDrop} /></View>
      </ScrollView>
      <FixedNavigation top={insets.top} height={66}><View style={s.header}><Pressable accessibilityRole="button" accessibilityLabel="今天的EchO日历" onPress={() => navigation.navigate('Calendar')} style={s.date}><BlurView pointerEvents="none" tint="dark" intensity={70} style={StyleSheet.absoluteFillObject} /><View pointerEvents="none" style={[StyleSheet.absoluteFillObject, { backgroundColor: "#ffffff1a" }]} /><Text style={s.dateDay}>{date.getDate()}</Text><Text style={s.month}>{date.toLocaleString('en-US', { month: 'short' }).toUpperCase()}</Text></Pressable><View pointerEvents="none" style={{ position: 'absolute', left: (width - 73) / 2, top: 13 }}><VectorArtwork source={a.logo} width={73} height={73 * 116.506 / 320.648} intrinsicWidth={320.648} intrinsicHeight={116.506} /></View><Pressable accessibilityRole="button" accessibilityLabel="me 个人管理" onPress={() => navigation.navigate('Profile')} style={s.me}><BlurView pointerEvents="none" tint="dark" intensity={70} style={StyleSheet.absoluteFillObject} /><View pointerEvents="none" style={[StyleSheet.absoluteFillObject, { backgroundColor: "#ffffff1a" }]} />{<Avatar uri={signedIn ? avatarUri : undefined} size={24} />}<Text style={s.meText}>me</Text></Pressable></View></FixedNavigation>
    </View>}</HomeStack.Screen>
    <HomeStack.Screen name="Profile">{({ navigation }) => <View style={s.root}><ScrollView bounces={false} alwaysBounceVertical={false} overScrollMode="never" showsVerticalScrollIndicator={false} contentInsetAdjustmentBehavior="never" contentContainerStyle={[s.profileContent, { paddingTop: insets.top, paddingBottom: insets.bottom + 40 }]}>
      <View pointerEvents="none" style={StyleSheet.absoluteFillObject}><Image source={artwork.pixels} style={{ position: 'absolute', right: 40, top: -50, width: 82, height: 122, opacity: 0.3, transform: [{ rotate: '180deg' }] }} /><Image source={artwork.redStar} style={{ position: 'absolute', left: 4, top: 460, width: 117, height: 54, opacity: 0.3 }} /><Image source={artwork.purpleStar} style={{ position: 'absolute', left: width * 0.384, top: 540, width: 134, height: 132, opacity: 0.3 }} /><LinearGradient colors={['#000', '#0000']} style={{ position: 'absolute', top: -54, left: 0, right: 0, height: 100 }} /></View>
      <View style={s.identity}>{signedIn ? <><Pressable accessibilityRole="button" accessibilityLabel="更换头像" disabled={profileBusy || !profileReady} onPress={() => void changeAvatar()}>{<Avatar uri={avatarUri} size={89} />}</Pressable><Text numberOfLines={1} style={s.nickname}>{nickname}</Text></> : <><Image source={require('../../assets/profile/guest-avatar.png')} style={{ width: 89, height: 88 }} /><Pressable accessibilityRole="button" onPress={login} style={{ backgroundColor: '#fff', borderRadius: 99, paddingHorizontal: 20, paddingVertical: 8 }}><Text style={{ fontSize: 14, color: '#000' }}>登录</Text></Pressable></>}</View>
      <View style={s.stats}><Pressable accessibilityRole="button" onPress={() => open('你收藏的')} style={s.stat}><View style={s.fan}>{drops.filter(drop => likes.includes(drop.id)).slice(-3).map((drop, index) => <Image key={drop.id} source={drop.image} contentFit="cover" style={{ position: 'absolute', left: 70 - index * 32, top: 7, width: 60, height: 80, borderRadius: 14, transform: [{ rotate: `${(index - 1) * 8}deg` }] }} />)}{!drops.some(drop => likes.includes(drop.id)) && <View accessible accessibilityLabel="还没有收藏的投屏" style={StyleSheet.absoluteFillObject}>{[{ x: 77.57, rotation: -2.28 }, { x: 37.87, rotation: 8.17 }, { x: -1.28, rotation: -8.7 }].map(({ x, rotation }) => <View key={x} style={{ position: 'absolute', left: x, top: 7, width: 60, height: 80, borderRadius: 14, borderWidth: 4, borderColor: '#141418', backgroundColor: '#27272a', transform: [{ rotate: `${rotation}deg` }] }} />)}</View>}</View><Text style={s.bold14}>你收藏的</Text><Text style={s.statCaption}>投屏 · {drops.filter(drop => likes.includes(drop.id)).length}</Text></Pressable><Pressable accessibilityRole="button" onPress={() => open('累计展示')} style={s.stat}><View style={s.activity}>{Array.from({ length: 35 }, (_, i) => <View key={i} style={[s.activityCell, i < 3 && { opacity: 0 }]}>{i >= 3 && i < displayDays + 3 && drops.length > 0 && <Image source={drops[(i - 3) % drops.length].image} style={{ width: 14, height: 14, borderRadius: 5 }} />}</View>)}</View><Text style={s.bold14}>累计展示</Text><Text style={s.statCaption}>{displayDays}天</Text></Pressable></View>
      <View style={s.group}><Row label="照片访问权限" value={photoPermission} onPress={permissionAction} /><Row label="投屏偏好" value={signedIn ? preferenceSummary(preferences) : '默认'} onPress={() => open('照片偏好')} /><Row label="设备绑定" value={bindingError ? '状态待确认' : deviceName || '未绑定'} onPress={openDeviceBinding} /><Row label="设备共用" value={preview ? '1人' : '未设置'} onPress={() => open('设备共用')} /></View>
      <View style={s.group}>{signedIn && <><Row label="头像" avatar avatarUri={avatarUri} disabled={profileBusy || !profileReady} onPress={() => void changeAvatar()} /><Row label="昵称" disabled={!profileReady || profileBusy} value={nickname} onPress={() => open('昵称')} /></>}<Row label="账号与安全" value={!signedIn ? '去登录' : phone ? `${phone.slice(0, 3)}****${phone.slice(-4)}` : '未登录'} onPress={() => open('账号与安全')} /></View>
      <View style={s.group}><Row label="自动同步与换图" value="每天 05:00" onPress={() => open('自动同步')} /><Row label="开屏画面" onPress={() => open('开屏画面')} /><Row label="版本信息" onPress={() => open('版本信息')} /><Row label="联系我们" onPress={() => open('联系我们')} /></View>
      {onResetOnboarding && <View style={s.group}><Row label="重置首次使用引导" disabled={loggingOut} onPress={requestOnboardingReset} /></View>}
      {signedIn && onLogout && <Pressable accessibilityRole="button" disabled={loggingOut} onPress={() => void logout()} style={[s.group, { alignItems: 'center', paddingVertical: 22, opacity: loggingOut ? .5 : 1 }]}><Text style={s.rowLabel}>{loggingOut ? '正在退出…' : '退出登录'}</Text></Pressable>}
    </ScrollView><FixedNavigation top={insets.top} height={40}><Pressable accessibilityRole="button" accessibilityLabel="返回主页" onPress={() => navigation.goBack()} style={s.back}><Image source={a.back} style={{ width: 24, height: 24 }} /></Pressable></FixedNavigation></View>}</HomeStack.Screen>
    <HomeStack.Screen name="Calendar">{({ navigation }) => <DropCalendar drops={drops} likes={likes} onLike={toggleLike} onBack={() => navigation.goBack()} />}</HomeStack.Screen>
    <HomeStack.Screen name="DropDetail">{({ navigation, route }) => { const drop = drops.find(item => item.id === route.params.id); return <View style={[s.root, { paddingTop: insets.top, paddingBottom: insets.bottom }]}>
      <View style={s.detailHeader}><Pressable accessibilityLabel="返回EchO日历" onPress={() => navigation.goBack()}><Image source={a.back} style={{ width: 24, height: 24 }} /></Pressable><Text style={s.headingText}>{drop ? new Date(drop.date).toLocaleDateString('zh-CN') : '投屏详情'}</Text><View>{drop && <DownloadDropButton source={drop.image} />}</View></View>
      {drop ? <><Image source={drop.image} contentFit="contain" style={{ flex: 1, marginHorizontal: 16 }} /><Pressable accessibilityRole="button" onPress={() => toggleLike(drop.id)} style={[s.save, { margin: 20 }]}><Text>{likes.includes(drop.id) ? '♥ 已收藏 · 点击取消' : '♡ 收藏这次EchO'}</Text></Pressable></> : <Text style={s.emptyText}>这张投屏暂不可用</Text>}
    </View>; }}</HomeStack.Screen>
    </HomeStack.Navigator>
    <BottomSheet focusInput={panel === '昵称' ? nicknameInput : undefined} dismissible={!unbinding && !profileBusy && !preferencesBusy} keyboardAware={panel === '自动同步'} tall={panel === '照片偏好'} blurBackdrop visible={!!panel} onClose={() => { if (!unbinding) setPanel(''); }}>
      <View accessibilityViewIsModal style={[s.panel, (panel === '照片偏好' || panel === '设备绑定') && s.designPanel, panel === '照片偏好' && { height: preferenceSheetHeight(height) }]}><View style={s.sheetHandle} />{panel !== '设备绑定' && panel !== '检查设备' && panel !== '照片偏好' && <View style={s.panelHeader}><Text style={s.nickname}>{panel}</Text></View>}
        {panel === '连接网络' ? <NetworkHelpPanel onRestored={() => { setPanel(''); onResumeDisplay?.(); }} /> : panel === '检查设备' && binding ? <DeviceCheckPanel binding={binding} onConfigure={() => { setPanel(''); onConfigureDevice?.(); }} onNetwork={() => setPanel('连接网络')} /> : panel === '开屏画面' ? <><Text style={s.panelText}>将设备屏幕临时切换为开屏画面，不读取相册。之后可通过更新投屏或主题 Drop 换回照片。</Text><Image source={require('../../assets/testing/default-display.jpg')} contentFit="contain" style={{ width: '100%', height: 220, marginBottom: 16 }} /><DisplayButton loading={displayInFlight} disabled={displayInFlight} label={displayInFlight ? displayButtonLabel : needsReceipt ? displayButtonLabel : '投屏开屏画面'} onPress={() => { if (!deviceName) { setPanel(''); onAddDevice(); } else { setPanel(''); onPublishDefault?.(); } }} /></> : panel === '照片偏好' ? preferencesReady ? <PhotoPreferencesPanel onBusyChange={setPreferencesBusy} phone={phone} binding={binding} value={preferences} onSave={async value => { try { await savePhotoPreferences(phone, value, binding); setPreferences(value); toast.show('偏好已保存'); } catch { throw new Error('照片偏好保存失败，请重试'); } }} /> : <><PhotoPreferencesTitle /><Text style={s.panelText}>正在读取照片偏好…</Text></> : panel === '设备绑定' ? <DeviceBindingPanel onCheck={() => setPanel('检查设备')} name={deviceName} error={bindingError} busy={unbinding} onRefresh={onRefreshBinding} onConnect={() => { setPanel(''); onAddDevice(); }} onUnbind={onUnbind ? async () => { if (unbindOperation.current) return; unbindOperation.current = true; setUnbinding(true); try { await onUnbind(); setPanel(''); toast.show('设备已解绑'); } catch (error) { toast.show(error instanceof Error ? error.message : '解绑失败，请重试'); throw error; } finally { unbindOperation.current = false; setUnbinding(false); } } : undefined} /> : panel === '自动同步' ? <><Text style={s.panelText}>每天当地时间 05:00 同步相册并生成新的投屏画面。后台运行由系统调度，错过时间后将在下次运行时补执行。首页仍可手动同步。

自动同步测试：模拟明天的时间，不修改手机时间和正式计划。到达 05:00 会实际同步相册并投屏。</Text><TextInput accessibilityLabel="模拟时间，小时和分钟" value={simulatedTime} onChangeText={setSimulatedTime} placeholder="05:00" placeholderTextColor="#777" style={s.input} /><Pressable disabled={displayLocked || !onTestSchedule} style={s.save} onPress={() => { if (!/^([01]\d|2[0-3]):[0-5]\d$/.test(simulatedTime)) { toast.show('请输入有效时间，例如 05:00'); return; } const [hour, minute] = simulatedTime.split(':').map(Number); const date = new Date(); date.setDate(date.getDate() + 1); date.setHours(hour, minute, 0, 0); onTestSchedule?.(date); }}><Text>{displayLocked ? displayButtonLabel : '按模拟时间测试（会实际投屏）'}</Text></Pressable><Text style={s.panelText}>{displayMessage}</Text></> : panel === '昵称' ? <><TextInput ref={nicknameInput} editable={profileReady && !profileBusy} accessibilityLabel="昵称" maxLength={24} value={draft} onChangeText={setDraft} style={s.input} placeholder="输入昵称" placeholderTextColor="#777" returnKeyType="done" submitBehavior="submit" onSubmitEditing={() => void updateNickname()} /><Text style={[s.panelText, { paddingTop: 10, paddingBottom: 0 }]}>最多 24 个字符</Text><Pressable accessibilityRole="button" disabled={profileBusy || !profileReady} style={s.save} onPress={() => void updateNickname()}><Text>{profileBusy ? '正在保存…' : '保存'}</Text></Pressable></> : (panel === '你收藏的' || panel === '投屏日历') ? <ScrollView horizontal contentContainerStyle={{ gap: 16, padding: 8 }}>{(panel === '你收藏的' ? drops.filter(d => likes.includes(d.id)) : drops).map(drop => renderDrop(drop))}{!(panel === '你收藏的' ? likes.length : drops.length) && <Text style={s.panelText}>{panel === '你收藏的' ? '还没有收藏的投屏，点击照片上的爱心即可收藏。' : '还没有投屏记录，连接设备后将在这里展示。'}</Text>}</ScrollView> : <Text style={s.panelText}>{panel === '版本信息' ? 'EchO0o\n版本 1.0.0' : panel === '累计展示' ? `已累计展示 ${displayDays} 天` : panel === '账号与安全' ? phone === DEVICE_LOCAL ? '当前通过本机配对凭据管理设备。' : `当前手机号：${phone ? phone.slice(0, 3) + '****' + phone.slice(-4) : '未登录'}\n账号管理功能尚未接入。` : panel === '照片偏好' ? '当前使用默认照片偏好，更多偏好设置即将开放。' : panel === '设备共用' ? '设备共享功能尚未开放。' : panel === '联系我们' ? '联系方式将在正式上线时提供。' : '此主题的生成与投屏功能尚未接入。'}</Text>}
        {(panel === '更多主题' || panel === '圣诞特别限定') && <ThemeCard />}
      </View>
    </BottomSheet>
  </View>;
}
const s = StyleSheet.create({
  root: { flex: 1, backgroundColor: '#000' },
  detailHeader: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', padding: 20 },
  header: { height: 66, flexDirection: 'row', alignItems: 'flex-start', justifyContent: 'space-between', paddingHorizontal: 20, paddingTop: 0 },
  date: { width: 32, height: 51, borderRadius: 16, overflow: 'hidden', alignItems: 'center', justifyContent: 'center' }, dateDay: { color: '#fff', fontFamily: 'ClashMedium', fontSize: 14 }, month: { color: '#aaa', fontFamily: 'ClashLight', fontSize: 10 },
  me: { width: 50, height: 50, borderRadius: 12, overflow: 'hidden', alignItems: 'center', paddingTop: 6, gap: 2 }, meText: { color: '#fff', fontFamily: 'ClashMedium', fontSize: 12, lineHeight: 12 },
  dotField: { ...StyleSheet.absoluteFillObject, overflow: 'hidden' }, heading: { height: 20, marginHorizontal: 20, flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between' }, headingText: { color: '#fff', fontSize: 16, fontWeight: '600' },
  timeline: { height: 271, marginTop: 32, marginBottom: 32 }, timelineRule: { position: 'absolute', top: 2, left: 0, right: 0, height: 1, backgroundColor: '#ffffff29' }, day: { color: '#fff', fontSize: 14, lineHeight: 20, fontWeight: '700', marginTop: 4 }, calendarMonth: { color: '#fff', fontSize: 10, lineHeight: 14, marginTop: -4 }, emptyDates: { flexDirection: 'row', justifyContent: 'space-between', paddingHorizontal: 3 }, empty: { alignItems: 'center', marginTop: 70, gap: 19 }, emptyText: { color: '#ffffff5c', fontSize: 14, lineHeight: 17, textAlign: 'center' },
  photoCard: { width: 155, height: 219, borderRadius: 24, overflow: 'hidden' }, heart: { position: 'absolute', bottom: 10, right: 10, width: 24, height: 24, backgroundColor: '#2e2e2e', borderRadius: 24, alignItems: 'center', justifyContent: 'center' },
  theme: { marginHorizontal: 5, marginTop: 16, borderRadius: 32, backgroundColor: '#141418', overflow: 'hidden' }, themeTop: { position: 'absolute', left: 20, top: 10, flexDirection: 'row', gap: 10, alignItems: 'center' }, themeDate: { width: 30, height: 39, borderRadius: 20, backgroundColor: '#fff', alignItems: 'center', justifyContent: 'center' }, black: { fontFamily: 'ClashMedium', fontSize: 14 }, monthDark: { fontSize: 10, fontFamily: 'ClashLight', color: '#555' }, bold14: { color: '#fff', fontSize: 14, fontWeight: '600' }, pics: { color: '#ffffffcc', fontSize: 16, fontFamily: 'ClashLight' }, caption: { color: '#fff', fontSize: 14, fontFamily: 'ClashMedium' }, themeCaption: { position: 'absolute', left: 20, top: 201, gap: 3 }, drop: { position: 'absolute', left: 310, top: 212.61, height: 26, width: 58, borderRadius: 99, backgroundColor: '#fff', justifyContent: 'center', alignItems: 'center' }, dropText: { fontSize: 16, fontFamily: 'ClashBold' }, more: { marginTop: 16, backgroundColor: '#141418', borderRadius: 50, paddingHorizontal: 25, paddingVertical: 24 },
  profileContent: { paddingHorizontal: 12, paddingBottom: 40 }, back: { position: 'absolute', left: 20, top: 0, width: 40, height: 40, borderRadius: 16, backgroundColor: '#141418', justifyContent: 'center', alignItems: 'center', zIndex: 1 }, identity: { alignItems: 'center', paddingTop: 40, gap: 12, height: 200 }, nickname: { fontSize: 20, fontFamily: 'ClashMedium', color: '#fff', maxWidth: '80%' }, stats: { flexDirection: 'row', gap: 12, marginBottom: 12 }, stat: { flex: 1, height: 166, backgroundColor: '#141418', borderRadius: 32, alignItems: 'center', paddingTop: 16 }, fan: { width: 134, height: 94, marginBottom: 12 }, statCaption: { fontSize: 11, fontFamily: 'ClashLight', color: '#ffffff99', marginTop: 2 }, activity: { width: 134, height: 94, flexDirection: 'row', flexWrap: 'wrap', gap: 6, marginBottom: 12 }, activityCell: { width: 14, height: 14, borderRadius: 5, backgroundColor: '#27272a' }, group: { backgroundColor: '#141418', borderRadius: 32, paddingVertical: 12, marginBottom: 12 }, row: { paddingHorizontal: 20, minHeight: 52, flexDirection: 'row', alignItems: 'center', gap: 8 }, rowLabel: { color: '#fff', fontSize: 16, lineHeight: 24 }, rowValue: { flex: 1, color: '#ffffffb8', fontSize: 16, fontFamily: 'ClashRegular', textAlign: 'right' }, chevron: { color: '#ffffff33', fontSize: 25, width: 10 },
  designPanel: { marginHorizontal: 5, marginBottom: 5, borderRadius: 50, paddingHorizontal: 15, paddingBottom: 36 },
  sheetHandle: { position: 'absolute', top: 8, width: 33, height: 4, borderRadius: 10, alignSelf: 'center', backgroundColor: '#ffffff21' },
  modalMask: { flex: 1, backgroundColor: '#000a', justifyContent: 'flex-end' }, panel: { backgroundColor: '#141418', borderTopLeftRadius: 32, borderTopRightRadius: 32, padding: 20, paddingBottom: 40, flexShrink: 1 }, panelHeader: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', marginBottom: 16 }, close: { padding: 12 }, panelText: { color: '#aaa', fontSize: 15, lineHeight: 24, paddingBottom: 20, maxWidth: 320 }, input: { color: '#fff', backgroundColor: '#ffffff12', borderRadius: 16, padding: 16, fontSize: 18 }, save: { padding: 16, marginTop: 16, alignItems: 'center', borderRadius: 99, backgroundColor: '#fff' },
});
