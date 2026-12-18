import { BlurView } from 'expo-blur';
import { ToastOverlay } from './Toast';
import React, { useEffect, useLayoutEffect, useRef, useState } from 'react';
import { Animated, Easing, Modal, Keyboard, KeyboardAvoidingView, PanResponder, Platform, Pressable, StyleSheet, type TextInput, useWindowDimensions, View } from 'react-native';
import { shouldDismissSheet, shouldStartSheetDrag } from './sheetGesture';
import { followSheetKeyboard } from './sheetKeyboard';
// Keep content mounted through dismissal; backdrop and panel have independent motion.
export function BottomSheet({ visible, onClose, children, inline = false, keyboardAware = false, dismissible = true, dragFromContent = false, tall = false, blurBackdrop = false, focusInput }: { focusInput?: React.RefObject<TextInput | null>; tall?: boolean; blurBackdrop?: boolean; dragFromContent?: boolean; dismissible?: boolean; keyboardAware?: boolean; inline?: boolean; visible: boolean; onClose: () => void; children: React.ReactNode }) {
  const [mounted, setMounted] = useState(visible);
  const content = useRef({ children, focusInput });
  if (visible) content.current = { children, focusInput };
  const followsKeyboard = Platform.OS === 'ios' && !inline && !!content.current.focusInput;
  const shown = useRef(false);
  const [keyboardInset, setKeyboardInset] = useState(0);
  const opacity = useRef(new Animated.Value(0)).current;
  const offset = useRef(new Animated.Value(1)).current;
  const drag = useRef(new Animated.Value(0)).current;
  const panel = useRef<View>(null);
  const bounds = useRef({ top: 0, height: 406 });
  const startY = useRef(0);
  const latest = useRef({ visible, dismissible, dragFromContent, onClose, followsKeyboard });
  latest.current = { visible, dismissible, dragFromContent, onClose, followsKeyboard };
  const dragging = useRef(false);
  const beginDrag = () => {
    dragging.current = true;
    drag.stopAnimation();
    if (!latest.current.followsKeyboard) Keyboard.dismiss();
  };
  const restore = () => Animated.spring(drag, { toValue: 0, damping: 26, stiffness: 280, mass: 1, useNativeDriver: Platform.OS !== 'web' }).start();
  const pan = useRef(PanResponder.create({
    onStartShouldSetPanResponderCapture: event => {
      // PanResponder's y0 is not populated until AFTER capture is granted.
      startY.current = event.nativeEvent.pageY;
      panel.current?.measureInWindow((_x, y, _w, h) => { bounds.current = { top: y, height: h }; });
      return false;
    },
    onMoveShouldSetPanResponderCapture: (_event, g) => !dragging.current && latest.current.visible && latest.current.dismissible && shouldStartSheetDrag(g.dx, g.dy, startY.current, bounds.current.top, latest.current.dragFromContent ? bounds.current.height : 96),
    onPanResponderGrant: beginDrag,
    onPanResponderMove: (_event, g) => drag.setValue(Math.max(0, g.dy)),
    onPanResponderRelease: (_event, g) => {
      dragging.current = false;
      if (latest.current.dismissible && shouldDismissSheet(g.dy, g.vy, bounds.current.height)) latest.current.onClose();
      else restore();
    },
    onPanResponderTerminate: () => { dragging.current = false; restore(); },
    onPanResponderTerminationRequest: () => false,
  })).current;
  // The handle owns its touch from the start. Modal pageY and window coordinates
  // differ on iOS, so this hit area must not depend on measureInWindow during entry.
  const handlePan = useRef(PanResponder.create({
    onStartShouldSetPanResponder: () => latest.current.visible && latest.current.dismissible,
    onPanResponderGrant: beginDrag,
    onPanResponderMove: (_event, gesture) => drag.setValue(Math.max(0, gesture.dy)),
    onPanResponderRelease: (_event, gesture) => {
      dragging.current = false;
      if (latest.current.dismissible && shouldDismissSheet(gesture.dy, gesture.vy, bounds.current.height)) latest.current.onClose();
      else restore();
    },
    onPanResponderTerminate: () => { dragging.current = false; restore(); },
    onPanResponderTerminationRequest: () => false,
  })).current;
  const { height } = useWindowDimensions();

  // Subscribe before Modal.onShow focuses the field. Keep the same layout until
  // dismissal finishes even though the parent has already cleared its panel name.
  useLayoutEffect(() => {
    if (mounted && followsKeyboard) return followSheetKeyboard(height, setKeyboardInset);
    setKeyboardInset(0);
  }, [mounted, followsKeyboard, height]);
  useLayoutEffect(() => {
    if (!mounted) shown.current = false;
    // A quick reopen can reuse an already presented native modal.
    else if (visible && shown.current && followsKeyboard) focusInput?.current?.focus();
  }, [mounted, visible, followsKeyboard, focusInput]);
  useEffect(() => {
    if (visible) { drag.setValue(0); setMounted(true); }
    else Keyboard.dismiss();
    const motion = Animated.parallel([
      Animated.timing(opacity, { toValue: visible ? 1 : 0, duration: 250, useNativeDriver: Platform.OS !== 'web' }),
      Animated.timing(offset, { toValue: visible ? 0 : 1, duration: visible ? 340 : 280, easing: visible ? Easing.out(Easing.cubic) : Easing.in(Easing.cubic), useNativeDriver: Platform.OS !== 'web' }),
    ]);
    motion.start(({ finished }) => {
      if (!finished) return;
      if (!visible) setMounted(false);
      else if (!latest.current.followsKeyboard) content.current.focusInput?.current?.focus();
    });
    return () => motion.stop();
  }, [visible, opacity, offset, drag]);
  const close = () => { if (visible && dismissible && !dragging.current) onClose(); };
  const dragOpacity = drag.interpolate({ inputRange: [0, height * .6], outputRange: [1, 0], extrapolate: 'clamp' });
  // The keyboard owns vertical movement for an autofocused iOS sheet. A second
  // full-screen translation would move the field underneath the rising keyboard.
  const translateY = followsKeyboard ? drag : Animated.add(drag, offset.interpolate({ inputRange: [0, 1], outputRange: [0, height] }));
  const sheet = <Animated.View ref={panel} {...pan.panHandlers} onLayout={event => { bounds.current.height = event.nativeEvent.layout.height; }} onAccessibilityEscape={close} pointerEvents={visible ? 'auto' : 'none'} accessibilityViewIsModal style={{ maxHeight: height * (tall ? .92 : .85), flexShrink: 1, opacity: followsKeyboard ? opacity : 1, transform: [{ translateY }] }}>
        {content.current.children}
        {dismissible && <View {...handlePan.panHandlers} accessible accessibilityRole="button" accessibilityLabel="下拉收起浮层" accessibilityActions={[{ name: 'activate', label: '收起' }]} onAccessibilityAction={close} style={{ position: 'absolute', top: 0, left: '25%', right: '25%', height: 30, zIndex: 2 }} />}
      </Animated.View>;
  const body = <View style={{ flex: 1, justifyContent: 'flex-end' }}>
      <Animated.View style={[StyleSheet.absoluteFillObject, { backgroundColor: '#000a', opacity: Animated.multiply(opacity, dragOpacity) }]}>{blurBackdrop && <BlurView pointerEvents="none" intensity={35} tint="dark" style={StyleSheet.absoluteFillObject} />}<Pressable accessibilityRole="button" accessibilityLabel="关闭浮层" disabled={!visible || !dismissible} onPress={close} style={{ flex: 1 }} /></Animated.View>
      {followsKeyboard
        ? <View pointerEvents="box-none" style={{ flex: 1, justifyContent: 'flex-end', paddingBottom: keyboardInset }}>{sheet}</View>
        : <KeyboardAvoidingView enabled={keyboardAware || !!content.current.focusInput} behavior={Platform.OS === 'ios' ? 'padding' : 'height'} pointerEvents="box-none" style={{ flex: 1, justifyContent: 'flex-end' }}>{sheet}</KeyboardAvoidingView>}
      {!inline && <ToastOverlay />}
    </View>;
  if (!mounted) return null;
  return inline ? <View style={StyleSheet.absoluteFillObject}>{body}</View> : <Modal visible transparent animationType="none" onShow={() => {
    shown.current = true;
    if (visible && followsKeyboard) focusInput?.current?.focus();
  }} onRequestClose={close} statusBarTranslucent navigationBarTranslucent>{body}</Modal>;
}
