import { BrandLoading } from './BrandLoading';
import React, { useEffect, useRef, useState, useSyncExternalStore } from 'react';
import { Keyboard, Modal, Platform, Pressable, ScrollView, StyleSheet, Text, View } from 'react-native';
import { BlurView } from 'expo-blur';
import { Image } from 'expo-image';
import { ToastOverlay, useToast } from './Toast';

type Action = { text?: string; style?: 'default' | 'cancel' | 'destructive'; onPress?: () => void | Promise<void> };
type Request = { title: string; message?: string; buttons: Action[]; options?: { cancelable?: boolean; onDismiss?: () => void } };
let active: Request | null = null;
const queue: Request[] = [];
const listeners = new Set<() => void>();
const notify = () => listeners.forEach(listener => listener());
const subscribe = (listener: () => void) => { listeners.add(listener); return () => { listeners.delete(listener); }; };
function advance(request: Request) { if (active !== request) return; active = queue.shift() || null; notify(); }
// App-owned prompts only. OS permission requests still use their native APIs.
export const AppAlert = {
  alert(title: string, message?: string, buttons: Action[] = [{ text: '知道了' }], options?: Request['options']) {
    Keyboard.dismiss();
    const request = { title, message, buttons: buttons.length ? buttons : [{ text: '知道了' }], options };
    if (active) queue.push(request); else { active = request; notify(); }
  },
};
export function AppAlertHost() {
  const request = useSyncExternalStore(subscribe, () => active, () => null);
  const [closing, setClosing] = useState(false);
  const callback = useRef<(() => void | Promise<void>) | null>(null);
  const closingRequest = useRef<Request | null>(null);
  const toast = useToast();
  const finish = () => {
    const current = closingRequest.current;
    if (!current) return;
    closingRequest.current = null;
    const action = callback.current;
    callback.current = null;
    advance(current);
    setClosing(false);
    Promise.resolve().then(() => action?.()).catch(error => toast.show(error instanceof Error ? error.message : '操作未完成，请重试'));
  };
  // iOS navigation starts only after the native modal has actually disappeared.
  useEffect(() => { if (closing && Platform.OS !== 'ios') finish(); }, [closing]);
  if (!request) return null;
  const close = (action?: () => void | Promise<void>) => {
    if (closingRequest.current) return;
    closingRequest.current = request;
    callback.current = action || null;
    setClosing(true);
  };
  return <AppDialog visible={!closing} onDismiss={finish} title={request.title} message={request.message}
    onClose={() => { if (request.options?.cancelable) close(request.options.onDismiss); }}
    actions={request.buttons.map(button => ({ ...button, onPress: () => close(button.onPress) }))} />;
}
export function AppDialog({ visible, title, message, actions, busy = false, onClose, onDismiss }: { visible: boolean; title: string; message?: string; actions: Action[]; busy?: boolean; onClose: () => void; onDismiss?: () => void }) {
  const toast = useToast();
  const lock = useRef(false);
  const [pending, setPending] = useState<number | null>(null);
  const blocked = busy || pending !== null;
  const choose = async (action: Action, index: number) => {
    if (lock.current || busy) return;
    lock.current = true; setPending(index);
    try { await action.onPress?.(); } catch (error) { toast.show(error instanceof Error ? error.message : '操作未完成，请重试'); } finally { lock.current = false; setPending(null); }
  };
  return <Modal visible={visible} onDismiss={onDismiss} transparent animationType="fade" statusBarTranslucent onRequestClose={() => { if (!blocked) onClose(); }}>
    <View style={s.overlay} accessibilityViewIsModal onAccessibilityEscape={() => { if (!blocked) onClose(); }}>
      <BlurView pointerEvents="none" intensity={35} tint="dark" style={StyleSheet.absoluteFillObject} />
      <View style={s.card} accessibilityRole="alert">
        <ScrollView bounces={false} contentContainerStyle={s.content}>
          <Text style={s.title}>{title}</Text>
          {!!message && <Text style={s.message}>{message}</Text>}
        </ScrollView>
        <View style={[s.actions, actions.length > 2 && { flexDirection: 'column' }]}>
          {actions.map((action, index) => <React.Fragment key={index}>
            {index > 0 && actions.length === 2 && <View style={s.divider}><Image source={require('../../assets/dialog/divider.svg')} style={{ width: 48, height: .5, transform: [{ rotate: '90deg' }] }} /></View>}
            <Pressable accessibilityRole="button" accessibilityState={{ disabled: blocked, busy: pending === index }} disabled={blocked} onPress={() => void choose(action, index)} style={[s.action, actions.length > 2 && { flex: 0, width: '100%' }]}>
              {pending === index ? <BrandLoading color={(action.style === 'destructive' || (index === actions.length - 1 && actions.length === 2 && action.style !== 'cancel')) ? '#ff2e4d' : '#ffffffd6'} /> : <Text style={[s.label, (action.style === 'destructive' || (index === actions.length - 1 && actions.length === 2 && action.style !== 'cancel')) && s.danger]}>{action.text}</Text>}
            </Pressable>
          </React.Fragment>)}
        </View>
      </View>
      <ToastOverlay />
    </View>
  </Modal>;
}
const s = StyleSheet.create({
  overlay: { flex: 1, justifyContent: 'center', alignItems: 'center', backgroundColor: '#0005' },
  card: { width: 270, maxWidth: '85%', maxHeight: '80%', borderRadius: 32, overflow: 'hidden', backgroundColor: '#141418' },
  content: { paddingHorizontal: 24, paddingVertical: 20, gap: 8 },
  title: { fontFamily: 'ClashMedium', fontSize: 16, lineHeight: 24, color: '#ffffffd6', textAlign: 'center' },
  message: { fontFamily: 'ClashRegular', fontSize: 12, lineHeight: 18, color: '#ffffff8f', textAlign: 'center' },
  actions: { flexDirection: 'row', borderTopWidth: .5, borderTopColor: '#ffffff12' },
  action: { flex: 1, minHeight: 52, paddingHorizontal: 12, paddingVertical: 14, alignItems: 'center', justifyContent: 'center' },
  label: { fontFamily: 'ClashMedium', fontSize: 16, lineHeight: 24, color: '#ffffffd6', textAlign: 'center' },
  danger: { color: '#ff2e4d' }, divider: { width: .5, height: 48, justifyContent: 'center', alignItems: 'center' },
});
