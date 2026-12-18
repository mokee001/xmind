import { normalizeToastMessage, toastDuration } from '../feedback/toastMessage';
import React, { createContext, useCallback, useContext, useEffect, useRef, useState } from 'react';
import { AccessibilityInfo, Platform, StyleSheet, Text, View } from 'react-native';

type ToastActions = { message: string; show: (message: string) => void; hide: () => void };
const ToastContext = createContext<ToastActions | null>(null);

export function ToastProvider({ children }: { children: React.ReactNode }) {
  const [message, setMessage] = useState('');
  const timer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const hide = useCallback(() => {
    if (timer.current) clearTimeout(timer.current);
    timer.current = null;
    setMessage('');
  }, []);
  const show = useCallback((text: string) => {
    if (timer.current) clearTimeout(timer.current);
    const message = normalizeToastMessage(text);
    setMessage(message);
    if (Platform.OS !== 'web') AccessibilityInfo.announceForAccessibility(message);
    timer.current = setTimeout(hide, toastDuration(message));
  }, [hide]);
  useEffect(() => () => { if (timer.current) clearTimeout(timer.current); }, []);

  return <ToastContext.Provider value={{ show, hide, message }}>
    <View style={styles.root}>
      {children}
      <ToastOverlay />
    </View>
  </ToastContext.Provider>;
}

export function ToastOverlay() {
  const { message } = useToast();
  return <View pointerEvents="none" style={styles.overlay}><View style={styles.position}>
    {!!message && <View style={styles.toast} accessibilityRole="alert" accessibilityLiveRegion="assertive"><Text style={styles.text}>{message}</Text></View>}
  </View></View>;
}

export function useToast() {
  const toast = useContext(ToastContext);
  if (!toast) throw new Error('useToast must be used within ToastProvider');
  return toast;
}

const styles = StyleSheet.create({
  root: { flex: 1 },
  overlay: { ...StyleSheet.absoluteFillObject, zIndex: 1000 },
  position: { flex: 1, justifyContent: 'center', alignItems: 'center', paddingHorizontal: 24 },
  toast: { maxWidth: '100%', backgroundColor: 'rgba(48,48,52,0.99)', borderRadius: 999, padding: 16 },
  text: { fontFamily: 'ClashRegular', color: '#fff', fontSize: 14, textAlign: 'center' },
});
