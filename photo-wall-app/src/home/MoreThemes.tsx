import { BrandLoading } from '../components/BrandLoading';
import React, { useState } from 'react';
import { Pressable, ScrollView, StyleSheet, Text, View } from 'react-native';
import { Image } from 'expo-image';
import { LinearGradient } from 'expo-linear-gradient';
import { goThemeNames, type DailyTemplateId } from '../display/dailyTemplateModes';
import { homeArt } from './assets';

const art = {
  leather: require('../../assets/themes/cd4be.png'), cat: require('../../assets/themes/6c8aa.png'),
  heart: require('../../assets/themes/93f23.png'), catTwo: require('../../assets/themes/d2f47.png'), zipper: require('../../assets/themes/7b601.png'),
  party: require('../../assets/themes/c7d24.png'), lines: require('../../assets/themes/06d96.png'), star: require('../../assets/themes/67dc0.png'),
  dog: require('../../assets/themes/462cf.png'), dogTwo: require('../../assets/themes/7239c.png'), bubble: require('../../assets/themes/2c15a.png'),
  paper: require('../../assets/themes/f6468.png'), portrait: require('../../assets/themes/1e04f.png'), portraitTwo: require('../../assets/themes/9b4d8.png'),
  sixSeven: require('../../assets/themes/six-seven.png'),
  portraits: require('../../assets/onboarding/2c540.png'),
  pets: require('../../assets/onboarding/c41e3.png'),
  check: require('../../assets/preferences/selected.svg'),
  stickerYellow: require('../../assets/themes/sticker-yellow.png'),
  stickerBlue: require('../../assets/themes/sticker-blue.png'),
  go: require('../../assets/themes/go/sticker_go.png'),
  goStars: require('../../assets/themes/go/sticker_star1.png'),
  goRedStar: require('../../assets/themes/go/sticker_star2.png'),
  goPinkStar: require('../../assets/themes/go/sticker_star3.png'),
  goTagline: require('../../assets/themes/go/mind-in-motion.png'),
  travel: require('../../assets/themes/daily/travel-lisbon.jpg'),
  almanac: require('../../assets/themes/daily/almanac.svg'),
  dailyPaper: require('../../assets/themes/daily/paper.png'),
  frame: require('../../assets/themes/daily/frame.png'),
  bear: require('../../assets/themes/daily/bear.png'),
  bow: require('../../assets/themes/daily/bow.png'),
  cake: require('../../assets/themes/daily/cake.png'),
  cloud: require('../../assets/themes/daily/cloud.png'),
  top: require('../../assets/themes/998bd.svg'),
};
export type DropTheme = DailyTemplateId | 'polaroid' | 'dogs';
type ThemeId = DropTheme | 'cats' | 'party';
type Theme = { id: ThemeId; title: string; english?: string; category: string; count: number; background: string; darkText?: boolean };
export const dailyThemes = {
  colorwalk_model_1: { title: '色彩漫步', english: 'ColorWalk', category: 'color', count: 10, background: '#f6f6c9', darkText: true },
  cool_model_1: { title: '6767', english: 'six-seven', category: 'abstract', count: 10, background: '#cbff15', darkText: true },
  colorwalk_model_2: { title: '颜色验证码', english: 'Color CAPTCHA', category: 'color', count: 10, background: '#b9d8ff', darkText: true },
  sticker_model_1: { title: '镭射贴纸', english: 'Holo Stickers', category: 'abstract', count: 5, background: '#dcd4ff', darkText: true },
  go_model_1: { ...goThemeNames, category: 'abstract', count: 1, background: '#ffffff', darkText: true },
  petshare_model_1: { title: '宠物盯', english: 'Pet Stare', category: 'pets', count: 9, background: '#f2ef8b', darkText: true },
  christmas_model_1: { title: '圣诞限定', english: 'Christmas', category: 'christmas', count: 9, background: '#000000' },
  traveljournal_model_1: { title: '旅行日记', english: 'Travel Diary', category: 'daily', count: 10, background: '#1b2633' },
  calendar_model_1: { title: '那年今日老黄历', english: 'On This Day', category: 'daily', count: 6, background: '#fff6e4', darkText: true },
  dailylife_model_1: { title: '我的日常', english: 'Daily life', category: 'daily', count: 4, background: '#e2ebff', darkText: true },
} satisfies Record<DailyTemplateId, Omit<Theme, 'id'>>;
const themes: Theme[] = [
  ...(Object.keys(dailyThemes) as DailyTemplateId[]).map(id => ({ id, ...dailyThemes[id] })),
  { id: 'cats', title: '宠物&儿童', english: 'Pets & Kids', category: 'pets', count: 5, background: '#c9daf6', darkText: true },
  { id: 'polaroid', title: '宝丽来拍立得', english: 'Polariod', category: 'polaroid', count: 8, background: '#1a1a1a' },
  { id: 'party', title: '好友聚会', english: 'Party with Friend', category: 'party', count: 12, background: '#1a1a1a' },
  { id: 'dogs', title: '宠物&儿童', english: 'Pets & Kids', category: 'pets', count: 5, background: '#b8da5a', darkText: true },
];
const categories = [
  ['all', '全部 All'], ['daily', '日常 Daily'], ['color', '颜色 Color'], ['abstract', '抽象 Abstract'], ['christmas', '圣诞 Christmas'],
  ['pets', '宠物&儿童 Pets & Kids'], ['party', '聚会 Party'], ['polaroid', '拍立得 Polaroid'],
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
// The card uses bundled sample photos only. Each crop is [left, top, width, height]
// inside an oval, in points before the horizontal mask transform.
const petPortraits = [
  { source: art.cat, bg: '#f3988d', crop: [-10, 0, 41, 31] },
  { source: art.pets, bg: '#ffbb68', crop: [-20, -17, 117, 153] },
  { source: art.dogTwo, bg: '#9abcdc', crop: [-3, -1, 38, 59] },
  { source: art.pets, bg: '#bfbbff', crop: [-74, -25, 110, 145] },
  { source: art.pets, bg: '#ffb996', crop: [-44, -50, 114, 150] },
  { source: art.catTwo, bg: '#86ceba', crop: [-7, -2, 40, 31] },
  { source: art.pets, bg: '#99d2ec', crop: [-87, -3, 126, 166] },
  { source: art.dog, bg: '#efa5cc', crop: [-11, 2, 40, 46], upsideDown: true },
  { source: art.pets, bg: '#e5b4ed', crop: [-6, -83, 83, 109] },
] as const;
function PetStareCover() {
  return <View pointerEvents="none" accessibilityElementsHidden importantForAccessibility="no-hide-descendants" style={StyleSheet.absoluteFillObject}>
    {petPortraits.map((portrait, i) => {
      const column = i % 3;
      const [x, y, w, h] = portrait.crop;
      return <View key={i} style={[s.petOval, {
        left: 8 + column * 67.5, top: (column === 1 ? -1 : 7) + Math.floor(i / 3) * 31,
        backgroundColor: portrait.bg, transform: [{ rotate: column === 1 ? '0deg' : column === 0 ? '-13deg' : '13deg' }, { scaleX: 0.81 }],
      }]}>
        <Picture source={portrait.source} x={x} y={y} w={w} h={h} rotate={'upsideDown' in portrait ? '180deg' : '0deg'} />
      </View>;
    })}
    {[0, 1, 2, 3, 4, 5].map(i => <View key={i} style={[s.petMotif, { left: 35.5 + (i % 2) * 67.5, top: 6 + Math.floor(i / 2) * 31 }]}>
      <Text allowFontScaling={false} style={s.petTitle}>{'Collection\nof Furry Friends'}</Text>
      <Text allowFontScaling={false} style={s.petBadge}>{'PET\nCLUB'}</Text>
    </View>)}
  </View>;
}
function AlmanacCover() {
  return <View accessible={false} accessibilityElementsHidden importantForAccessibility="no-hide-descendants" style={StyleSheet.absoluteFillObject}>
    <Image accessible={false} source={art.almanac} contentFit="fill" style={StyleSheet.absoluteFillObject} />
    <Text allowFontScaling={false} style={s.almanacDay}>{new Date().getDate()}</Text>
    <Text allowFontScaling={false} style={[s.stamp, { left: 24 }]}>宜</Text>
    <Text allowFontScaling={false} style={[s.stamp, { right: 24 }]}>忌</Text>
  </View>;
}
function DailyLifeCover() {
  // Only the package's transparent decorations and paper are bundled, never its photo samples.
  return <>
    <Image accessible={false} source={art.dailyPaper} contentFit="cover" style={StyleSheet.absoluteFillObject} />
    <Picture source={art.cloud} x={-7} y={5} w={66} h={26} />
    <View style={s.dailyPrint} />
    <Picture source={art.frame} x={41} y={-6} w={91} h={103} />
    <Picture source={art.bear} x={50} y={6} w={70} h={70} rotate="12deg" />
    <Picture source={art.cake} x={5} y={26} w={38} h={67} rotate="-12deg" />
    <Picture source={art.bow} x={111} y={6} w={62} h={62} rotate="13deg" />
  </>;
}
function GoCover() {
  return <View accessibilityElementsHidden importantForAccessibility="no-hide-descendants" style={StyleSheet.absoluteFillObject}>
    <Picture source={art.go} x={3} y={4} w={159} h={137.27} />
    <Picture source={art.goPinkStar} x={9} y={48} w={42} h={49.74} rotate="33.79deg" />
    <Picture source={art.goRedStar} x={124} y={66} w={45} h={45} rotate="15.37deg" />
    <Picture source={art.goStars} x={75} y={8} w={104} h={74.55} />
    <Picture source={art.goTagline} x={54} y={94} w={69} h={6.47} />
  </View>;
}
function Cover({ id }: { id: ThemeId }) {
  if (id === 'go_model_1') return <GoCover />;
  if (id === 'traveljournal_model_1') return <>
    <Image accessible={false} source={art.travel} contentFit="cover" style={StyleSheet.absoluteFillObject} />
    <LinearGradient colors={['#00000000', '#000000a6']} style={s.fade} />
  </>;
  if (id === 'calendar_model_1') return <AlmanacCover />;
  if (id === 'dailylife_model_1') return <DailyLifeCover />;
  if (id === 'petshare_model_1') return <PetStareCover />;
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
    {id === 'christmas_model_1' && <><Picture source={homeArt.theme} x={-108} y={-36} w={326} h={183} /><Picture source={homeArt.tree} x={55.895} y={64.415} w={24.914} h={32.218} rotate="-125.78deg" /><Picture source={homeArt.snowman} x={17} y={61} w={20} h={32} /><Picture source={homeArt.cookie} x={127.422} y={60.8625} w={29.056} h={31.075} rotate="-26.62deg" /><Picture source={homeArt.bells} x={95} y={-7} w={41} h={42} /></>}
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
        const available = id !== 'cats' && id !== 'party';
        const pending = loading && activeTheme === id;
        return <View key={id} style={{ width: cardWidth, height: 188 * scale }}>
          <View style={{ width: 179, height: 188, transformOrigin: 'top left', transform: [{ scale }] }}>
            <View style={s.card}>
              <View style={[s.cover, { backgroundColor: background }]}>
                <Cover id={id} />
                {id !== 'cool_model_1' && id !== 'traveljournal_model_1' && id !== 'go_model_1' && <LinearGradient colors={[`${background}00`, background]} locations={[0, 0.5]} style={s.fade} />}
                <View style={s.caption}>
                  <Text style={[english ? s.cardTitle : s.cardEnglish, darkText && s.dark]}>{title}</Text>
                  {english && <Text style={[s.cardEnglish, darkText && s.dark]}>{english}</Text>}
                </View>
              </View>
              <View style={s.footer}>
                {!pending && <Text style={s.count}>{count === 1 ? '1 pic' : `${count} pics`}</Text>}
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
  almanacDay: { position: 'absolute', top: 15, width: '100%', textAlign: 'center', color: '#eb4346', fontFamily: 'Georgia', fontWeight: 'bold', fontSize: 56, lineHeight: 65 },
  stamp: { position: 'absolute', top: 40, width: 19, height: 19, lineHeight: 19, textAlign: 'center', fontWeight: '700', fontSize: 12, color: '#fff6e4', backgroundColor: '#eb4346', borderRadius: 10, overflow: 'hidden' },
  dailyPrint: { position: 'absolute', left: 55, top: 11, width: 64, height: 59, backgroundColor: '#9dbbfa', transform: [{ rotate: '12deg' }] },
  petOval: { position: 'absolute', width: 28, height: 28, borderRadius: 14, borderWidth: 1.3, borderColor: '#211916', overflow: 'hidden' },
  petMotif: { position: 'absolute', width: 40, alignItems: 'center' },
  petTitle: { color: '#211916', textAlign: 'center', fontFamily: 'ClashSemibold', fontSize: 5, lineHeight: 5, letterSpacing: -0.15 },
  petBadge: { color: '#211916', textAlign: 'center', marginTop: 1.5, fontFamily: 'ClashSemibold', fontSize: 2.8, lineHeight: 3, borderWidth: 0.5, borderColor: '#211916', borderRadius: 5, width: 12, paddingVertical: 0.5 },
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
