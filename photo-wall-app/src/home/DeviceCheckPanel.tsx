import React, { useEffect, useRef, useState } from 'react';
import { AppState, Linking, Pressable, StyleSheet, Text, View } from 'react-native';
import { readDevice } from '../display/displayApi';
import { readAccess } from '../permissions/readAccess';
import { inspectBoundDevice } from '../device/bleProvisioning';
import { deviceCheckResult } from '../device/deviceCheck';
import { DisplayButton } from '../components/DisplayButton';
import type { Binding } from '../display/displayFlow';
import type { AccessStatus } from '../permissions/accessStatus';
import { AppAlert } from '../components/AppDialog';
const unknown: AccessStatus = { bluetooth: 'unknown', power: 'unknown', network: 'unknown', cellular: 'unknown' };

export function DeviceCheckPanel({ binding, onConfigure, onNetwork }: {
  binding: Binding; onConfigure: () => void; onNetwork: () => void;
}) {
  const [busy, setBusy] = useState(true);
  const [access, setAccess] = useState(unknown);
  const [result, setResult] = useState(() => deviceCheckResult(unknown));
  const running = useRef(false), alive = useRef(true);
  async function check() {
    if (running.current) return;
    running.current = true; setBusy(true);
    try {
      const current = await readAccess(true);
      const [link, device] = await Promise.all([
        inspectBoundDevice(binding.deviceId).catch(() => undefined),
        current.network === 'unavailable' ? undefined : readDevice(binding).catch(() => undefined),
      ]);
      if (!alive.current) return;
      const next = deviceCheckResult(current, link, device);
      setAccess(current); setResult(next);
    } finally { running.current = false; if (alive.current) setBusy(false); }
  }
  useEffect(() => {
    alive.current = true; void check();
    const listener = AppState.addEventListener('change', state => { if (state === 'active') void check(); });
    return () => { alive.current = false; listener.remove(); };
  }, [binding.deviceId]);
  const bluetooth = access.bluetooth === 'denied' || access.bluetooth === 'restricted' ? '请允许蓝牙访问' : access.power === 'off' ? '请开启手机蓝牙' : undefined;
  return <View style={s.panel}>
    <Text style={s.title}>检查设备</Text><Text style={s.name}>{binding.name}</Text>
    {[['设备绑定', '已绑定'], ['手机网络', result.phone], ['设备连接', result.connection], ['设备电源', result.power]].map(([name, value]) =>
      <View key={name} style={s.row}><Text style={s.label}>{name}</Text><Text style={s.value}>{busy && name !== '设备绑定' ? '检查中…' : value}</Text></View>)}
    <Pressable accessibilityRole="button" style={[s.row, { borderBottomWidth: 0 }]} onPress={onConfigure}>
      <Text style={s.label}>设备网络</Text><Text style={s.value}>{busy ? '正在检查网络…' : result.network}</Text>
    </Pressable>
    {!!bluetooth && <Pressable accessibilityRole="button" style={s.link} onPress={() => {
      if (access.power === 'off') AppAlert.alert('开启手机蓝牙', '请打开 iPhone「设置 → 蓝牙」，开启后回到 App。');
      else void Linking.openSettings().catch(() => AppAlert.alert('开启蓝牙访问', '请在 iPhone 设置中允许 EchO0o 使用蓝牙。'));
    }}><Text style={s.label}>{bluetooth} ›</Text></Pressable>}
    <DisplayButton loading={busy} label={busy ? '正在检查设备' : access.network === 'unavailable' ? '连接网络' : '重新检查'} onPress={access.network === 'unavailable' ? onNetwork : () => void check()} />
  </View>;
}
const s = StyleSheet.create({
  panel: { paddingHorizontal: 8, paddingTop: 12, paddingBottom: 8, gap: 10 },
  title: { color: '#fff', fontSize: 20, fontWeight: '600', textAlign: 'center' },
  name: { color: '#999', fontSize: 14, textAlign: 'center', marginBottom: 12 },
  row: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', gap: 12, paddingVertical: 10, borderBottomWidth: .5, borderColor: '#ffffff15' },
  label: { color: '#fff', fontSize: 14 }, value: { color: '#b9b9c2', fontSize: 13, flexShrink: 1, textAlign: 'right' },
  link: { alignItems: 'center', padding: 12 },
});
