import { BrandLoading } from '../components/BrandLoading';
import { AppAlert } from '../components/AppDialog';
import { StateDrivenStack } from '../navigation/StateDrivenStack';
import { bluetoothIssue, searchPresentation, type BluetoothIssue } from './pairingPresentation';
import { useSafeAreaInsets } from 'react-native-safe-area-context';
import React, { useEffect, useRef, useState } from 'react';
import { AppState, Linking, Platform, Pressable, ScrollView, StyleSheet, Text, View, useWindowDimensions } from 'react-native';
import { Image } from 'expo-image';
import { BlurView } from 'expo-blur';
import { requireOptionalNativeModule } from 'expo-modules-core';
import { artwork } from '../opening/assets';
import { PairingArtwork } from './PairingArtwork';
import type { AccessStatus } from '../permissions/accessStatus';
import type { ProvisioningSession, DeviceState } from './provisioningSession';
import type { WifiNetwork } from './bleProvisioning';
const access = Platform.OS === 'ios' ? requireOptionalNativeModule<{ getStatusAsync(): Promise<AccessStatus> }>('AppAccess') : null;
type PairingProps = { helpOpen: boolean; onHelpChange: (open: boolean) => void; previewAccess?: AccessStatus; session: ProvisioningSession; onBack: () => void; chooseNetwork: (wifi: WifiNetwork) => void };
const connectionPages = ['Search', 'Bluetooth', 'SearchError', 'Device', 'Pairing', 'Network', 'Connecting', 'Binding', 'Help'] as const;
export function PairingScreen(props: PairingProps) {
  const { session, previewAccess, helpOpen, onHelpChange } = props;
  const { stage, error } = session.state;
  const [accessStatus, setAccessStatus] = useState<AccessStatus | null>(previewAccess || null);
  const wasMissing = useRef(false);
  const issue = bluetoothIssue(previewAccess || accessStatus, error);
  useEffect(() => {
    let live = true, reading = false;
    const check = async (resuming = false) => {
      if (!access || AppState.currentState !== 'active' || reading) return;
      reading = true;
      try {
        const status = await access.getStatusAsync(); if (!live) return;
        const missing = status.bluetooth === 'denied' || status.bluetooth === 'restricted' || status.power === 'off';
        setAccessStatus(status);
        if ((resuming || wasMissing.current) && !missing && status.power === 'on' && ['scanning', 'device'].includes(session.state.stage)) void session.start();
        wasMissing.current = missing;
      } catch {} finally { reading = false; }
    };
    void check(); const timer = setInterval(() => void check(), 2000);
    const subscription = AppState.addEventListener('change', state => { if (state === 'active') void check(true); });
    return () => { live = false; clearInterval(timer); subscription.remove(); };
  }, [session, stage]);
  const scanning = stage === 'scanning' || (stage === 'device' && !!issue);
  const page = helpOpen ? 'Help' : scanning ? issue ? 'Bluetooth' : error ? 'SearchError' : 'Search' : stage === 'device' ? 'Device' : stage === 'pairing' ? 'Pairing' : stage === 'network' ? 'Network' : stage === 'binding' ? 'Binding' : 'Connecting';
  return <StateDrivenStack pages={connectionPages} activePage={page} overlayPage="Help" onOverlayDismiss={() => onHelpChange(false)} renderPage={name => <PairingPage {...props} helpOpen={name === 'Help'} state={session.state} issue={issue} />} />;
}
function PairingPage({ session, state, issue, helpOpen, onHelpChange, onBack, chooseNetwork }: PairingProps & { state: DeviceState; issue: BluetoothIssue }) {
  const { width, height } = useWindowDimensions(); const sy = height / 852, sx = width / 393;
  const insets = useSafeAreaInsets();
  const { stage, devices, selected, networks, scanningWifi, error } = state;
  const bluetoothMissing = !!issue;
  const scanning = stage === 'scanning' || (stage === 'device' && bluetoothMissing);
  const search = searchPresentation(issue, error);
  const openBluetooth = () => {
    if (issue === 'off') AppAlert.alert('开启手机蓝牙', '请在系统设置 → 蓝牙中开启蓝牙，然后返回 App 配对，无需在系统蓝牙列表里连接设备。', [{ text: '取消', style: 'cancel' }, { text: '去设置', onPress: () => { void Linking.openSettings().catch(() => AppAlert.alert('请手动打开系统设置')); } }]);
    else void Linking.openSettings().catch(() => AppAlert.alert('请在系统设置中允许 App 使用蓝牙'));
  };
  const title = helpOpen ? '连接时出现问题' : scanning ? search.title : stage === 'device' ? '发现设备🎉' : stage === 'pairing' ? '设备配对中' : stage === 'network' ? '为设备连接网络' : stage === 'binding' ? (error ? '设备绑定失败' : '正在确认设备连接') : '正在连接网络';
  const subtitle = helpOpen ? '请尝试确保下列步骤完成' : scanning ? search.subtitle : stage === 'device' ? '连接过程中，请保持设备开启' : stage === 'pairing' ? '请确保手机蓝牙开启，在app内配对' : stage === 'network' ? state.status === 'awaiting_confirmation' ? '单击设备电源键滴声确认蓝牙配对' : '请选择链接的Wi-Fi网络' : '请保持手机和设备联网';
  const button = (label: string, action: () => void) => <Pressable accessibilityRole="button" onPress={action} style={[s.button, { left: 55 * sx, right: 55 * sx, bottom: Math.max(insets.bottom + 20, 63 * sy) }]}><Text style={s.buttonText}>{label}</Text></Pressable>;
  return <View accessibilityViewIsModal style={s.root}>
    <Image source={artwork.pixels} style={{ position: 'absolute', left: width * .6463, top: -28 * sy, width: width * .2087, height: height * .1432, opacity: .2, transform: [{ rotate: '180deg' }] }} />
    <Pressable accessibilityRole="button" accessibilityLabel="返回" onPress={() => helpOpen ? onHelpChange(false) : onBack()} style={[s.back, { top: Math.max(insets.top, 54 * sy) }]}><BlurView tint="dark" intensity={50} style={StyleSheet.absoluteFillObject} /><Image source={require('../../assets/guide/e16db.svg')} style={{ width: 24, height: 24 }} /></Pressable>
    {!helpOpen && <Pressable accessibilityRole="button" accessibilityLabel="连接帮助" hitSlop={8} onPress={() => onHelpChange(true)} style={[s.helpLink, { top: Math.max(insets.top, 54 * sy) }]}><Text style={s.helpLabel}>帮助</Text></Pressable>}
    <View style={[s.head, { top: 139 * sy }]}><Text style={s.title}>{title}</Text><Text style={s.subtitle}>{subtitle}</Text></View>
    {helpOpen ? <>
      <ScrollView style={{ position: 'absolute', top: 242 * sy, left: 52 * sx, right: 30 * sx, bottom: Math.max(insets.bottom + 96, 145 * sy) }} contentContainerStyle={{ paddingBottom: 20 }}><NumberedSteps items={connectionHelpSteps} gap={14 * sy} /></ScrollView>
      {button('再试一次', () => { onHelpChange(false); void session.start(); })}
    </> : stage === 'network' ? <View style={[s.networks, { top: 227 * sy }]}>
      <Pressable accessibilityRole="button" accessibilityState={{ disabled: scanningWifi }} disabled={scanningWifi} onPress={() => void session.scan()} style={[s.row, s.refreshRow, scanningWifi && { opacity: .5 }]}><Text style={s.subtitle}>刷新附近网络</Text></Pressable>
      {scanningWifi ? <View style={s.networkLoading}><BrandLoading size={44} color="#fff" accessibilityLabel="正在扫描附近 Wi-Fi" /></View> : <ScrollView style={s.networkList} contentContainerStyle={{ paddingBottom: 34 }}>
        {networks.map(network => <Pressable accessibilityRole="button" key={network.ssid} onPress={() => chooseNetwork(network)} style={s.row}><Text numberOfLines={1} style={s.networkName}>{network.ssid}</Text>{network.secure && <Image source={require('../../assets/device/cff3c.svg')} style={s.icon} />}<Image source={network.signalStrength > -60 ? require('../../assets/guide/f3d5d.svg') : require('../../assets/guide/c80a1.svg')} style={s.icon} /></Pressable>)}
      </ScrollView>}
    </View> : stage === 'device' && !scanning ? <>
      <ScrollView horizontal pagingEnabled showsHorizontalScrollIndicator={false} style={{ position: 'absolute', top: 239 * sy, width, height: 385 * sy }} onMomentumScrollEnd={event => { const device = devices[Math.round(event.nativeEvent.contentOffset.x / width)]; if (device) session.select(device); }}>
        {devices.map(device => <View key={device.deviceId} style={{ width, alignItems: 'center' }}><View style={{ width: 278 * Math.min(sx, sy), height: 278 * Math.min(sx, sy), overflow: 'hidden' }}><Image source={require('../../assets/device/echo-device-rotation.gif')} contentFit="contain" style={{ position: 'absolute', width: '115.83%', height: '115.83%', left: '-7.92%', top: '-7.92%' }} /></View><Text style={[s.instructions, { marginTop: 316 * sy - 278 * Math.min(sx, sy), paddingHorizontal: 20 }]}>设备：{device.deviceName}，点击下方连接</Text></View>)}
      </ScrollView>
      {devices.length > 1 && <View style={[s.dots, { top: 650 * sy }]}>{devices.map(d => <View key={d.deviceId} style={[s.dot, { opacity: selected?.deviceId === d.deviceId ? 1 : .25 }]} />)}</View>}
      {button(error ? '重新查找设备' : '连接设备', () => error ? void session.start() : void session.pair())}
    </> : <>
      {scanning || stage === 'pairing' ? <PairingArtwork width={width} top={237 * sy} scale={Math.min(sx, sy)} pairing={stage === 'pairing'} /> : <Image source={require('../../assets/device/echo-device-rotation.gif')} contentFit="contain" style={{ position: 'absolute', top: 239 * sy, alignSelf: 'center', width: 278 * Math.min(sx, sy), height: 278 * Math.min(sx, sy) }} />}
      {stage === 'pairing' ? <View style={{ position: 'absolute', top: 569 * sy, left: 43 * sx, right: 43 * sx, gap: 24 * sy }}>
        <View style={s.instructionRow}><View style={s.bluetooth}><Image source={require('../../assets/guide/7c605.svg')} style={{ width: 10, height: 14 }} /></View><Text style={[s.instructions, s.instructionText]}>请在app内进行蓝牙配对，过程中保持手机靠近设备</Text></View>
        <View style={s.instructionRow}><View style={s.bluetooth}><Image source={require('../../assets/pairing/power.svg')} style={{ width: 16, height: 16 }} /></View><Text style={[s.instructions, s.instructionText]}>单击设备电源键滴声确认蓝牙配对</Text></View>
      </View> : scanning && (bluetoothMissing || !!error) ? <View style={{ position: 'absolute', top: 549 * sy, left: 52 * sx, right: 30 * sx }}><NumberedSteps gap={14 * sy} items={bluetoothMissing ? [connectionHelpSteps[0], connectionHelpSteps[2], connectionHelpSteps[4]] : [connectionHelpSteps[1], connectionHelpSteps[2], connectionHelpSteps[3]]} /></View> : <View style={[s.help, { top: 555 * sy }]}><Text style={s.instructions}>{scanning ? '长按3s设备背面开关，滴声开启设备电源' : state.message || '正在等待设备确认，请保持设备开启'}</Text></View>}
      {scanning ? search.button ? button(search.button, () => bluetoothMissing ? openBluetooth() : void session.start()) : null : stage === 'binding' && error ? button('重试绑定', () => void session.bind()) : stage !== 'pairing' && <BrandLoading color="#fff" style={{ position: 'absolute', bottom: 85 * sy, alignSelf: 'center' }} />}
    </>}
  </View>;
}
const connectionHelpSteps = [
  '确保你的手机蓝牙已开启',
  '确保设备开启电源（长按滴声开启）',
  '确保手机和设备距离在2米之内',
  '确保该设备未与其他手机连接',
  '请在手机app内对设备进行蓝牙配对',
  '请保证配对后能连接无线网络',
];
function NumberedSteps({ items, gap }: { items: string[]; gap: number }) {
  return <View style={{ gap }}>{items.map((text, index) => <View key={text} style={s.instructionRow}>
    <View style={{ width: 16, height: 16, borderRadius: 8, backgroundColor: '#fff', alignItems: 'center', justifyContent: 'center' }}><Text style={{ color: '#000', fontSize: 10, lineHeight: 14 }}>{index + 1}</Text></View>
    <Text style={{ flex: 1, color: '#ffffffd6', fontSize: 16, lineHeight: 24 }}>{text}</Text>
  </View>)}</View>;
}
const s = StyleSheet.create({
  root: { ...StyleSheet.absoluteFillObject, backgroundColor: '#000' }, back: { position: 'absolute', left: 20, width: 40, height: 40, borderRadius: 16, overflow: 'hidden', backgroundColor: '#ffffff1a', alignItems: 'center', justifyContent: 'center' },
  helpLink: { position: 'absolute', right: 20, minWidth: 44, height: 40, alignItems: 'flex-end', justifyContent: 'center' }, helpLabel: { fontFamily: 'ClashMedium', fontSize: 16, color: '#ffffff8f' },
  instructionRow: { flexDirection: 'row', alignItems: 'center', gap: 12 }, instructionText: { flex: 1, textAlign: 'left' },
  head: { position: 'absolute', left: 20, right: 20, gap: 8 }, title: { fontSize: 24, lineHeight: 32, color: '#fff', fontFamily: 'ClashSemibold', fontWeight: '600', textAlign: 'center' }, subtitle: { fontSize: 16, lineHeight: 24, color: '#ffffff8f', textAlign: 'center' },
  button: { position: 'absolute', left: 48, right: 48, height: 56, backgroundColor: '#fff', borderRadius: 100, justifyContent: 'center', alignItems: 'center' }, buttonText: { fontSize: 16, lineHeight: 24, fontFamily: 'ClashMedium', color: '#000' },
  help: { position: 'absolute', left: 20, right: 20, flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 12 }, instructions: { fontSize: 16, lineHeight: 22, color: '#fff', textAlign: 'center' }, bluetooth: { padding: 9, width: 32, height: 32, backgroundColor: '#fff', borderRadius: 16, alignItems: 'center', justifyContent: 'center' },
  networks: { position: 'absolute', left: 21, right: 21, bottom: 0, borderRadius: 24, backgroundColor: '#19191e', overflow: 'hidden' }, networkList: { flex: 1 }, networkLoading: { ...StyleSheet.absoluteFillObject, alignItems: 'center', justifyContent: 'center', pointerEvents: 'none' }, refreshRow: { justifyContent: 'center', zIndex: 1, borderBottomWidth: StyleSheet.hairlineWidth, borderBottomColor: '#ffffff12' }, row: { minHeight: 48, paddingHorizontal: 16, paddingVertical: 12, flexDirection: 'row', alignItems: 'center', gap: 12 }, networkName: { flex: 1, color: '#ffffffd6', fontSize: 16, lineHeight: 24 }, icon: { width: 16, height: 16 }, error: { color: '#ffffffb0', textAlign: 'center', padding: 12 }, dots: { position: 'absolute', alignSelf: 'center', flexDirection: 'row', gap: 6 }, dot: { width: 5, height: 5, borderRadius: 3, backgroundColor: '#fff' },
});
