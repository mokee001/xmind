import React, { useState } from 'react';
import { FlatList, Pressable, ScrollView, StyleSheet, Text, View } from 'react-native';
import { BrandLoading } from '../components/BrandLoading';
import type { Edit, Groups, Member, Person, Relation } from '../display/momentGroups';
import { PreferenceCover } from './PreferenceCover';

export function relationship(p: Person) {
  if (p.confirmed) return { family: '家人', friend: '朋友', none: '不标注关系' }[p.confirmed];
  return p.suggestion === 'family' ? '可能是家人' : p.suggestion === 'friend' ? '可能是朋友' : '';
}
function Portrait({ m, token, size = 54 }: { m: Member; token: string; size?: number }) {
  return <View style={{ width: size, height: size, borderRadius: size/2, overflow: 'hidden', backgroundColor: '#29292d' }}>
    <PreferenceCover key={m.face} uri={m.avatar} token={token} member={m} />
  </View>;
}
type Props = {
  groups: Groups; token: string; start: string; busy: boolean; error: string;
  close: () => void; change: (edit: Edit) => Promise<Groups | undefined>;
};
export function PersonEditor({ groups, token, start, busy, error, close, change }: Props) {
  const [who, setWho] = useState(start);
  const [merge, setMerge] = useState(false);
  const [others, setOthers] = useState<string[]>([]);
  const [face, setFace] = useState('');
  const person = groups.people.find(p => p.id === who);
  const m = person?.members.find(m => m.face === face);
  const rank = new Map(person?.similar.map((id, i) => [id, i]));
  const choices = merge && person ? groups.people.filter(p => p.id !== person.id
    && !p.members.some(a => person.members.some(b => a.key === b.key)))
    .sort((a,b) => (rank.get(a.id) ?? 99) - (rank.get(b.id) ?? 99)) : groups.people;
  const occupied = new Set(choices.filter(p => others.includes(p.id)).flatMap(p => p.members.map(m => m.key)));
  const toggle = (id: string) => setOthers(values => values.includes(id) ? values.filter(v => v !== id) : [...values,id]);
  const back = () => {
    if (merge) { setMerge(false); setOthers([]); }
    else if (m) setFace('');
    else if (person) setWho('');
    else close();
  };
  const apply = async (edit: Edit) => {
    const next = await change(edit);
    if (next) { setMerge(false); setOthers([]); setFace(''); if (!next.people.some(p => p.id === who)) setWho(''); }
  };
  const action = (label: string, onPress: () => void, active = false) =>
    <Pressable key={label} disabled={busy} accessibilityRole="button" onPress={onPress} style={[s.pill, active && s.active]}>
      <Text style={[s.text, active && { color: '#000' }]}>{label}</Text>
    </Pressable>;
  return <View style={{ flex: 1 }}>
    <View style={s.nav}>
      <Pressable disabled={busy} accessibilityRole="button" onPress={back} style={s.back}><Text style={s.text}>‹ 返回</Text></Pressable>
      <Text accessibilityRole="header" numberOfLines={1} style={s.heading}>{merge ? '选择同一个人' : m ? '更正人物' : person?.label || '管理人物'}</Text>
    </View>
    {!!error && <Text style={s.note}>{error}</Text>}
    {!person || merge ? <>
      {merge && person && <View style={{ alignItems: 'center' }}><Portrait m={person.members[0]} token={token} size={68} /></View>}
      <Text style={s.note}>{merge ? '选择和上方头像相同的人，可多选。合照里的不同人不能合并。' : '只有一张照片的人也会出现在这里。选择人物可合并照片或更正关系。'}</Text>
      <FlatList key={merge ? "merge" : "people"} data={choices} keyExtractor={p => p.id} initialNumToRender={8} windowSize={4}
        ListEmptyComponent={<Text style={s.note}>暂无可合并的人物</Text>}
        renderItem={({ item }) => {
          const selected = others.includes(item.id);
          const blocked = merge && !selected && item.members.some(m => occupied.has(m.key));
          return <Pressable style={[s.row, blocked && { opacity: .35 }]} disabled={busy || blocked}
            accessibilityRole={merge ? 'checkbox' : 'button'} accessibilityState={{ checked: merge ? selected : undefined, disabled: busy || blocked }}
            onPress={() => merge ? toggle(item.id) : setWho(item.id)}>
          <Portrait m={item.members[0]} token={token} />
          <View style={{ flex: 1 }}><Text style={s.text}>{item.label}</Text>
            {!!relationship(item) && <Text style={s.small}>{relationship(item)}</Text>}</View>
          <Text style={s.small}>{item.count} 张 {merge ? selected ? '●' : '○' : '›'}</Text>
        </Pressable>; }} />
      {merge && person && others.length > 0 && action('确认合并', () => void apply({
        type: 'merge', who: person.id, other: others[0], additional: others.slice(1),
      }), true)}
    </> : m ? <ScrollView contentContainerStyle={s.center}>
      <Portrait m={m} token={token} size={150} />
      <Text style={s.note}>仅更正人物分组，原照片会保留。</Text>
      {person.count > 1 && action('分为另一个人', () => void apply({ type: 'split', who, face }))}
      {action('这不是人脸', () => void apply({ type: 'hide', who, face }))}
    </ScrollView> : <FlatList key="members" data={person.members} numColumns={4} keyExtractor={m => m.face}
      ListHeaderComponent={<View style={s.center}>
        <Portrait m={person.members[0]} token={token} size={88} />
        <Text style={s.heading}>{relationship(person) || '暂未标注关系'}</Text>
        <Text style={s.note}>建议参考不同日期的合照和活动场景，仅在你确认后归入家人或朋友。</Text>
        <View style={s.actions}>
          {(['family','friend','none'] as Relation[]).map(value => action(
            { family: '家人', friend: '朋友', none: '不标注关系' }[value],
            () => void apply({ type: 'relation', who, value }), person.confirmed === value))}
          {person.confirmed && action('恢复自动建议', () => void apply({ type: 'relation', who }))}
        </View>
        {action('合并同一个人', () => setMerge(true))}
        <Text style={s.note}>点击下方头像，可分开认错的人或移除误识别的人脸。</Text>
      </View>} renderItem={({ item }) => <Pressable disabled={busy} accessibilityRole="button"
        accessibilityLabel="更正这张照片中的人物" style={s.cell} onPress={() => setFace(item.face)}>
        <Portrait m={item} token={token} size={60} />
      </Pressable>} />}
    {busy && <View style={s.busy}><BrandLoading color="#fff" /></View>}
  </View>;
}
const s = StyleSheet.create({
  nav: { height: 44, paddingHorizontal: 64, alignItems: 'center', justifyContent: 'center' },
  back: { position: 'absolute', left: 0, paddingVertical: 12, paddingRight: 20 },
  heading: { color: 'white', fontSize: 17, fontWeight: '600' }, text: { color: 'white', fontSize: 15 },
  note: { color: '#bcbcc2', fontSize: 13, lineHeight: 20, textAlign: 'center', paddingHorizontal: 12, marginVertical: 10 },
  small: { color: '#bcbcc2', fontSize: 13, lineHeight: 20 },
  row: { flexDirection: 'row', gap: 12, alignItems: 'center', paddingVertical: 9 },
  center: { alignItems: 'center', paddingVertical: 12, gap: 10 },
  actions: { flexDirection: 'row', flexWrap: 'wrap', justifyContent: 'center', gap: 8 },
  pill: { minHeight: 44, borderRadius: 24, paddingHorizontal: 15, justifyContent: 'center', backgroundColor: '#303035' },
  active: { backgroundColor: 'white' }, cell: { width: '25%', alignItems: 'center', paddingVertical: 8 },
  busy: { ...StyleSheet.absoluteFillObject, alignItems: 'center', justifyContent: 'center', backgroundColor: '#0006' },
});
