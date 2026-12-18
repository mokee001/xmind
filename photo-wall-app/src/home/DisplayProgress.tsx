import React, { useEffect, useState } from 'react';
import { StyleSheet, Text, View } from 'react-native';
import { displayWaitInfo, type DisplayStatus } from '../display/displayStatus';

export function DisplayProgress({ status }: { status?: DisplayStatus }) {
  const [now, setNow] = useState(Date.now());
  const ongoing = !!status?.task && status.task.state !== 'succeeded';
  useEffect(() => {
    if (!ongoing) return;
    const timer = setInterval(() => setNow(Date.now()), 1000);
    return () => clearInterval(timer);
  }, [ongoing]);
  const info = status && displayWaitInfo(status, now);
  if (!info) return null;
  const active = status.task?.state === 'active';
  const estimate = active ? info.time : info.hint;
  const hint = active ? status.phase === 'refreshing' ? '可离开 App' : '请保持 App 在前台' : undefined;
  return <View style={styles.card}>
    <Text accessibilityLiveRegion="polite" style={styles.time}>{estimate}</Text>
    {hint && <Text style={styles.hint}>{hint}</Text>}

  </View>;
}
const styles = StyleSheet.create({
  card: { flex: 1, padding: 12, justifyContent: 'center', alignItems: 'center', gap: 6 },
  detail: { color: '#fff', fontSize: 12, lineHeight: 18, textAlign: 'center' },
  time: { color: '#c1c1c8', fontSize: 11, lineHeight: 16, textAlign: 'center' },
  hint: { color: '#96969e', fontSize: 11, lineHeight: 16, textAlign: 'center' },
  action: { paddingVertical: 10, alignItems: 'center', borderTopWidth: 0.5, borderColor: '#444' },
});
