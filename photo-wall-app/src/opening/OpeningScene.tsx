import React, { memo, useEffect, useMemo, useRef } from 'react';
import { Animated, Pressable, StyleSheet, Text, View } from 'react-native';
import { Image, type ImageSource } from 'expo-image';
import { artwork as a } from './assets';
import { stages, TRANSITION, DURATION } from './timeline';
import { useLoopProgress } from '../motion/useMotion';
import { VectorArtwork, ZoomVectorArtwork } from '../components/VectorArtwork';
import { BrandFrame } from '../components/BrandFrame';
import { OpeningVeil } from './OpeningVeil';
import { preparedOpeningImage } from './preparedImages';

export const DESIGN = { width: 393, height: 852 };
// The next copy starts beyond the final frame so the wrap stays invisible.
export const FRAME_LOOP_DISTANCE = 980;
const fill = StyleSheet.absoluteFillObject;
const rect = (left: number, top: number, width: number, height: number) =>
  ({ position: 'absolute' as const, left, top, width, height });

function Picture({ source, x, y, w, h, radius = 0 }: {
  source: ImageSource; x: number; y: number; w: number; h: number; radius?: number;
}) {
  return <Image source={typeof source === 'number' ? preparedOpeningImage(source) : source} contentFit="cover" transition={0}
    style={{ ...rect(x, y, w, h), borderRadius: radius }} accessibilityElementsHidden />;
}

// Borderless photo layers from Figma 860:25115. Keep the original image fills.
const RedCard = memo(function RedCard() {
  return <View style={{ width: 147, height: 181 }}>
    <Picture source={a.redPhoto} x={0} y={0} w={147} h={181} radius={16} />
  </View>;
});
const StarCard = memo(function StarCard() {
  return <View style={{ width: 140, height: 172 }}>
    <Picture source={a.bottomPhoto} x={0} y={0} w={140} h={172} radius={16} />
  </View>;
});
const WhiteCard = memo(function WhiteCard() {
  return <View style={{ width: 83, height: 118 }}>
    <Picture source={a.whitePhotoBase} x={0} y={0} w={83} h={118} radius={16} />
    <Picture source={a.whitePhoto} x={0} y={0} w={83} h={118} radius={16} />
  </View>;
});
const BlueCard = memo(function BlueCard() {
  return <Picture source={a.bluePhoto} x={0} y={0} w={101.876} h={144.979} />;
});
const PartyCard = memo(function PartyCard() {
  return <View style={{ width: 91, height: 116, borderRadius: 16, backgroundColor: 'white' }}>
    <Picture source={a.partyPhoto} x={0} y={0} w={91} h={116} radius={16} />
  </View>;
});

// Export bounds include the small left/bottom vector overflow in the design.
const logos = [
  { source: a.openingEch, x: 119.59, y: 339.541, w: 154.436, h: 89.5421 },
  { source: a.openingEch, x: 119.59, y: 339.541, w: 154.436, h: 89.5421 },
  { source: a.openingEcho, x: 91.59, y: 332.509, w: 209.981, h: 96.5728 },
  { source: a.openingEcho0, x: 59.59, y: 312.577, w: 274.405, h: 116.505 },
  { source: a.openingBlack, x: 36.59, y: 312.577, w: 320.648, h: 116.506 },
  { source: a.openingWhite, x: 36.59, y: 312.577, w: 320.648, h: 116.506 },
];
// Center of the capital O in the new wordmark, relative to the exported SVG.
// Center of the first O's transparent counter, measured in the exported SVG.
const LOGO_PIVOT = { x: 175.375, y: 60.5 };

type Props = {
  time: Animated.Value;
  width: number;
  height: number;
  showDeviceChrome?: boolean;
  finished: boolean;
  active?: boolean;
  animateIdle?: boolean;
  idleStart?: number;
  hideLogo?: boolean;
  exitProgress?: Animated.Value;
  journey?: boolean;
  onLogin: (drift: number) => void;
  onReady?: () => void;
  showBrandFrame?: boolean;
  initialTime?: number;
};

export function OpeningScene({ time, width, height, showDeviceChrome = false, finished, active = true, animateIdle = true, idleStart = 0, hideLogo = false, exitProgress, journey = false, onLogin, onReady, showBrandFrame = true, initialTime = finished ? DURATION : 0 }: Props) {
  const drift = useLoopProgress(FRAME_LOOP_DISTANCE / 12 * 1000, finished && active && animateIdle, idleStart);
  const leaving = useRef(false);
  useEffect(() => { if (active) leaving.current = false; }, [active]);
  const login = () => {
    if (!finished || !active || leaving.current) return;
    leaving.current = true;
    drift.stopAnimation(value => onLogin(value));
  };
  const scale = Math.min(width / DESIGN.width, height / DESIGN.height);
  // Preserve artwork proportions on shorter phones; only decorative canvas is fixed.
  const offsetX = (width - DESIGN.width * scale) / 2;
  const offsetY = (height - DESIGN.height * scale) / 2;
  const restingExit = useRef(new Animated.Value(0)).current;
  const exit = exitProgress ?? restingExit;
  // The same loaded capital O expands around its transparent center. Keep its
  // native image view and the scrolling strip alive through the entire handoff.
  const target = Math.hypot(width / 2, height / 2) / (7 * scale) + 2;
  const exitMotion = useMemo(() => ({
    background: exit.interpolate({ inputRange: [0, .38, .62, 1], outputRange: [1, 1, 0, 0], extrapolate: 'clamp' }),
    logo: exit.interpolate({ inputRange: [0, .72, .85, 1], outputRange: [1, 1, 0, 0], extrapolate: 'clamp' }),
  }), [exit, target]);
  const motion = useMemo(() => {
    const interpolate = (inputRange: number[], outputRange: number[]) =>
      time.interpolate({ inputRange, outputRange, extrapolate: 'clamp' });
    const enter = (start: number) => interpolate([start, start + 70, start + 150, start + 240], [0, .55, .94, 1]);
    const appear = (start: number) => interpolate([start, start + TRANSITION], [0, 1]);
    return {
      backgrounds: stages.map((s, i) => i === 0 ? 1 : appear(s.start)),
      photos: [enter(620), enter(1220), enter(1820), enter(2420)],
      bottom: appear(3380),
      subtitle: appear(3380),
      subtitleY: interpolate([3380, 3560], [8, 0]),
      button: appear(3380),
      play: interpolate([3380, 3560], [1, .23 / .6]),
      flame: interpolate([3380, 3560], [1, .3]),
      logos: stages.map((stage, i) => {
        // One persistent Ech layer spans both yellow stages. A second crossfade
        // would briefly reduce opacity and move it when the first photo appears.
        if (i === 0) return {
          // Keep the outgoing opaque until its replacement fully covers it.
          // Complementary alpha fades expose the background at the midpoint.
          opacity: interpolate([0, 120, 520, stages[2].start + TRANSITION, stages[2].start + TRANSITION + 1], [0, 0, 1, 1, 0]),
          x: interpolate([stages[2].start, stages[2].start + TRANSITION], [0, logos[2].x - logos[0].x]),
          y: interpolate([120, 520], [38.049, 0]),
        };
        const end = stages[i + 1]?.start;
        // All exports share the same baseline and existing letter geometry.
        // Move both copies together so Ech never doubles or jumps when O joins.
        const enteringX = interpolate([stage.start, stage.start + TRANSITION], [logos[i - 1].x - logos[i].x, 0]);
        const leavingX = end ? interpolate([end, end + TRANSITION], [0, logos[i + 1].x - logos[i].x]) : 0;
        return {
          opacity: interpolate(end ? [stage.start, stage.start + TRANSITION, end + TRANSITION, end + TRANSITION + 1] : [stage.start, stage.start + TRANSITION], end ? [0, 1, 1, 0] : [0, 1]),
          x: Animated.add(enteringX, leavingX),
          y: 0,
        };
      }),
    };
  }, [time]);
  const opacity = useMemo(() => ({
    logos: motion.logos.map(logo => Animated.multiply(logo.opacity, exitMotion.logo)),
    subtitle: Animated.multiply(motion.subtitle, exitMotion.background),
    button: Animated.multiply(motion.button, exitMotion.background),
  }), [motion, exitMotion]);

  return <View style={{ width, height, overflow: 'hidden' }}>
    <Animated.View pointerEvents="none" style={[fill, { backgroundColor: '#000', opacity: exitMotion.background }]} />
    <View style={{ ...rect(offsetX, offsetY, DESIGN.width, DESIGN.height), transform: [{ scale }], transformOrigin: 'top left' }}>
      <Animated.View pointerEvents="none" style={[fill, { opacity: exitMotion.background }]}>
      {stages.map((s, i) => <Animated.View key={`bg-${i}`} pointerEvents="none"
        style={{ ...fill, backgroundColor: s.color, opacity: motion.backgrounds[i] }} />)}

      <View pointerEvents="none" accessibilityElementsHidden importantForAccessibility="no-hide-descendants" style={fill}>
        <Animated.View style={[fill, { opacity: motion.play }]}><Picture source={a.openingPlay} x={234.453} y={0} w={115.662} h={82.219} /></Animated.View>
        <Animated.View style={[fill, { opacity: motion.flame }]}><Picture source={a.openingFlame} x={5.738} y={419.397} w={107.49} h={147.655} /></Animated.View>
        <Picture source={a.openingStar} x={196} y={610} w={140} h={120} />
        <Animated.View testID="opening-frame-strip" style={{ ...fill, transform: [{ translateY: drift.interpolate({ inputRange: [0, 1], outputRange: [0, -FRAME_LOOP_DISTANCE] }) }] }}>
          {(finished ? [0, FRAME_LOOP_DISTANCE] : [0]).map(top => <View key={top} style={{ ...fill, top }}>
            <Animated.View style={{ ...rect(45, 72, 147, 181), transform: [{ scale: motion.photos[0] }] }}><RedCard /></Animated.View>
            <Animated.View style={{ ...rect(282, 452, 83, 118), transform: [{ scale: motion.photos[1] }] }}><WhiteCard /></Animated.View>
            <Animated.View style={{ ...rect(41, 553, 101.876, 144.979), transform: [{ scale: motion.photos[2] }] }}><BlueCard /></Animated.View>
            <Animated.View style={{ ...rect(264, 185, 91, 116), transform: [{ scale: motion.photos[3] }] }}><PartyCard /></Animated.View>
            <Animated.View style={{ ...rect(212, 698, 140, 172), opacity: motion.bottom }}><StarCard /></Animated.View>
          </View>)}
        </Animated.View>

        <OpeningVeil time={time} initialTime={initialTime} />
      </View>
      </Animated.View>

      <View accessible accessibilityLabel="EchO0o. Let Memories Echo !" accessibilityRole="header" style={fill} pointerEvents="none">
        <Animated.View style={{ ...rect(76.014, 435.162, 248, 76), opacity: opacity.subtitle, transformOrigin: 'top left',
          transform: [{ translateY: motion.subtitleY }, { rotate: '-5deg' }, { skewX: '-10deg' }, { scaleY: .98 }] }}>
          <Text style={styles.subtitle}>{'Let Memories \nEcho !'}</Text>
        </Animated.View>
        {!hideLogo && logos.map((logo, i) => i === 1 ? null : i === 5 ? <Animated.View key={i} accessibilityElementsHidden needsOffscreenAlphaCompositing
          testID="login-zoom-logo" style={[fill, { opacity: opacity.logos[i] }]}>
          <ZoomVectorArtwork source={logo.source} width={DESIGN.width} height={DESIGN.height}
            x={logo.x} y={logo.y} pivotX={LOGO_PIVOT.x} pivotY={LOGO_PIVOT.y} target={target} centerProgress={exit} />
        </Animated.View> : <Animated.View key={i} accessibilityElementsHidden needsOffscreenAlphaCompositing
          style={{ ...rect(logo.x, logo.y, logo.w, logo.h), opacity: opacity.logos[i],
            transform: [{ translateX: motion.logos[i].x }, { translateY: motion.logos[i].y }] }}>
          <VectorArtwork source={logo.source} width={logo.w} height={logo.h} onReady={i === 0 ? onReady : undefined} />
        </Animated.View>)}
      </View>

      {showDeviceChrome && <>
        <View style={fill} pointerEvents="none" accessibilityElementsHidden>
          <Chrome light={false} />
          <Animated.View style={{ ...fill, opacity: motion.bottom }}><Chrome light /></Animated.View>
        </View>
        <View style={{ ...rect(127, 839, 139, 5), backgroundColor: '#000', borderRadius: 100 }} />
      </>}

      <Animated.View style={{ ...rect(48, 733, 297, 56), opacity: opacity.button }} pointerEvents={finished && active ? 'auto' : 'none'}>
        <Pressable accessibilityRole="button" accessibilityLabel={journey ? "开启照片之旅" : "手机号登录"} disabled={!finished || !active}
          onPress={login} style={({ pressed }) => [styles.login, pressed && { opacity: .8, transform: [{ scale: .985 }] }]}>
          {!journey && <Image source={a.phone} style={{ width: 20, height: 20 }} contentFit="contain" />}
          <Text style={styles.loginLabel}>{journey ? "开启照片之旅" : "手机号登录"}</Text>
        </Pressable>
      </Animated.View>
    </View>
    {showBrandFrame && <BrandFrame width={width} height={height} opacity={motion.button} />}
  </View>;
}

function Chrome({ light }: { light: boolean }) {
  return <View style={{ ...rect(0, 0, 393, 54) }}>
    <Text style={{ ...rect(28, 17, 50, 22), fontSize: 16, fontWeight: '600', color: light ? '#fff' : '#000' }}>9:41</Text>
    <Picture source={light ? a.batteryLight : a.batteryDark} x={347.074} y={21} w={25.2259} h={12} />
    <Picture source={light ? a.wifiLight : a.wifiDark} x={324.647} y={21.59} w={15.8231} h={11.38} />
    <Picture source={light ? a.cellularLight : a.cellularDark} x={300} y={21.497} w={17.7231} h={11.2859} />
  </View>;
}

const styles = StyleSheet.create({
  subtitle: { fontFamily: 'ClashBold', fontSize: 38, lineHeight: 38, color: '#f5f5f5', textAlign: 'center', includeFontPadding: false },
  login: { flex: 1, borderRadius: 100, backgroundColor: '#fff', borderColor: '#00000033', borderWidth: .5,
    flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 12, paddingLeft: 24, paddingRight: 32 },
  loginLabel: { fontSize: 16, fontFamily: 'ClashMedium', color: '#000', lineHeight: 24 },
});
