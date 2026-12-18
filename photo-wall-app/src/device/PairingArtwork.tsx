import React, { useEffect, useRef } from 'react';
import { Animated, Easing, StyleSheet, View } from 'react-native';
import { Image } from 'expo-image';
import { useMotionSettings } from '../motion/useMotion';

// Coordinates are from the 393 pt design. One scale preserves the rear device's
// aspect ratio and keeps the pointer attached to the physical power button.
export function PairingArtwork({ width, top, scale, pairing = false }: { width: number; top: number; scale: number; pairing?: boolean }) {
  const fill = useRef(new Animated.Value(0)).current;
  const { reduced, active } = useMotionSettings();
  useEffect(() => {
    fill.setValue(reduced ? 1 : 0);
    if (pairing || reduced !== false || !active) return;
    const animation = Animated.loop(Animated.sequence([
      Animated.timing(fill, { toValue: 1, duration: 3000, easing: Easing.linear, useNativeDriver: false, isInteraction: false }),
      Animated.delay(550),
      Animated.timing(fill, { toValue: 0, duration: 0, useNativeDriver: false, isInteraction: false }),
      Animated.delay(450),
    ]));
    animation.start();
    return () => animation.stop();
  }, [fill, pairing, reduced, active]);
  const box = (left: number, y: number, w: number, h: number) => ({ position: 'absolute' as const, left: left * scale, top: y * scale, width: w * scale, height: h * scale });
  const cx = pairing ? 305 : 277, cy = pairing ? 245 : 240;
  return <View pointerEvents="none" accessibilityElementsHidden importantForAccessibility="no-hide-descendants" style={{ position: 'absolute', left: (width - 393 * scale) / 2, top, width: 393 * scale, height: 300 * scale }}>
    {pairing ? <Image source={require('../../assets/pairing/pairing-line.svg')} contentFit="fill" style={box(40, 67.5, 93.5, 197.5)} /> : <>
      <Image source={require('../../assets/pairing/wireless.svg')} style={box(64, 177, 24, 24)} />
      <Image source={require('../../assets/pairing/phone.svg')} style={box(47, 207, 58, 58)} />
    </>}
    <Image source={require('../../assets/pairing/rear.png')} contentFit="contain" style={box(pairing ? 142 : 114, pairing ? 4 : 0, 183, 265)} />
    {!pairing && <>
      <View style={[box(cx - 32, cy - 32, 64, 64), { borderRadius: 32 * scale, backgroundColor: '#ffffff1a' }]} />
      <View style={[box(cx - 21, cy - 21, 42, 42), { borderRadius: 21 * scale, backgroundColor: '#ffffff1a' }]} />
      <View style={[box(cx - 16, cy - 16, 32, 32), { borderRadius: 16 * scale, overflow: 'hidden' }]}>
        <Animated.View testID="long-press-fill" style={{ position: 'absolute', bottom: 0, width: '100%', height: fill.interpolate({ inputRange: [0, 1], outputRange: [0, 32 * scale] }), backgroundColor: '#ffffff55' }} />
      </View>
    </>}
    <View style={[box(cx - 16, cy - 16, 32, 32), { borderRadius: 16 * scale, borderWidth: scale, borderStyle: 'dashed', borderColor: '#fff' }]} />
    <View style={box(pairing ? 297 : 267, pairing ? 254 : 252, 32.086, 39.373)}>
      {/* Figma's pointer export includes shadow padding around the actual hand. */}
      <Image source={require('../../assets/pairing/hand.svg')} contentFit="fill" style={{ ...StyleSheet.absoluteFillObject, left: -138.964 * scale, top: -115.803 * scale, width: 310.014 * scale, height: 317.301 * scale }} />
    </View>
  </View>;
}
