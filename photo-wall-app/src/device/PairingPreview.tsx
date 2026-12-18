// Web-only development fixture: no Bluetooth, cloud calls or persisted records.
import React, { useEffect, useState } from 'react';
import { Pressable, Text, View } from 'react-native';
import { StateDrivenStack } from '../navigation/StateDrivenStack';
import { PairingScreen } from './PairingScreen';
import { ProvisioningSession, type DeviceStage } from './provisioningSession';
export function PairingPreview({ onExit }: { onExit?: () => void } = {}) {
  const directEntry = new URLSearchParams(window.location.search).get('entry') === 'guide';
  const [entryReady, setEntryReady] = useState(!directEntry);
  useEffect(() => { const timer = setTimeout(() => setEntryReady(true), 300); return () => clearTimeout(timer); }, []);
  const [helpOpen, setHelpOpen] = useState(false);
  const initial = new URLSearchParams(window.location.search).get('pairingPreview');
  const networkState = new URLSearchParams(window.location.search).get('networkState');
  const [error, setError] = useState(networkState === 'error' ? '设备联网超时，请检查网络后重试' : initial === 'empty' ? '未发现设备，请确认设备已开启配对模式' : '');
  const [stage, setStage] = useState<DeviceStage>(['scanning', 'device', 'pairing', 'network', 'connecting', 'binding'].includes(initial || '') ? initial as DeviceStage : 'scanning');
  const devices = [{ deviceId: 'preview', deviceName: 'PHOTOWALL-E590', signalStrength: -40 }];
  const session = { state: { stage, devices, selected: devices[0], networks: networkState === 'loading' || networkState === 'empty' ? [] : [{ ssid: '预览 Wi-Fi', secure: true, signalStrength: -40 }], scanningWifi: networkState === 'loading', error, message: '' }, start: async () => { setError(''); setStage('scanning'); }, pair: async () => setStage('pairing'), select: () => {}, scan: async () => {}, bind: async () => {} } as unknown as ProvisioningSession;
  const pairing = <PairingScreen helpOpen={helpOpen} onHelpChange={setHelpOpen} previewAccess={initial === 'bluetooth-off' || initial === 'denied' ? { bluetooth: initial === 'denied' ? 'denied' : 'allowed', power: initial === 'bluetooth-off' ? 'off' : 'on', cellular: 'allowed', network: 'available' } : undefined} session={session} onBack={() => onExit ? onExit() : setStage(directEntry ? 'done' : 'scanning')} chooseNetwork={() => setStage('connecting')} />;
  if (!directEntry) return pairing;
  if (!entryReady) return <View style={{ flex: 1, backgroundColor: '#000' }}><Text style={{ color: '#fff' }}>正在准备连接</Text></View>;
  return <StateDrivenStack pages={['DeviceHome', 'DeviceConnection']} basePage="DeviceHome" activePage={stage === 'done' ? 'DeviceHome' : 'DeviceConnection'} renderPage={page => page === 'DeviceConnection' ? pairing : <View style={{ flex: 1, backgroundColor: '#000' }}><Text style={{ color: '#fff' }}>首页预览</Text><Pressable accessibilityRole="button" onPress={() => setStage('scanning')}><Text style={{ color: '#fff' }}>添加设备</Text></Pressable></View>} />;
}
