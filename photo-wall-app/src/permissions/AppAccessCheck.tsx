import { readAccess } from './readAccess';
import { AppAlert } from '../components/AppDialog';
import { useEffect } from 'react';
import {  AppState, Linking, Platform } from 'react-native';
import { requireOptionalNativeModule } from 'expo-modules-core';
import { accessInstructions, AccessStatus } from './accessStatus';
import { provisionApiBase } from '../device/provisioningSession';

const native = Platform.OS === 'ios'
  ? requireOptionalNativeModule<{ getStatusAsync(): Promise<AccessStatus> }>('AppAccess') : null;

/** Check each foreground visit, not each render or system-alert inactive transition. */
export function AppAccessCheck({ enabled = true }: { enabled?: boolean } = {}) {
  useEffect(() => {
    if (!native || !enabled) return;
    let alive = true, busy = false, alertOpen = false, shown = false;
    let timer: ReturnType<typeof setTimeout> | undefined;
    let previous = AppState.currentState;
    let probe: AbortController | undefined;
    let probeTimer: ReturnType<typeof setTimeout> | undefined;
    const probeNetwork = () => {
      probe?.abort(); clearTimeout(probeTimer);
      probe = new AbortController();
      probeTimer = setTimeout(() => probe?.abort(), 5000);
      // An ordinary HTTPS request lets iOS present wireless-data consent where
      // applicable. HTTP failure is NOT treated as permission denial.
      void fetch(`${provisionApiBase}/healthz`, { method: 'GET', signal: probe.signal })
        .catch(() => {}).finally(() => { void check(); });
    };
    const check = async () => {
      if (!alive || busy || AppState.currentState !== 'active') return;
      busy = true;
      try {
        const status = await readAccess(false);
        if (!alive || AppState.currentState !== 'active') return;
        const messages = accessInstructions(status);
        if (!shown && !alertOpen && messages.length) {
          shown = true; alertOpen = true;
          AppAlert.alert('开启连接所需权限', messages.join('\n\n'), [
            { text: '稍后', style: 'cancel', onPress: () => { alertOpen = false; } },
            { text: '去设置', onPress: () => {
              alertOpen = false;
              void Linking.openSettings().catch(() => {
                AppAlert.alert('请打开系统设置', '请手动打开 iPhone 设置，检查本 App 的蓝牙和无线数据权限。');
              });
            } },
          ], { cancelable: false });
        }
      } catch { /* A failed status read is not evidence that permission was denied. */ }
      finally { busy = false; }
    };
    // Recheck live status (including control-center changes) without repeating prompts.
    const schedule = () => { clearTimeout(timer); timer = setTimeout(() => { void check(); }, 800); };
    schedule(); probeNetwork();
    const polling = setInterval(() => { void check(); }, 3000);
    const listener = AppState.addEventListener('change', state => {
      if (state === 'background') shown = false;
      if (state === 'active' && previous !== 'active') {
        schedule();
        if (previous === 'background') probeNetwork();
      }
      previous = state;
    });
    return () => { alive = false; probe?.abort(); clearTimeout(probeTimer); clearTimeout(timer); clearInterval(polling); listener.remove(); };
  }, [enabled]);
  return null;
}
