import { AppAlert } from '../components/AppDialog';
import { completeGuestUpgrade } from './guestUpgrade';
import { DEVICE_LOCAL } from './loginSession';
import { isAlbumSyncRunning } from '../display/automation';
import { createNativeStackNavigator, NativeStackNavigationProp } from '@react-navigation/native-stack';
import { pushScreenOptions } from '../navigation/options';
import React, { useEffect, useMemo, useRef, useState } from 'react';
import { Animated, AppState, Keyboard, KeyboardAvoidingView, Platform, Pressable, ScrollView, StyleSheet, Text, TextInput, View, useWindowDimensions } from 'react-native';
import { Image } from 'expo-image';
import { BlurView } from 'expo-blur';
import { phoneRegions, type PhoneRegion, canRequestCode } from './phoneRegions';
import { StatusBar } from 'expo-status-bar';
import { useToast } from '../components/Toast';
import { artwork } from '../opening/assets';
import { rememberLogin } from './loginSession';
import { authRequest, createSmsAuth } from './smsAuth';
import type { Challenge } from './authTypes';
import { digitsOnly, isValidPhone } from './phoneNumber';
import { loadAccountCredential, saveAccountCredential } from '../display/displayStorage';
import { provisionApiBase } from '../device/provisioningSession';
import { useSafeAreaInsets } from 'react-native-safe-area-context';
import { DisplayButton } from '../components/DisplayButton';
import { FixedNavigation } from '../components/FixedNavigation';
import { BrandFrame } from '../components/BrandFrame';

const backIcon = require('../../assets/login/back.svg');
const countryArrow = require('../../assets/login/country-arrow.svg');

type LoginPages = { Phone: undefined; Code: undefined };
const LoginStack = createNativeStackNavigator<LoginPages>();

export function PhoneLogin({ onBack, onContinue, request = authRequest, entrance, showBrandFrame = true }: { entrance?: Animated.Value; showBrandFrame?: boolean; onBack: () => void; onContinue: (phone: string) => void; request?: typeof authRequest }) {
  const entranceStyle = useMemo(() => entrance ? {
    opacity: entrance.interpolate({ inputRange: [.46, .86], outputRange: [0, 1], extrapolate: 'clamp' }),
    transform: [{ translateY: entrance.interpolate({ inputRange: [.46, 1], outputRange: [36, 0], extrapolate: 'clamp' }) }],
  } : { opacity: 1, transform: [{ translateY: 0 }] }, [entrance]);
  const [phone, setPhone] = useState('');
  const [region, setRegion] = useState<PhoneRegion>(phoneRegions[0]);
  const loginCompleted = useRef(false);
  const [code, setCode] = useState('');
  const [challenge, setChallenge] = useState<Challenge | null>(null);
  const [now, setNow] = useState(Date.now());
  const [busy, setBusy] = useState(false);
  const [verifying, setVerifying] = useState(false);
  const toast = useToast();
  const [countryOpen, setCountryOpen] = useState(false);
  const [focused, setFocused] = useState(false);
  const [service] = useState(() => createSmsAuth(request));
  const submitting = useRef(false);
  const mounted = useRef(true);
  const otp = useRef<TextInput>(null);
  const codePageActive = useRef(false);
  const { width, height } = useWindowDimensions();
  const pageWidth = Math.min(width, 430);
  const ratio = pageWidth / 393;
  const insets = useSafeAreaInsets();
  const headerTop = Math.max(insets.top, 54 * ratio);
  const remaining = region.code === '86' ? Math.max(0, Math.ceil((service.resendAt(phone) - now) / 1000)) : 0;
  const phoneReady = canRequestCode(phone, region);

  useEffect(() => {
    mounted.current = true;
    return () => { mounted.current = false; };
  }, []);
  useEffect(() => {
    const refresh = () => setNow(Date.now());
    const timer = setInterval(refresh, 500);
    const subscription = AppState.addEventListener('change', refresh);
    return () => { clearInterval(timer); subscription.remove(); };
  }, []);

  useEffect(() => {
    if (busy || !codePageActive.current) return;
    const frame = requestAnimationFrame(() => otp.current?.focus());
    return () => cancelAnimationFrame(frame);
  }, [busy, challenge]);

  const send = async (onSent?: () => void) => {
    if (submitting.current || loginCompleted.current || !phoneReady || countryOpen || service.resendAt(phone) > Date.now()) return;
    if (!isValidPhone(phone)) return toast.show('请输入正确的11位手机号');
    submitting.current = true; setBusy(true); toast.hide();
    try {
      const result = await service.send(phone);
      if (!mounted.current) return;
      setChallenge(result); setNow(Date.now()); setCode(''); onSent?.();
    } catch (reason) {
      if (mounted.current) toast.show(reason instanceof Error ? reason.message : '发送失败，请重试');
    } finally { submitting.current = false; if (mounted.current) { setNow(Date.now()); setBusy(false); } }
  };

  const verify = async (submittedCode = code) => {
    if (submitting.current || loginCompleted.current || !codePageActive.current || !challenge) return;
    if (!/^[0-9]{6}$/.test(submittedCode)) return;
    submitting.current = true; setBusy(true); setVerifying(true); toast.hide();
    try {
      if (isAlbumSyncRunning()) throw new Error('当前投屏任务尚未完成，请完成后再登录以保留任务状态');
      let legacy = Platform.OS === 'web' ? null : await loadAccountCredential(phone);
      let mergeConsent = false;
      if (Platform.OS !== 'web') {
        const guest = await loadAccountCredential(DEVICE_LOCAL);
        if (guest?.apiBase === provisionApiBase) {
          const consent = await new Promise<boolean>(resolve => AppAlert.alert('关联本机设备与照片？', '将本机已有的设备、已同步照片、投屏记录与收藏关联到登录账号，已有账号数据会保留。', [
            { text: '暂不关联', style: 'cancel', onPress: () => resolve(false) },
            { text: '关联并登录', onPress: () => resolve(true) },
          ]));
          if (consent) { legacy = guest; mergeConsent = true; }
        }
      }
      const session = await service.verify(phone, submittedCode, legacy && legacy.apiBase === provisionApiBase ? legacy.accountToken : undefined);
      if (Platform.OS !== 'web') await saveAccountCredential(phone, { accountToken: session.accountToken, apiBase: session.apiBase });
      await rememberLogin(session);
      if (Platform.OS !== 'web' && legacy) {
        try {
          const upgraded = await completeGuestUpgrade(session, mergeConsent);
          if (!upgraded && legacy.accountToken !== session.accountToken)
            AppAlert.alert('本机数据已保留', '本次未关联本机设备与照片，原数据仍保留。');
        } catch { AppAlert.alert('数据衔接暂未完成', '登录已成功，设备与照片尚未完成合并。原数据已保留，返回 App 后会继续重试。'); }
      }
      loginCompleted.current = true;
      if (mounted.current) { Keyboard.dismiss(); onContinue(phone); }
    } catch (reason) {
      if (mounted.current) toast.show(reason instanceof Error ? reason.message : '验证失败，请重试');
    } finally { submitting.current = false; if (mounted.current) { setBusy(false); setVerifying(false); } }
  };

  const goBack = (step: 'phone' | 'code', navigation: NativeStackNavigationProp<LoginPages>) => {
    if (busy) return;
    Keyboard.dismiss(); toast.hide(); setCountryOpen(false);
    if (step === 'phone') onBack();
    else { setCode(''); navigation.goBack(); }
  };

  const renderPage = (step: 'phone' | 'code', navigation: NativeStackNavigationProp<LoginPages>) => <View style={s.root}>
    <StatusBar style="light" />
    <View pointerEvents="none" accessibilityElementsHidden importantForAccessibility="no-hide-descendants"
      style={[s.decorations, { width: pageWidth, height: Math.max(height, 852 * ratio) }]}>
      <Image source={artwork.pixels} contentFit="fill" style={{ position: 'absolute', left: 271 * ratio, top: .55 * ratio, width: 82 * ratio, height: 121.45 * ratio, opacity: .3, transform: [{ rotate: '180deg' }] }} />
      <Image source={artwork.redStar} contentFit="fill" style={{ position: 'absolute', left: 4 * ratio, top: 511 * ratio, width: 117 * ratio, height: 54 * ratio, opacity: .3 }} />
      <Image source={artwork.purpleStar} contentFit="fill" style={{ position: 'absolute', left: 151 * ratio, top: 598 * ratio, width: 134 * ratio, height: 132 * ratio, opacity: .3 }} />
    </View>
    <KeyboardAvoidingView style={s.flex} behavior={Platform.OS === 'ios' ? 'padding' : undefined}>
      <ScrollView keyboardShouldPersistTaps="handled" contentContainerStyle={s.scroll}>
        <Animated.View testID="login-form" style={[{ width: pageWidth, minHeight: 520, paddingTop: headerTop + 40 }, step === 'phone' ? entranceStyle : undefined]}>
          <Text accessibilityRole="header" style={[s.title, { marginTop: 45 * ratio }]}>
            {step === 'phone' ? '输入手机号' : '输入验证码'}
          </Text>
          <View style={{ marginHorizontal: 33 * ratio, marginTop: 50 * ratio }}>
            {step === 'phone' && <View style={s.phoneField}>
              <Pressable accessibilityRole="button" accessibilityLabel={`国家或地区：${region.name} +${region.code}`} accessibilityState={{ expanded: countryOpen, disabled: busy }} disabled={busy} onPress={() => { Keyboard.dismiss(); setCountryOpen(!countryOpen); }} style={s.country}>
                <Text style={s.countryText}>+{region.code}</Text><Image source={countryArrow} style={{ width: 16, height: 16 }} />
              </Pressable>
              <TextInput accessibilityLabel="手机号" value={phone} placeholder="请输入手机号" placeholderTextColor="#ffffff36"
                keyboardType="phone-pad" autoComplete="tel-national" textContentType="telephoneNumber" maxLength={region.maxLength}
                editable={!busy} onChangeText={text => { setPhone(digitsOnly(text).slice(0, region.maxLength)); toast.hide(); }}
                onSubmitEditing={() => void send(() => navigation.navigate('Code'))} selectionColor="#fff" style={s.phoneInput} />
            </View>}
            {step === 'code' && <Pressable accessibilityLabel="输入六位验证码" disabled={busy} onPress={() => otp.current?.focus()} style={s.otpRow}>
              {Array.from({ length: 6 }, (_, index) => <View key={index} style={[s.otpCell, focused && index === Math.min(code.length, 5) && s.otpFocused]}>
                <Text style={s.otpDigit}>{code[index] || ''}</Text>
              </View>)}
              <TextInput ref={otp} accessibilityLabel="验证码" value={code} keyboardType="number-pad" textContentType="oneTimeCode"
                autoFocus autoComplete="one-time-code" maxLength={6} editable={!busy} caretHidden selectionColor="transparent"
                onFocus={() => setFocused(true)} onBlur={() => setFocused(false)}
                onChangeText={text => { const next = digitsOnly(text).slice(0, 6); setCode(next); toast.hide(); if (next.length === 6 && next !== code) void verify(next); }} onSubmitEditing={() => void verify()}
                style={s.otpInput} />
            </Pressable>}
            <DisplayButton loading={busy} spinnerOnly disabled={step === 'phone' ? !phoneReady || remaining > 0 || countryOpen : code.length !== 6}
              label={step === 'phone' ? remaining > 0 ? `${remaining}s后重发` : '获取验证码' : '验证并登录'} style={[s.primary, !busy && (step === 'phone' ? !phoneReady || remaining > 0 || countryOpen : code.length !== 6) && s.primaryDisabled]}
              onPress={step === 'phone' ? () => void send(() => navigation.navigate('Code')) : () => void verify()} />
            {step === 'phone' && !region.smsEnabled && <Text accessibilityLiveRegion="polite" style={s.regionNotice}>该地区短信登录暂未开通</Text>}
            {countryOpen && step === 'phone' && <>
              <Pressable accessibilityLabel="关闭国家或地区选择" onPress={() => setCountryOpen(false)} style={s.countryDismiss} />
              <View accessibilityViewIsModal style={s.countryMenu}>
                <BlurView intensity={70} tint="light" style={StyleSheet.absoluteFill} />
                <ScrollView nestedScrollEnabled keyboardShouldPersistTaps="handled" style={{ maxHeight: 264 }}>
                  {phoneRegions.map(option => <Pressable key={option.id} accessibilityRole="button"
                    accessibilityLabel={`${option.name} +${option.code}${option.smsEnabled ? '' : '，短信登录暂未开通'}`}
                    accessibilityState={{ selected: region.id === option.id }}
                    onPress={() => { setRegion(option); setPhone(''); setCode(''); setChallenge(null); setCountryOpen(false); toast.hide(); }} style={s.countryOption}>
                    <Text style={s.optionCode}>+{option.code}</Text><Text style={s.optionFlag}>{option.flag}</Text><Text style={s.optionName}>{option.name}</Text>
                  </Pressable>)}
                </ScrollView>
              </View>
            </>}
            {step === 'code' && <View style={[s.resendRow, verifying && { opacity: 0 }]} accessibilityElementsHidden={verifying} importantForAccessibility={verifying ? 'no-hide-descendants' : 'auto'}>
              <Pressable accessibilityRole="button" accessibilityState={{ disabled: remaining > 0 || busy }} disabled={remaining > 0 || busy} onPress={() => void send()} hitSlop={10}>
                <Text style={[s.resend, remaining > 0 && s.muted]}>{remaining > 0 ? `${remaining}s后重发` : '重新获取验证码'}</Text>
              </Pressable>
            </View>}
          </View>
        </Animated.View>
      </ScrollView>
    </KeyboardAvoidingView>
    <FixedNavigation top={headerTop} height={40}>
      <View pointerEvents="box-none" style={{ width: pageWidth, alignSelf: 'center' }}>
        <Pressable accessibilityRole="button" accessibilityLabel="返回" accessibilityState={{ disabled: busy }} disabled={busy} onPress={() => goBack(step, navigation)} hitSlop={8} style={[s.back, { marginLeft: 20 * ratio }]}>
          <Image source={backIcon} style={{ width: 24, height: 24 }} />
        </Pressable>
      </View>
    </FixedNavigation>
  </View>;
  return <View style={s.root}><LoginStack.Navigator screenOptions={{ ...pushScreenOptions, gestureEnabled: !busy }}>
    <LoginStack.Screen name="Phone">{({ navigation }) => renderPage('phone', navigation)}</LoginStack.Screen>
    <LoginStack.Screen name="Code" listeners={{ focus: () => { codePageActive.current = true; }, blur: () => { codePageActive.current = false; }, transitionEnd: event => { if (!event.data.closing && codePageActive.current) otp.current?.focus(); } }}>{({ navigation }) => renderPage('code', navigation)}</LoginStack.Screen>
  </LoginStack.Navigator>
    {showBrandFrame && <BrandFrame width={width} height={height} />}
  </View>;
}

const s = StyleSheet.create({
  root: { flex: 1, backgroundColor: '#000', overflow: 'hidden' }, flex: { flex: 1 },
  decorations: { position: 'absolute', alignSelf: 'center' }, scroll: { alignItems: 'center', flexGrow: 1, paddingBottom: 40 },
  back: { width: 40, height: 40, borderRadius: 16, backgroundColor: '#ffffff1a', alignItems: 'center', justifyContent: 'center' },
  title: { color: '#fff', textAlign: 'center', fontSize: 24, lineHeight: 32, fontWeight: '600' },
  phoneField: { height: 64, borderRadius: 20, backgroundColor: '#ffffff14', flexDirection: 'row', alignItems: 'center', paddingHorizontal: 24, gap: 16 },
  country: { flexDirection: 'row', alignItems: 'center', gap: 2 }, countryText: { color: '#fff', fontFamily: 'ClashMedium', fontSize: 16, letterSpacing: 1.28 },
  phoneInput: { flex: 1, minWidth: 0, color: '#fff', fontSize: 16, height: 64, padding: 0 },
  primary: { width: '100%', marginTop: 28 },
  otpRow: { flexDirection: 'row', gap: 12, height: 64, position: 'relative' },
  otpCell: { flex: 1, borderRadius: 20, backgroundColor: '#ffffff0a', alignItems: 'center', justifyContent: 'center', borderWidth: 1, borderColor: 'transparent' },
  otpFocused: { borderColor: '#ffffff70' }, otpDigit: { color: '#fff', fontSize: 32, fontFamily: 'ClashMedium' },
  otpInput: { position: 'absolute', top: 0, left: 0, width: '100%', height: 64, color: 'transparent', backgroundColor: 'transparent', opacity: .02, fontSize: 16 },
  resendRow: { marginTop: 28, alignItems: 'center' },
  muted: { color: 'rgba(255,255,255,0.56)' }, resend: { color: '#fff', fontSize: 14, fontFamily: 'ClashRegular', textAlign: 'center' },
  description: { color: '#ddd', fontSize: 14, lineHeight: 23, textAlign: 'center' },
  primaryDisabled: { backgroundColor: '#808080' },
  regionNotice: { color: '#ffffff8f', fontSize: 14, textAlign: 'center', marginTop: 16 },
  countryDismiss: { position: 'absolute', top: -500, left: -100, right: -100, bottom: -1000, zIndex: 2 },
  countryMenu: { position: 'absolute', top: 56, left: 0, width: 216, paddingVertical: 10, borderRadius: 34, overflow: 'hidden', backgroundColor: '#ffffffb3', borderColor: '#dbdbdb', borderWidth: .5, zIndex: 3, elevation: 8 },
  countryOption: { height: 44, paddingLeft: 24, paddingRight: 16, flexDirection: 'row', alignItems: 'center', gap: 8 },
  optionCode: { color: '#000', fontSize: 14, minWidth: 40 },
  optionFlag: { fontSize: 18, width: 24 },
  optionName: { color: '#000', fontSize: 14, flexShrink: 1 },
});
