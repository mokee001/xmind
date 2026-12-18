import { DownloadDropButton } from './DownloadDropButton';
import React, { useEffect, useMemo, useState } from 'react';
import { BackHandler, FlatList, Pressable, StyleSheet, Text, View, useWindowDimensions } from 'react-native';
import { Image } from 'expo-image';
import { LinearGradient } from 'expo-linear-gradient';
import { useSafeAreaInsets } from 'react-native-safe-area-context';
import { FixedNavigation } from '../components/FixedNavigation';
import { calendarEntries } from './calendarRecords';
import { homeArt } from './assets';
import type { Drop } from './HomeScreen';

const back = require('../../assets/home/78fbe.svg');
type Entry = Drop & { displayDays: number };
const dateLabel = (date: string) => { const d = new Date(date); return `${String(d.getMonth() + 1).padStart(2, '0')}月${String(d.getDate()).padStart(2, '0')}日`; };

export function DropCalendar({ drops, likes, onLike, onBack }: { drops: Drop[]; likes: string[]; onLike: (id: string) => void; onBack: () => void }) {
  const { width, height } = useWindowDimensions();
  const insets = useSafeAreaInsets();
  const entries = useMemo(() => calendarEntries(drops), [drops]);
  const [selectedId, setSelectedId] = useState<string | null>(null);
  const selected = entries.find(item => item.id === selectedId);
  const contentWidth = Math.min(width, 490);
  const scale = contentWidth / 393;
  const cardWidth = 155 * scale;
  const cardHeight = 219 * scale;
  const rowHeight = 200 * scale;
  const dots = useMemo(() => Array.from({ length: Math.ceil(height / 19) }, (_, row) => <View key={row} style={s.dotRow}>
    {Array.from({ length: Math.ceil(width / 19) }, (_, column) => <View key={column} style={s.dot} />)}
  </View>), [width, height]);
  useEffect(() => {
    const listener = BackHandler.addEventListener('hardwareBackPress', () => {
      if (!selectedId) return false;
      setSelectedId(null); return true;
    });
    return () => listener.remove();
  }, [selectedId]);
  const heart = (item: Entry, imageOnLeft = false) => <Pressable accessibilityRole="button" accessibilityLabel={likes.includes(item.id) ? '取消收藏' : '收藏投屏'} accessibilityState={{ selected: likes.includes(item.id) }} hitSlop={8} onPress={() => onLike(item.id)} style={[s.heart, imageOnLeft ? { left: 8 } : { right: 8 }]}>
    {likes.includes(item.id) ? <Text style={s.heartText}>♥</Text> : <Image source={homeArt.heart} style={{ width: 14.4, height: 14.4 }} />}
  </Pressable>;
  const renderItem = ({ item, index }: { item: Entry; index: number }) => {
    const imageOnLeft = index % 2 === 1;
    const markerTop = (imageOnLeft ? 100 : 45) * scale;
    return <View style={{ height: rowHeight, width: contentWidth, alignSelf: 'center' }}>
      <View pointerEvents="none" style={[s.rule, { left: contentWidth / 2 - .25, bottom: index === entries.length - 1 ? rowHeight - markerTop : 0 }]} />
      <View pointerEvents="none" style={[s.marker, { left: contentWidth / 2 - 2.5, top: markerTop - 2.5 }]} />
      <View style={[s.card, { width: cardWidth, height: cardHeight, borderRadius: 24 * scale }, imageOnLeft ? { left: 23 * scale } : { right: 19 * scale }]}>
        <Pressable accessibilityRole="button" accessibilityLabel={`${dateLabel(item.date)} ${item.title || '我的投屏'}，查看大图`} onPress={() => setSelectedId(item.id)} style={StyleSheet.absoluteFillObject}>
          <Image source={item.image} contentFit="cover" transition={0} style={StyleSheet.absoluteFillObject} />
        </Pressable>
        {heart(item, imageOnLeft)}
      </View>
      <View style={[s.description, { top: markerTop - 15 * scale, width: 147 * scale }, imageOnLeft ? { right: 19 * scale, alignItems: 'flex-start' } : { left: 23 * scale, alignItems: 'flex-end' }]}>
        <View style={s.datePill}><Text numberOfLines={2} style={[s.date, { fontSize: 14 * scale, lineHeight: 18 * scale }]}>{dateLabel(item.date)} {item.title || '我的投屏'}</Text></View>
        <Text style={[s.days, { fontSize: 14 * scale }]}>投屏天数 · {item.displayDays}天</Text>
      </View>
    </View>;
  };
  return <View style={s.root}>
    <View pointerEvents="none" style={StyleSheet.absoluteFillObject}>{dots}</View>
    <FlatList data={entries} keyExtractor={item => item.id} renderItem={renderItem} showsVerticalScrollIndicator={false}
      accessibilityElementsHidden={!!selected} importantForAccessibility={selected ? 'no-hide-descendants' : 'auto'} scrollEnabled={!selected}
      contentInsetAdjustmentBehavior="never" automaticallyAdjustContentInsets={false}
      contentContainerStyle={{ paddingTop: insets.top + 100, paddingBottom: insets.bottom + 70, flexGrow: 1 }}
      ListEmptyComponent={<View style={s.empty}><Text style={s.emptyTitle}>还没有投屏记录</Text><Text style={s.emptyCopy}>成功投到屏幕的画面会保存在这里</Text></View>} />
    <LinearGradient pointerEvents="none" colors={['#0000', '#000']} style={[s.fade, { height: insets.bottom + 48 }]} />
    {selected && <View accessibilityViewIsModal style={[StyleSheet.absoluteFillObject, s.expanded]}>
      <Pressable accessibilityRole="button" accessibilityLabel="收起投屏大图" onPress={() => setSelectedId(null)} style={StyleSheet.absoluteFillObject} />
      <Image pointerEvents="none" testID="calendar-expanded-image" source={selected.image} contentFit="contain" style={{ position: 'absolute', top: insets.top + 64, left: 16, width: width - 32, height: Math.max(0, height - insets.top - insets.bottom - 160) }} />
      <Pressable accessibilityRole="button" accessibilityState={{ selected: likes.includes(selected.id) }} onPress={() => onLike(selected.id)} style={[s.like, { bottom: insets.bottom + 24 }]}><Text style={s.likeText}>{likes.includes(selected.id) ? '♥ 已收藏 · 点击取消' : '♡ 收藏这张投屏'}</Text></Pressable>
    </View>}
    <FixedNavigation top={insets.top} height={64}>
      <View style={s.header}>{selected && <View style={{ position: 'absolute', right: 16 }}><DownloadDropButton source={selected.image} /></View>}<Text style={s.title}>{selected ? dateLabel(selected.date) : '我的EchO日历'}</Text>
        <Pressable accessibilityRole="button" accessibilityLabel={selected ? '收起大图' : '返回主页'} hitSlop={10} onPress={() => selected ? setSelectedId(null) : onBack()} style={s.back}><Image source={back} style={{ width: 24, height: 24 }} /></Pressable>
      </View>
    </FixedNavigation>
  </View>;
}
const s = StyleSheet.create({
  root: { flex: 1, backgroundColor: '#000', overflow: 'hidden' },
  dotRow: { flexDirection: 'row', height: 19, gap: 16 }, dot: { width: 3, height: 3, borderRadius: 2, backgroundColor: '#ffffff12' },
  rule: { position: 'absolute', top: 0, width: .5, backgroundColor: '#ffffff40' }, marker: { position: 'absolute', width: 5, height: 5, borderRadius: 3, backgroundColor: '#fff' },
  card: { position: 'absolute', top: 0, backgroundColor: '#141418', overflow: 'hidden' },
  description: { position: 'absolute', gap: 10 }, datePill: { borderWidth: .5, borderColor: '#fff', borderRadius: 100, paddingHorizontal: 8, paddingVertical: 6, maxWidth: '100%' },
  date: { color: '#fff', fontFamily: 'ClashMedium', textAlign: 'center' }, days: { color: '#fff', fontFamily: 'ClashMedium' },
  heart: { position: 'absolute', bottom: 8, width: 24, height: 24, backgroundColor: '#2e2e2e', borderRadius: 24, alignItems: 'center', justifyContent: 'center' }, heartText: { color: '#fff', fontSize: 18 },
  header: { height: 44, alignItems: 'center', justifyContent: 'center' }, title: { color: '#fff', fontSize: 16, lineHeight: 24, fontWeight: '600' }, back: { position: 'absolute', left: 16, top: 0, height: 44, width: 44, justifyContent: 'center' },
  fade: { position: 'absolute', left: 0, right: 0, bottom: 0 }, expanded: { backgroundColor: '#000f' },
  like: { position: 'absolute', left: 24, right: 24, backgroundColor: '#fff', borderRadius: 40, minHeight: 52, alignItems: 'center', justifyContent: 'center' }, likeText: { color: '#000', fontSize: 15 },
  empty: { flex: 1, alignItems: 'center', justifyContent: 'center', gap: 10 }, emptyTitle: { color: '#fff', fontSize: 18 }, emptyCopy: { color: '#ffffff8f', fontSize: 13 },
});
