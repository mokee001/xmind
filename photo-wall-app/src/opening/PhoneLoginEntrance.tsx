import React, { useCallback, useEffect, useRef, useState } from 'react';
import { Animated, Easing, Platform, StyleSheet, View, useWindowDimensions } from 'react-native';
import { useMotionSettings } from '../motion/useMotion';
import { PhoneLogin } from '../login/PhoneLogin';
import { OpeningScene } from './OpeningScene';
import { runEntrance } from './entranceLifecycle';
import { BrandFrame } from '../components/BrandFrame';

const ENTRANCE_MS = 980;
type Props = Omit<React.ComponentProps<typeof PhoneLogin>, 'onBack' | 'entrance'> & {
  time: Animated.Value;
  finished: boolean;
  active?: boolean;
  idleStart?: number;
  renderNext?: (back: () => void) => React.ReactNode;
  onOpeningReady?: () => void;
  onLoginPageChange?: (open: boolean) => void;
};

// Own both sides of the handoff so the visible artwork and native image views
// survive the tap. Rebuilding a copy on another route reloads images and flashes.
export function PhoneLoginEntrance({ time, finished, active = true, idleStart = 0, renderNext, onOpeningReady, onLoginPageChange, ...login }: Props) {
  const { width, height } = useWindowDimensions();
  const { reduced, active: foreground } = useMotionSettings();
  const progress = useRef(new Animated.Value(0)).current;
  const requested = useRef(false);
  const [showLogin, setShowLogin] = useState(false);
  const [complete, setComplete] = useState(false);
  const [laidOut, setLaidOut] = useState(false);
  const settle = useCallback(() => {
    if (!requested.current) return;
    progress.setValue(1);
    setComplete(true);
  }, [progress]);
  const enter = () => {
    if (requested.current) return;
    requested.current = true;
    onLoginPageChange?.(true);
    setShowLogin(true);
  };
  const back = () => {
    requested.current = false;
    onLoginPageChange?.(false);
    progress.stopAnimation();
    progress.setValue(0);
    setComplete(false);
    setLaidOut(false);
    setShowLogin(false);
  };

  useEffect(() => {
    if (!showLogin || complete) return;
    const deadline = setTimeout(settle, ENTRANCE_MS + 1200);
    return () => clearTimeout(deadline);
  }, [showLogin, complete, settle]);
  useEffect(() => {
    if (!showLogin || complete) return;
    if (reduced || !foreground) { settle(); return; }
    if (reduced === null || !laidOut) return;
    return runEntrance(Animated.timing(progress, {
      toValue: 1, duration: ENTRANCE_MS, easing: Easing.inOut(Easing.cubic), useNativeDriver: Platform.OS !== 'web',
    }), settle, ENTRANCE_MS + 400);
  }, [showLogin, complete, laidOut, progress, reduced, foreground, settle]);

  return <View style={s.root}>
    {/* Only artwork scales. The native navigator always owns a full-size view. */}
    {showLogin && <View testID="login-page" style={StyleSheet.absoluteFillObject} onLayout={() => setLaidOut(true)}
      pointerEvents={complete ? 'auto' : 'none'} accessibilityElementsHidden={!complete} importantForAccessibility={complete ? 'auto' : 'no-hide-descendants'}>
      {renderNext ? renderNext(back) : <PhoneLogin {...login} onBack={back} entrance={progress} showBrandFrame={false} />}
    </View>}
    <View testID="login-transition-overlay" style={[StyleSheet.absoluteFillObject, { opacity: complete ? 0 : 1 }]}
      pointerEvents={showLogin ? 'none' : 'auto'} accessibilityElementsHidden={showLogin} importantForAccessibility={showLogin ? 'no-hide-descendants' : 'auto'}>
      <OpeningScene time={time} width={width} height={height} finished={finished}
        onReady={onOpeningReady}
        showBrandFrame={false} journey={!!renderNext} active={active && !showLogin} idleStart={idleStart} exitProgress={progress} onLogin={enter} />
    </View>
    {/* One stationary frame spans the opening, both auth routes and verification.
        It must not be scaled/faded with the artwork or slide with the navigator. */}
    <BrandFrame width={width} height={height} opacity={time.interpolate({ inputRange: [3380, 3560], outputRange: [0, 1], extrapolate: 'clamp' })} />
  </View>;
}

const s = StyleSheet.create({ root: { flex: 1, backgroundColor: '#000', overflow: 'hidden' } });
