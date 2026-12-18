import React, { memo, useEffect, useState } from 'react';
import { Animated, StyleSheet } from 'react-native';
import { LinearGradient } from 'expo-linear-gradient';
import { openingColorAt } from './palette';

export const OpeningVeil = memo(function OpeningVeil({ time, initialTime }: { time: Animated.Value; initialTime: number }) {
  const [color, setColor] = useState(() => openingColorAt(initialTime));
  useEffect(() => {
    const update = (value: number) => setColor(openingColorAt(value));
    // This isolated layer updates only when the colour changes. Replaying or
    // seeking updates the same mounted gradient without restarting the clock.
    const id = time.addListener(({ value }) => update(value));
    return () => time.removeListener(id);
  }, [time]);
  return <LinearGradient pointerEvents="none" colors={[`${color}00`, color]} style={StyleSheet.absoluteFillObject} />;
});
