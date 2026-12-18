import React from 'react';
import { Animated, StyleSheet } from 'react-native';

// Figma 1163:5645: 8pt inside stroke, 55pt corners on a 393×852 canvas.
export function BrandFrame({ width, height, opacity = 1 }: {
  width: number; height: number; opacity?: number | Animated.AnimatedInterpolation<number> | Animated.Value;
}) {
  const scale = Math.min(width / 393, height / 852);
  return <Animated.View pointerEvents="none" accessibilityElementsHidden importantForAccessibility="no-hide-descendants"
    testID="brand-frame" style={[StyleSheet.absoluteFillObject, {
      opacity, borderWidth: 8 * scale, borderRadius: 55 * scale, borderColor: '#FF2442',
    }]} />;
}
