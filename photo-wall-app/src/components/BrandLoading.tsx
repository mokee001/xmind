import React, { memo, useContext, useEffect, useRef, useState } from 'react';
import { Animated, Easing, View, type ActivityIndicatorProps } from 'react-native';
import { NavigationContext } from '@react-navigation/native';
import Svg, { Path } from 'react-native-svg';
import { useMotionSettings } from '../motion/useMotion';
import { BRAND_O_CONTOURS } from './brandLoadingGeometry';

const AnimatedPath = Animated.createAnimatedComponent(Path);
type Props = Omit<ActivityIndicatorProps, 'size'> & { size?: number | 'small' | 'large'; active?: boolean };

/** A stationary brand O with light travelling along its original vector contour. */
export const BrandLoading = memo(function BrandLoading({ size = 22, color = '#f5f5f5',
  active = true, animating = true, hidesWhenStopped = true, style, accessibilityLabel, accessible, ...rest }: Props) {
  const diameter = typeof size === 'number' ? size : size === 'large' ? 44 : 22;
  const { active: foreground, reduced } = useMotionSettings();
  // Loading also appears before NavigationContainer exists during startup.
  const navigation = useContext(NavigationContext);
  const [focused, setFocused] = useState(() => navigation?.isFocused() ?? true);
  const offset = useRef(new Animated.Value(0)).current;
  useEffect(() => {
    setFocused(navigation?.isFocused() ?? true);
    const focus = navigation?.addListener('focus', () => setFocused(true));
    const blur = navigation?.addListener('blur', () => setFocused(false));
    return () => { focus?.(); blur?.(); };
  }, [navigation]);
  useEffect(() => {
    if (!active || !animating || !foreground || !focused || reduced !== false) return;
    let alive = true;
    let animation: Animated.CompositeAnimation | undefined;
    const run = (from: number) => {
      if (!alive) return;
      animation = Animated.timing(offset, { toValue: 1,
        duration: Math.max(1, 2200 * (1 - from)), easing: Easing.linear,
        // SVG strokeDashoffset is a native path prop, not a supported native-driver style.
        // Animated updates it directly without rendering React on every frame.
        useNativeDriver: false, isInteraction: false });
      animation.start(({ finished }) => {
        if (!alive || !finished) return;
        offset.setValue(0); run(0);
      });
    };
    offset.stopAnimation(run);
    return () => { alive = false; animation?.stop(); };
  }, [active, animating, foreground, focused, reduced, offset]);
  if (!animating && hidesWhenStopped) return null;
  const strokeWidth = diameter < 32 ? 4 : 2.4;
  return <View {...rest} accessible={accessible ?? !!accessibilityLabel} accessibilityLabel={accessibilityLabel}
    accessibilityRole="progressbar" accessibilityState={{ busy: !!animating }}
    style={[{ width: diameter, height: diameter, alignSelf: 'center', alignItems: 'center', justifyContent: 'center' }, style]}>
    <Svg width={diameter} height={diameter} viewBox="156 0 78 76" accessible={false}>
      {BRAND_O_CONTOURS.map((contour, index) => <React.Fragment key={index}>
        <Path d={contour.d} fill="none" stroke={color ?? '#f5f5f5'} strokeWidth={strokeWidth} strokeLinejoin="round" opacity={.18} />
        <AnimatedPath d={contour.d} fill="none" stroke={color ?? '#f5f5f5'} strokeWidth={strokeWidth}
          strokeLinecap="round" strokeLinejoin="round" strokeDasharray={[contour.length * .2, contour.length * .8]}
          strokeDashoffset={offset.interpolate({ inputRange: [0, 1], outputRange: [0, -contour.length] })} />
      </React.Fragment>)}
    </Svg>
  </View>;
});
