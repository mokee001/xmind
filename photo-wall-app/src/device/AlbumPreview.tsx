import React from 'react';
import { useLoopProgress } from '../motion/useMotion';
import { Animated, StyleSheet, Text, View } from 'react-native';
import { Image, ImageSource } from 'expo-image';
import { LinearGradient } from 'expo-linear-gradient';

// Figma 599:2378: decorative sample albums, not the user's photo library.
const art = {
  leather: require('../../assets/device/cd4be.png'), cat: require('../../assets/device/6c8aa.png'),
  heart: require('../../assets/device/93f23.png'), dog: require('../../assets/device/d2f47.png'),
  zipper: require('../../assets/device/7b601.png'), party: require('../../assets/device/c7d24.png'),
  frames: require('../../assets/device/f6468.png'), backPhoto: require('../../assets/device/b6dbc.png'),
  backOverlay: require('../../assets/device/c41e3.png'), frontPhoto: require('../../assets/device/7a34d.png'),
  frontOverlay: require('../../assets/device/072f4.png'), lines: require('../../assets/device/06d96.png'),
  star: require('../../assets/device/67dc0.png'), pet: require('../../assets/device/462cf.png'),
  puppy: require('../../assets/device/7239c.png'), bubble: require('../../assets/device/2c15a.png'),
};

function Picture({ source, x, y, w, h, rotate = 0, flipY = false }: {
  source: ImageSource; x: number; y: number; w: number; h: number; rotate?: number; flipY?: boolean;
}) {
  return <Image source={source} contentFit="cover" style={{ position: 'absolute', left: x, top: y, width: w, height: h, transform: [{ rotate: `${rotate}deg` }, { scaleY: flipY ? -1 : 1 }] }} />;
}

function Labels({ title, subtitle, color, dark = false }: { title: string; subtitle: string; color: string; dark?: boolean }) {
  return <>
    <LinearGradient colors={[`${color}00`, color, color]} locations={[0, .5, 1]} style={s.fade} />
    <View style={s.labels}><Text style={[s.label, dark && s.dark]}>{title}</Text><Text style={[s.english, dark && s.dark]}>{subtitle}</Text></View>
  </>;
}

function Card({ children, count }: { children: React.ReactNode; count: number }) {
  return <View style={s.card}><View style={s.cover}>{children}</View><Text style={s.count}>{count} pics</Text></View>;
}

function AlbumCards() {
  return <>
      <Card count={6}>
        <View style={[StyleSheet.absoluteFillObject, { backgroundColor: '#c9daf6' }]} />
        <Picture source={art.leather} x={64} y={-33} w={50.603} h={70.445} rotate={104} flipY />
        <View style={{ position: 'absolute', left: -15, top: 42, width: 63, height: 63, overflow: 'hidden' }}>
          <Picture source={art.cat} x={-4.91} y={0} w={67.22} h={63} />
        </View>
        <Picture source={art.heart} x={62.22} y={40.52} w={54.119} h={50.056} rotate={-8} />
        <View style={{ position: 'absolute', right: -3, bottom: 30, width: 65, height: 65, overflow: 'hidden' }}>
          <Picture source={art.dog} x={0} y={1.55} w={66.8} h={63.45} />
        </View>
        <Picture source={art.zipper} x={136.03} y={-8.9} w={34.062} h={50.797} rotate={38} flipY />
        <Labels title="宠物&儿童" subtitle="Pets & Kids" color="#c9daf6" dark />
      </Card>
      <Card count={12}>
        <Image source={art.party} contentFit="cover" style={StyleSheet.absoluteFillObject} />
        <Labels title="好友聚会" subtitle="Party with Friend" color="#1a1a1a" />
      </Card>
      <Card count={9}>
        <View style={{ position: 'absolute', left: 73.87, top: 13.08, width: 92.626, height: 111.663, borderRadius: 4, overflow: 'hidden', transform: [{ rotate: '15deg' }] }}>
          <Picture source={art.frames} x={-214.05} y={-141.74} w={319.96} h={426.81} />
        </View>
        <View style={{ position: 'absolute', left: 81.5, top: 18.83, width: 81.908, height: 83.827, transform: [{ rotate: '15deg' }] }}>
          <Image source={art.backPhoto} style={StyleSheet.absoluteFillObject} contentFit="cover" />
          <Image source={art.backOverlay} style={StyleSheet.absoluteFillObject} contentFit="cover" />
        </View>
        <View style={{ position: 'absolute', left: 12.14, top: 19.71, width: 84.632, height: 102.552, borderRadius: 4, overflow: 'hidden', transform: [{ rotate: '-8.53deg' }] }}>
          <Picture source={art.frames} x={-8.89} y={-15.21} w={301.18} h={401.78} />
        </View>
        <View style={{ position: 'absolute', left: 16, top: 25.02, width: 75.295, height: 77.102, transform: [{ rotate: '-8.53deg' }] }}>
          <Image source={art.frontPhoto} style={StyleSheet.absoluteFillObject} contentFit="cover" />
          <Image source={art.frontOverlay} style={StyleSheet.absoluteFillObject} contentFit="cover" />
        </View>
        <Labels title="宝丽来拍立得" subtitle="Polariod" color="#1a1a1a" />
      </Card>
      <Card count={6}>
        <View style={[StyleSheet.absoluteFillObject, { backgroundColor: '#b8da5a' }]} />
        <Picture source={art.lines} x={21} y={33} w={130} h={52} />
        <Picture source={art.star} x={84} y={-10} w={92} h={68} />
        <View style={{ position: 'absolute', left: 8.71, top: -20.29, width: 80.696, height: 80.696, overflow: 'hidden', transform: [{ rotate: '45deg' }] }}>
          <Picture source={art.pet} x={10.15} y={0} w={61.07} h={80.696} rotate={180} />
        </View>
        <View style={{ position: 'absolute', left: 78, top: 33, width: 121, height: 121, overflow: 'hidden' }}>
          <Picture source={art.puppy} x={28.08} y={0} w={69.05} h={121} />
        </View>
        <View style={{ position: 'absolute', left: 0, top: 54, width: 59, height: 72, overflow: 'hidden', transform: [{ scaleX: -1 }] }}>
          <Picture source={art.bubble} x={-.82} y={0} w={59.64} h={72} />
        </View>
        <Labels title="宠物&儿童" subtitle="Pets & Kids" color="#b8da5a" dark />
      </Card>
  </>;
}

export function AlbumPreview({ active = true }: { active?: boolean }) {
  const cycleWidth = (154 + 12) * 4;
  const progress = useLoopProgress(cycleWidth / 26 * 1000, active);
  return <View style={s.viewport} accessibilityLabel="相册模板预览" pointerEvents="none">
    <Animated.View testID="album-preview-strip" style={[s.row, { transform: [{ translateX: progress.interpolate({ inputRange: [0, 1], outputRange: [0, -cycleWidth] }) }] }]} accessibilityElementsHidden importantForAccessibility="no-hide-descendants">
      <AlbumCards /><AlbumCards />
    </Animated.View>
    <LinearGradient pointerEvents="none" colors={['#14141800', '#141418']} start={{ x: 0, y: 0 }} end={{ x: 1, y: 0 }} style={s.edge} />
  </View>;
}

const s = StyleSheet.create({
  viewport: { position: 'absolute', top: 112, left: 1, right: 0, height: 174, overflow: 'hidden' },
  row: { height: 174, flexDirection: 'row', paddingLeft: 5, gap: 12, alignItems: 'center' },
  card: { flexShrink: 0, width: 154, height: 162, borderRadius: 24, backgroundColor: '#ffffff1a', overflow: 'hidden', paddingBottom: 12, gap: 12 },
  cover: { flex: 1, borderRadius: 16, overflow: 'hidden' }, count: { color: '#ffffffcc', fontFamily: 'ClashLight', fontSize: 16, lineHeight: 19, marginHorizontal: 12 },
  fade: { position: 'absolute', bottom: 0, left: 0, width: 179, height: 66 },
  labels: { position: 'absolute', bottom: 0, left: 0, right: 0, height: 40, paddingLeft: 12 },
  label: { color: '#fff', fontSize: 14, lineHeight: 18, fontWeight: '500' }, english: { color: '#fff', fontSize: 14, lineHeight: 18, fontFamily: 'ClashMedium' }, dark: { color: '#000' },
  edge: { position: 'absolute', right: 0, top: 0, height: 174, width: 62 },
});
