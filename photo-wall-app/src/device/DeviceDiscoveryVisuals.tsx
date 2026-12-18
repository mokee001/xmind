import React, { useEffect, useRef, useState } from 'react';
import { AccessibilityInfo, Animated, Easing, Pressable, ScrollView, StyleSheet, Text, View } from 'react-native';
import { Image } from 'expo-image';
import { artwork } from '../opening/assets';
import type { FoundDevice } from './bleProvisioning';

const radar = require('../../assets/device/c5727.svg');
const deviceImage = require('../../assets/device/echo-device-rotation.gif');
const ornaments = [
  { source: artwork.redStar, left: 11, top: 79, width: 31, height: 14, rotate: '0deg' },
  { source: artwork.pixels, left: 139, top: 30, width: 17, height: 25, rotate: '180deg' },
  { source: artwork.purpleStar, left: 120, top: 145, width: 27, height: 26, rotate: '0deg' },
];

export function DeviceScanRadar() {
  // Wait for the system preference before starting any motion.
  const [reduceMotion, setReduceMotion] = useState(true);
  const rotation = useRef(new Animated.Value(0)).current;
  const pops = useRef(ornaments.map(() => new Animated.Value(1))).current;
  useEffect(() => {
    let active = true;
    AccessibilityInfo.isReduceMotionEnabled().then(value => { if (active) setReduceMotion(value); }).catch(() => {});
    const listener = AccessibilityInfo.addEventListener('reduceMotionChanged', setReduceMotion);
    return () => { active = false; listener.remove(); };
  }, []);
  useEffect(() => {
    rotation.setValue(0);
    pops.forEach(value => value.setValue(reduceMotion ? 1 : 0));
    if (reduceMotion) return;
    const sweep = Animated.loop(Animated.timing(rotation, { toValue: 1, duration: 3600, easing: Easing.linear, useNativeDriver: true, isInteraction: false }));
    const entrance = Animated.stagger(480, pops.map(value => Animated.spring(value, {
      toValue: 1, stiffness: 190, damping: 11, mass: 0.8, useNativeDriver: true, isInteraction: false,
    })));
    sweep.start(); entrance.start();
    return () => { sweep.stop(); entrance.stop(); };
  }, [reduceMotion, rotation, pops]);
  return <View style={s.radar} pointerEvents="none" accessibilityElementsHidden importantForAccessibility="no-hide-descendants">
    <Animated.View style={{ width: 198, height: 198, transform: [{ rotate: rotation.interpolate({ inputRange: [0, 1], outputRange: ['0deg', '360deg'] }) }] }}>
      <Image source={radar} style={{ width: 198, height: 200.25 }} />
    </Animated.View>
    {ornaments.map((item, index) => <Animated.View key={index} style={{ position: 'absolute', left: item.left, top: item.top,
      width: item.width, height: item.height, opacity: pops[index].interpolate({ inputRange: [0, 0.4, 1], outputRange: [0, 1, 1], extrapolate: 'clamp' }),
      transform: [{ translateY: pops[index].interpolate({ inputRange: [0, 1], outputRange: [14, 0] }) }, { scale: pops[index] }],
    }}><Image source={item.source} style={{ width: '100%', height: '100%', transform: [{ rotate: item.rotate }] }} /></Animated.View>)}
  </View>;
}

export function DeviceCarousel({ devices, selected, width, disabled, onSelect }: {
  devices: FoundDevice[]; selected: FoundDevice | null; width: number; disabled: boolean; onSelect: (device: FoundDevice) => void;
}) {
  const scroll = useRef<ScrollView>(null);
  const active = Math.max(0, devices.findIndex(item => item.deviceId === selected?.deviceId));
  const activeRef = useRef(active); activeRef.current = active;
  useEffect(() => { scroll.current?.scrollTo({ x: activeRef.current * width, animated: false }); }, [width]);
  return <View style={s.carousel}>
    <ScrollView ref={scroll} horizontal pagingEnabled bounces={false} scrollEnabled={!disabled && devices.length > 1}
      showsHorizontalScrollIndicator={false} scrollEventThrottle={16} style={{ width, height: 178 }}
      onScroll={event => {
        const index = Math.max(0, Math.min(devices.length - 1, Math.round(event.nativeEvent.contentOffset.x / width)));
        if (!disabled && devices[index] && index !== activeRef.current) onSelect(devices[index]);
      }}>
      {devices.map((device, index) => <View key={device.deviceId} style={[s.card, { width }]}
        accessibilityElementsHidden={index !== active} importantForAccessibility={index !== active ? 'no-hide-descendants' : 'auto'}>
        <Image source={deviceImage} contentFit="contain" style={{ width: 147, height: 147 }} />
        <Text numberOfLines={1} style={s.name}>{device.deviceName}</Text>
      </View>)}
    </ScrollView>
    {devices.length > 1 && <View style={s.pagination}>
      {devices.map((device, index) => <Pressable key={device.deviceId} disabled={disabled} accessibilityRole="button"
        accessibilityLabel={`第 ${index + 1} 个设备，共 ${devices.length} 个，${device.deviceName}`} accessibilityState={{ selected: index === active, disabled }}
        onPress={() => { onSelect(device); scroll.current?.scrollTo({ x: index * width, animated: false }); }} style={s.dotTarget}>
        <View style={[s.dot, index === active && s.activeDot]} />
      </Pressable>)}
    </View>}
  </View>;
}
const s = StyleSheet.create({
  radar: { position: 'absolute', top: 126, width: 198, height: 200.25 },
  carousel: { position: 'absolute', top: 108, alignItems: 'center' },
  card: { alignItems: 'center', gap: 8 },
  name: { color: '#fff', fontSize: 14, lineHeight: 18, fontFamily: 'ClashRegular', maxWidth: '80%', textAlign: 'center' },
  pagination: { flexDirection: 'row', height: 24, alignItems: 'center', justifyContent: 'center', marginTop: -8 },
  dotTarget: { width: 10, height: 24, justifyContent: 'center', alignItems: 'center' },
  dot: { width: 5, height: 5, borderRadius: 3, backgroundColor: '#ffffff21' }, activeDot: { backgroundColor: '#fff' },
});
