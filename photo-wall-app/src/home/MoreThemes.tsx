import { BrandLoading } from '../components/BrandLoading';
import React, { useState } from 'react';
import { Pressable, ScrollView, StyleSheet, Text, View } from 'react-native';
import { Image } from 'expo-image';
import { LinearGradient } from 'expo-linear-gradient';
import type { DailyTemplateId } from '../display/dailyTemplate';
import { homeArt } from './assets';

const art = {
  leather: require('../../assets/themes/cd4be.png'), cat: require('../../assets/themes/6c8aa.png'),
  heart: require('../../assets/themes/93f23.png'), catTwo: require('../../assets/themes/d2f47.png'), zipper: require('../../assets/themes/7b601.png'),
  party: require('../../assets/themes/c7d24.png'), lines: require('../../assets/themes/06d96.png'), star: require('../../assets/themes/67dc0.png'),
  dog: require('../../assets/themes/462cf.png'), dogTwo: require('../../assets/themes/7239c.png'), bubble: require('../../assets/themes/2c15a.png'),
  paper: require('../../assets/themes/f6468.png'), portrait: require('../../assets/themes/1e04f.png'), portraitTwo: require('../../assets/themes/9b4d8.png'),
  sixSeven: require('../../assets/themes/six-seven.png'),
  portraits: require('../../assets/onboarding/2c540.png'),
  check: require('../../assets/preferences/selected.svg'),
  stickerYellow: require('../../assets/themes/sticker-yellow.png'),
  stickerBlue: require('../../assets/themes/sticker-blue.png'),
  top: require('../../assets/themes/998bd.svg'),
};
export type DropTheme = DailyTemplateId | 'polaroid' | 'dogs';
type ThemeId = DropTheme | 'cats' | 'party' | 'christmas';
type Theme = { id: ThemeId; title: string; english: string; category: string; count: number; background: string; darkText?: boolean };
export const dailyThemes = {
  colorwalk_model_1: { title: '色彩漫步', english: 'ColorWalk', category: 'color', count: 10, background: '#f6f6c9', darkText: true },
  cool_model_1: { title: '6767', english: 'six-seven', category: 'abstract', count: 10, background: '#cbff15', darkText: true },
  colorwalk_model_2: { title: '颜色验证码', english: 'Color CAPTCHA', category: 'color', count: 10, background: '#b9d8ff', darkText: true },
  sticker_model_1: { title: '镭射贴纸', english: 'Holo Stickers', category: 'abstract', count: 5, background: '#dcd4ff', darkText: true },
} satisfies Record<DailyTemplateId, Omit<Theme, 'id'>>;
const themes: Theme[] = [
  ...(Object.keys(dailyThemes) as DailyTemplateId[]).map(id => ({ id, ...dailyThemes[id] })),
  { id: 'cats', title: '宠物&儿童', english: 'Pets & Kids', category: 'pets', count: 5, background: '#c9daf6', darkText: true },
  { id: 'polaroid', title: '宝丽来拍立得', english: 'Polariod', category: 'polaroid', count: 8, background: '#1a1a1a' },
  { id: 'party', title: '好友聚会', english: 'Party with Friend', category: 'party', count: 12, background: '#1a1a1a' },
  { id: 'dogs', title: '宠物&儿童', english: 'Pets & Kids', category: 'pets', count: 5, background: '#b8da5a', darkText: true },
  { id: 'christmas', title: '圣诞限定', english: 'Christmas', category: 'christmas', count: 36, background: '#000000' },
];
const categories = [
  ['all', '全部 All'], ['color', '颜色 Color'], ['abstract', '抽象 Abstract'], ['christmas', '圣诞 Christmas'],
  ['pets', '宠物 Pets'], ['party', '聚会 Party'], ['polaroid', '拍立得 Polaroid'],
];
const colorBlocks = [
  ['#f9c8b8', 0, 47.82, 48, 90], ['#f97494', -1, -0.18, 120, 48],
  ['#c0a1e7', 118.42, 0, 64.271, 218.158], ['#d8edb6', 47, 77.4, 96.406, 121.3],
  ['#f3d760', 47, 28.97, 48.429, 48.429], ['#9ec1f1', 95.43, 28.97, 47.977, 48.429],
] as const;
function Picture({ source, x, y, w, h, rotate = '0deg', flip = false }: { source: number; x: number; y: number; w: number; h: number; rotate?: string; flip?: boolean }) {
  return <Image source={source} contentFit="fill" style={{ position: 'absolute', left: x, top: y, width: w, height: h, transform: [{ rotate: rotate as `${number}deg` }, { scaleY: flip ? -1 : 1 }] }} />;
}
function Polaroid({ back = false }: { back?: boolean }) {
  const w = back ? 92.626 : 84.632, h = back ? 111.663 : 102.552;
  return <View style={{ position: 'absolute', left: back ? 73.872 : 12.136, top: back ? 13.085 : 19.708, width: w, height: h, transform: [{ rotate: back ? '15deg' : '-8.53deg' }] }}>
    <View style={{ width: w, height: h, borderRadius: 4, overflow: 'hidden' }}><Picture source={art.paper} x={w * (back ? -2.3109 : -0.105)} y={h * (back ? -1.2693 : -0.1483)} w={w * (back ? 3.4542 : 3.5587)} h={h * (back ? 3.8223 : 3.9178)} /></View>
    <Image source={back ? art.portrait : art.portraitTwo} contentFit="cover" style={{ position: 'absolute', top: 5, left: 5, width: back ? 81.908 : 75.295, height: back ? 83.827 : 77.102 }} />
  </View>;
}
function ColorCaptchaCover() {
  // Reuse the bundled three-by-three portrait sheet, cropping off its printed labels.
  return <>
    <LinearGradient colors={['#588ef4', '#b9d8ff']} style={StyleSheet.absoluteFillObject} />
    <Picture source={art.star} x={-10} y={27} w={51} h={38} />
    <Picture source={art.star} x={135} y={8} w={45} h={33} />
    <View style={s.captcha}>
      {Array.from({ length: 9 }, (_, index) => (
        <View key={index} style={s.tile}>
          <Picture source={art.portraits} x={-20 - (index % 3) * 37} y={-28 - Math.floor(index / 3) * 52} w={138} h={204} />
          {(index === 0 || index === 5 || index === 7) && <Image accessible={false} source={art.check} style={s.check} />}
        </View>
      ))}
    </View>
  </>;
}
function StickerCover() {
  return <>
    <LinearGradient colors={['#79ceff', '#ecd2ff', '#fbf7c5', '#b6f6fa', '#c7afff']}
      start={{ x: 0, y: 0 }} end={{ x: 1, y: 0.5 }} style={StyleSheet.absoluteFillObject} />
    <Picture source={art.stickerYellow} x={-32} y={-1} w={163} h={115} rotate="-9deg" />
    <Picture source={art.stickerBlue} x={83} y={7} w={105} h={103} rotate="9deg" />
    <Picture source={art.star} x={69} y={-4} w={47} h={35} />
    <Picture source={art.star} x={-7} y={48} w={39} h={29} />
  </>;
}
function Cover({ id }: { id: ThemeId }) {
  if (id === 'colorwalk_model_2') return <ColorCaptchaCover />;
  if (id === 'sticker_model_1') return <StickerCover />;
  if (id === 'colorwalk_model_1') return <>{colorBlocks.map(([backgroundColor, left, top, width, height]) =>
    <View key={backgroundColor} style={{ position: 'absolute', backgroundColor, left, top, width, height }} />)}</>;
  // The exported artwork includes the fade. Clip the embedded labels and typeset at screen resolution.
  if (id === 'cool_model_1') return <View style={{ height: 98, overflow: 'hidden' }}>
    <Image source={art.sixSeven} accessible={false} contentFit="fill" style={{ width: 179, height: 138 }} />
  </View>;
  return <>
    {id === 'cats' && <><Picture source={art.leather} x={63.995} y={-33.1515} w={50.603} h={70.445} rotate="104deg" flip /><View style={{ position: 'absolute', left: -15, top: 42, width: 63, height: 63, overflow: 'hidden' }}><Picture source={art.cat} x={-4.908} y={0} w={67.221} h={63} /></View><Picture source={art.heart} x={62.22} y={40.5225} w={54.119} h={50.056} rotate="-8deg" /><View style={{ position: 'absolute', left: 117, top: 43, width: 65, height: 65, overflow: 'hidden' }}><Picture source={art.catTwo} x={0} y={1.5535} w={66.807} h={63.4465} /></View><Picture source={art.zipper} x={136.027} y={-8.899} w={34.062} h={50.797} rotate="38deg" flip /></>}
    {id === 'polaroid' && <><Polaroid back /><Polaroid /></>}
    {id === 'party' && <Image source={art.party} contentFit="cover" style={StyleSheet.absoluteFillObject} />}
    {id === 'christmas' && <><Picture source={homeArt.theme} x={-108} y={-36} w={326} h={183} /><Picture source={homeArt.tree} x={55.895} y={64.415} w={24.914} h={32.218} rotate="-125.78deg" /><Picture source={homeArt.snowman} x={17} y={61} w={20} h={32} /><Picture source={homeArt.cookie} x={127.422} y={60.8625} w={29.056} h={31.075} rotate="-26.62deg" /><Picture source={homeArt.bells} x={95} y={-7} w={41} h={42} /></>}
    {id === 'dogs' && <><Picture source={art.lines} x={21} y={33} w={130} h={52} /><Picture source={art.star} x={109} y={-10} w={92} h={68} /><View style={{ position: 'absolute', left: 8.713, top: -20.287, width: 80.696, height: 80.696, overflow: 'hidden', transform: [{ rotate: '45deg' }] }}><Image source={art.dog} contentFit="fill" style={{ position: 'absolute', left: 10.15, top: 0, width: 61.07, height: 80.712, transform: [{ scaleX: -1 }, { scaleY: -1 }] }} /></View><Picture source={art.dogTwo} x={106.084} y={33} w={69.055} h={121} /><Picture source={art.bubble} x={0} y={54} w={59} h={72} rotate="180deg" flip /></>}
  </>;
}
export function MoreThemes({ preview = false, onDrop, busy = false, loading = busy, activeTheme, progressLabel = '', bottomInset = 0 }: { bottomInset?: number; preview?: boolean; onDrop: (id: DropTheme) => void; busy?: boolean; loading?: boolean; activeTheme?: DropTheme; progressLabel?: string }) {
  const [category, setCategory] = useState('all');
  const [width, setWidth] = useState(393);
  const cardWidth = (width - 35) / 2;
  const scale = cardWidth / 179;
  const visible = themes.filter(t => category === 'all' || t.category === category);
  const rows = Array.from({ length: Math.ceil(visible.length / 2) }, (_, i) => visible.slice(i * 2, i * 2 + 2));
  return <View onLayout={e => setWidth(e.nativeEvent.layout.width)} style={[s.root, { paddingBottom: 70 + bottomInset }]}>
    <View style={s.heading}><Text style={s.title}>更多适合你的照片主题</Text><Text style={s.subtitle}>More Themes</Text></View>
    <ScrollView horizontal style={{ flexGrow: 0 }} showsHorizontalScrollIndicator={false} contentContainerStyle={s.tabs}>{categories.map(([id, label]) => <Pressable key={id} accessibilityRole="button" accessibilityState={{ selected: category === id }} onPress={() => setCategory(id)} style={[s.tab, category !== id && { opacity: id === 'all' ? 0.7 : 0.6 }]}><Text style={s.tabText}>{label}</Text></Pressable>)}</ScrollView>
    <View style={s.grid}>{rows.map(row => <View key={row[0].id} style={s.gridRow}>
      {row.map(({ id, title, english, background, count, darkText }) => {
        const available = id !== 'cats' && id !== 'party' && id !== 'christmas';
        const pending = loading && activeTheme === id;
        return <View key={id} style={{ width: cardWidth, height: 188 * scale }}>
          <View style={{ width: 179, height: 188, transformOrigin: 'top left', transform: [{ scale }] }}>
            <View style={s.card}>
              <View style={[s.cover, { backgroundColor: background }]}>
                <Cover id={id} />
                {id !== 'cool_model_1' && <LinearGradient colors={[`${background}00`, background]} locations={[0, 0.5]} style={s.fade} />}
                <View style={s.caption}>
                  <Text style={[s.cardTitle, darkText && s.dark]}>{title}</Text>
                  <Text style={[s.cardEnglish, darkText && s.dark]}>{english}</Text>
                </View>
              </View>
              <View style={s.footer}>
                {!pending && <Text style={s.count}>{count} pics</Text>}
                <Pressable accessibilityRole="button" accessibilityLabel={`使用${title}主题`}
                  accessibilityState={{ disabled: busy || !available, busy: pending }}
                  disabled={busy || !available} onPress={() => { if (available) onDrop(id); }} hitSlop={8}
                  style={[s.drop, !available && s.unavailable, pending && s.pending, busy && !pending && { opacity: 0.5 }]}>
                  {pending && <BrandLoading size="small" color="#000" />}
                  {(!pending || progressLabel) ? <Text numberOfLines={1} style={[s.dropText, !available && { fontSize: 13 }, pending && { fontSize: 11 }]}>
                    {pending ? progressLabel : available ? 'Drop' : '即将上线'}
                  </Text> : null}
                </Pressable>
              </View>
            </View>
            {id === 'cats' && <Image pointerEvents="none" source={art.top} contentFit="contain" style={{ position: 'absolute', left: -2, top: -7, width: 77.562, height: 49.64 }} />}
          </View>
        </View>;
      })}
    </View>)}</View>
  </View>;
}
const s = StyleSheet.create({
  captcha: { position: 'absolute', left: 38, top: 2, width: 103, padding: 4, gap: 1, flexDirection: 'row', flexWrap: 'wrap', backgroundColor: '#fff', borderRadius: 5, transform: [{ rotate: '-7deg' }] },
  tile: { width: 31, height: 31, overflow: 'hidden', backgroundColor: '#5586dd' },
  check: { position: 'absolute', top: 1, left: 1, width: 11, height: 11 },
  root: { backgroundColor: '#141418', borderTopLeftRadius: 32, borderTopRightRadius: 32, marginTop: 16, paddingBottom: 70, minHeight: 653, flexGrow: 1 },
  heading: { paddingTop: 24, paddingHorizontal: 25, marginBottom: 15 }, title: { color: '#fff', fontSize: 14, lineHeight: 17, fontWeight: '600' }, subtitle: { color: '#fff', fontFamily: 'ClashMedium', fontSize: 16, lineHeight: 20 },
  tabs: { paddingHorizontal: 12, gap: 8, paddingBottom: 20 }, tab: { backgroundColor: '#fff', borderRadius: 999, paddingHorizontal: 14, paddingTop: 8, paddingBottom: 6, height: 29 }, tabText: { fontFamily: 'ClashMedium', fontSize: 12, lineHeight: 15, color: '#131313' },
  grid: { paddingHorizontal: 12, gap: 12 }, gridRow: { flexDirection: 'row', gap: 11 }, card: { width: 179, height: 188, backgroundColor: '#ffffff1a', borderRadius: 24, overflow: 'hidden' }, cover: { width: 179, height: 138, borderRadius: 16, overflow: 'hidden' }, fade: { position: 'absolute', left: 0, bottom: 0, width: 179, height: 66 }, caption: { position: 'absolute', bottom: 0, left: 12 }, cardTitle: { color: '#fff', fontWeight: '700', fontSize: 14, lineHeight: 20 }, cardEnglish: { color: '#fff', fontFamily: 'ClashSemibold', fontSize: 14, lineHeight: 20 }, dark: { color: '#000' },
  footer: { flexDirection: 'row', marginHorizontal: 12, marginTop: 12, alignItems: 'center', justifyContent: 'space-between' }, count: { fontFamily: 'ClashLight', fontSize: 16, color: '#ffffffcc' }, drop: { minWidth: 58, paddingHorizontal: 10, height: 26, borderRadius: 999, backgroundColor: '#fff', alignItems: 'center', justifyContent: 'center' }, dropText: { fontFamily: 'ClashSemibold', fontSize: 16, lineHeight: 20, color: '#000' },
  unavailable: { backgroundColor: '#88888b', opacity: 0.6 }, pending: { width: '100%', flexDirection: 'row', gap: 5 },
});
