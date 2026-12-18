import React from 'react';
import { StyleSheet, View } from 'react-native';
import { LinearGradient } from 'expo-linear-gradient';

// A sibling of the ScrollView: content scrolls behind the fade, controls stay fixed.
export function FixedNavigation({ top, height, children }: { top: number; height: number; children: React.ReactNode }) {
  return <View pointerEvents="box-none" style={[styles.root, { height: top + height + 20 }]}>
    <LinearGradient pointerEvents="none" colors={['#000', '#000c', '#0000']} locations={[0, .42, 1]} style={StyleSheet.absoluteFillObject} />
    <View pointerEvents="box-none" style={{ marginTop: top, height }}>{children}</View>
  </View>;
}
const styles = StyleSheet.create({ root: { position: 'absolute', left: 0, top: 0, right: 0, zIndex: 10 } });
