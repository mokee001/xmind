import React, { useEffect, useRef, useState } from 'react';
import { AppState, Text, View } from 'react-native';
import { readAccess } from '../permissions/readAccess';
import { DisplayButton } from '../components/DisplayButton';
export function NetworkHelpPanel({ onRestored }: { onRestored: () => void }) {
  const [checking, setChecking] = useState(false), [hint, setHint] = useState('连接后返回 App，会自动继续');
  const current = useRef(onRestored); current.current = onRestored;
  const alive = useRef(true), busy = useRef(false);
  async function check(manual = false) {
    if (busy.current) return;
    busy.current = true; if (manual) setChecking(true);
    try {
      const access = await readAccess();
      if (!alive.current) return;
      if (access.network === 'available') current.current();
      else if (manual) setHint('暂未检测到网络，请检查 Wi-Fi 或蜂窝数据');
    } finally { busy.current = false; if (alive.current) setChecking(false); }
  }
  useEffect(() => {
    alive.current = true;
    const listener = AppState.addEventListener('change', state => { if (state === 'active') void check(); });
    const timer = setInterval(() => { if (AppState.currentState === 'active') void check(); }, 3000);
    return () => { alive.current = false; listener.remove(); clearInterval(timer); };
  }, []);
  return <View style={{ gap: 20, paddingVertical: 16 }}>
    <Text style={{ color: '#fff', fontSize: 20, fontWeight: '600', textAlign: 'center' }}>连接网络</Text>
    <Text style={{ color: '#ccc', fontSize: 15, lineHeight: 24 }}>请打开 iPhone「设置 → 无线局域网」连接 Wi-Fi，或在控制中心开启蜂窝数据。</Text>
    <Text accessibilityLiveRegion="polite" style={{ color: '#999', fontSize: 13, textAlign: 'center' }}>{hint}</Text>
    <DisplayButton loading={checking} label="我已连接" onPress={() => void check(true)} />
  </View>;
}
