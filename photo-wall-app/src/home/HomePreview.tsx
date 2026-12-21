import { BrandLoading } from '../components/BrandLoading';
// Development-only visual fixture. No device calls or fabricated production history.
import { View } from 'react-native';
import React, { useState } from 'react';
import { StateDrivenStack } from '../navigation/StateDrivenStack';
import { PairingPreview } from '../device/PairingPreview';
import { useToast } from '../components/Toast';
import { issueCopy, type DisplayIssue } from '../display/displayRecovery';
import { displayButtonLabel, DisplayPhase, type DisplayStatus } from '../display/displayStatus';
import { dailyThemes } from './MoreThemes';
import { SafeAreaInsetsContext } from 'react-native-safe-area-context';
import { DropCalendar } from './DropCalendar';
import { useFonts } from 'expo-font';
import { fonts } from '../opening/assets';
import { HomeScreen, Drop } from './HomeScreen';
import { homeArt as a } from './assets';
const examples: Drop[] = [
  { id: 'sample-party', image: a.party, date: '2026-11-25T12:00:00', liked: true },
  { id: 'sample-cream', image: a.cream, date: '2026-12-02T12:00:00', liked: true },
  { id: 'sample-red', image: a.red, date: '2026-12-08T12:00:00', liked: true },
];
export function HomePreview() {
  const toast = useToast();
  const [showConnection, setShowConnection] = useState(false);
  const parameters = new URLSearchParams(window.location.search);
  const [phase, setPhase] = useState<DisplayPhase>(() => { const value = parameters.get('stage'); return value === 'syncing' || value === 'generating' || value === 'refreshing' ? value : 'idle'; });
  const [startedAt] = useState(Date.now());
  const [ready] = useFonts(fonts);
  const [previewLikes, setPreviewLikes] = useState<string[]>([]);
  if (!ready) return <View style={{ flex: 1, alignItems: 'center', justifyContent: 'center', backgroundColor: '#000' }}><BrandLoading /></View>;
  if (parameters.has('calendarPreview')) {
    const records: Drop[] = parameters.get('calendarPreview') === 'empty' ? [] : Array.from({ length: 9 }, (_, index) => ({ ...examples[index % examples.length], id: `calendar-${index}`, date: new Date(2026, 9, 31 - index * 3).toISOString() }));
    return <SafeAreaInsetsContext.Provider value={{ top: 54, left: 0, right: 0, bottom: 34 }}>
      <DropCalendar drops={records} likes={previewLikes} onLike={id => setPreviewLikes(items => items.includes(id) ? items.filter(item => item !== id) : [...items, id])} onBack={() => window.history.back()} />
    </SafeAreaInsetsContext.Provider>;
  }
  const empty = new URLSearchParams(window.location.search).get('homePreview') === 'empty';
  const issue = parameters.get('issue') as DisplayIssue | null;
  const failed = !!issue && issue in issueCopy;
  const status: DisplayStatus = { phase, source: 'manual', task: phase === 'idle' && !failed ? undefined : { id: 'preview-only', mode: 'manual', phase, state: failed ? 'failed' : 'active', issue: failed ? issue : undefined, source: 'manual', startedAt, updatedAt: startedAt, deadlineAt: startedAt + 600000, detail: phase === 'syncing' ? '正在分析已授权的照片 3/20…' : phase === 'generating' ? '正在生成照片墙…' : '画面已发送，等待屏幕刷新…' } };
  const home = <HomeScreen displayStatus={status} displayTaskOpen={phase !== 'idle' || failed} preview phone={parameters.has('guestPreview') ? 'device-local' : '1234567890'} onLogin={() => toast.show('打开手机号登录（预览）')} drops={empty ? [] : examples} displayDays={empty ? 0 : 19} deviceName={parameters.get('bindingPreview') === 'unbound' ? undefined : 'EchO 1.0'} displayBusy={phase !== 'idle'} displayButtonLabel={displayButtonLabel(status)} onPublish={() => { setPhase('syncing'); setTimeout(() => setPhase('generating'), 1500); setTimeout(() => setPhase('refreshing'), 3000); setTimeout(() => { setPhase('idle'); toast.show('投屏成功'); }, 5000); }} onPublishTemplate={() => toast.show('拍立得 Drop 已点击（预览）')} onPublishDaily={id => toast.show(`${dailyThemes[id].title} Drop 已点击（预览）`)} onPublishPet={() => toast.show('宠物 Drop 已点击（预览）')} onUnbind={async () => { toast.show('解绑确认已点击（预览）'); }} onAddDevice={() => setShowConnection(true)} onPhotoPermission={() => {}} />;
  if (!parameters.has('bindingPreview')) return home;
  return <StateDrivenStack pages={['SettingsHome', 'SettingsConnection']} basePage="SettingsHome" activePage={showConnection ? 'SettingsConnection' : 'SettingsHome'} renderPage={page => page === 'SettingsHome' ? home : <PairingPreview onExit={() => setShowConnection(false)} />} />;
}
