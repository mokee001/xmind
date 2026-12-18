import { BrandLoading } from '../components/BrandLoading';
import { normalizeToastMessage } from '../feedback/toastMessage';
import React, { useEffect, useRef, useState } from 'react';
import { AppState, Pressable, ScrollView, StyleSheet, Text, View, useWindowDimensions } from 'react-native';
import { Image } from 'expo-image';
import { LinearGradient } from 'expo-linear-gradient';
import type { Binding } from '../display/displayFlow';
import { PhotoPreferences, PreferenceItem } from '../display/photoPreferences';
import { preferenceContent, indexMoments } from '../display/localMoments';
import { resolveId, resolveMoments, type CatalogPhoto, type Edit, type Groups } from '../display/momentGroups';
import { PreferenceCover } from './PreferenceCover';
import { preferenceCovers, type CoverOverrides } from './preferenceCovers';
import { PersonEditor, relationship } from './PersonEditor';
import { loadLoginSession } from '../login/loginSession';
import { preferenceGap, preferenceGrid } from './preferenceLayout';

export function PhotoPreferencesTitle() {
  return <Text accessibilityRole="header" style={s.title}>投屏偏好</Text>;
}

const signature = (items: PreferenceItem[]) => JSON.stringify(items.map(i => i.id).sort());
const emptyGroups: Groups = { people: [], topics: [], aliases: {} };
export function PhotoPreferencesPanel({ value, phone, binding, onSave, onBusyChange }: { value: PhotoPreferences; phone: string; binding?: Binding; onSave: (value: PhotoPreferences) => Promise<void>; onBusyChange?: (busy: boolean) => void }) {
  const { width } = useWindowDimensions();
  const [contentWidth, setContentWidth] = useState(width - 40);
  const [selected, setSelected] = useState(value.selected);
  const [saved, setSaved] = useState(signature(value.selected));
  const [base, setBase] = useState<PreferenceItem[]>([]);
  const [groups, setGroups] = useState<Groups>(emptyGroups);
  const [covers, setCovers] = useState<CoverOverrides>({});
  const [editor, setEditor] = useState<string | null>(null);
  const [editError, setEditError] = useState('');
  const catalog = useRef<CatalogPhoto[]>([]);
  const current = useRef<AbortController | null>(null);
  const editing = useRef(false);
  const items = [...base, ...groups.topics, ...groups.people.filter(p => p.visible)];
  const resolve = (item: PreferenceItem) => resolveId(item.id, groups.aliases);
  const [account, setAccount] = useState<Pick<Binding, 'apiBase' | 'accountToken'>>();
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState('');
  const [attempt, setAttempt] = useState(0);
  const action = useRef(false);
  const alive = useRef(true);
  useEffect(() => { alive.current = true; return () => { alive.current = false; }; }, []);
  useEffect(() => { onBusyChange?.(saving); return () => onBusyChange?.(false); }, [saving, onBusyChange]);
  useEffect(() => {
    setSelected(value.selected); setSaved(signature(value.selected));
  }, [phone, binding?.accountToken, binding?.apiBase]);
  useEffect(() => {
    const listener = AppState.addEventListener('change', state => {
      if (state === 'background') {
        current.current?.abort(); setEditor(null); editing.current = false;
        setGroups(emptyGroups); setCovers({}); catalog.current = []; setBase([]); setLoading(true);
      } else if (state === 'active' && current.current?.signal.aborted) setAttempt(n => n + 1);
    });
    return () => listener.remove();
  }, []);
  useEffect(() => {
    editing.current = false; setEditor(null);
    const controller = new AbortController();
    current.current = controller;
    setLoading(true); setError(''); setBase([]); setAccount(undefined);
    setGroups(emptyGroups); setCovers({}); catalog.current = [];
    let fetching = false, initial = true;
    const refresh = async () => {
      if (fetching || editing.current || controller.signal.aborted) return;
      fetching = true;
      try {
        const session = binding || await loadLoginSession();
        if (!session || ('phone' in session && session.phone !== phone)) throw new Error('请先登录后查看照片分类');
        const content = await preferenceContent(session, controller.signal);
        if (controller.signal.aborted || editing.current) return;
        setAccount(session); setError('');
        // Keep selected legacy IDs addressable. Never re-create a grid of unverified singletons.
        const legacy = content.people.filter(p => value.selected.some(v => v.id === p.id) || (!content.catalog?.length && p.count >= 2));
        const cards = [...content.topics, ...legacy].filter(item => item.count > 0);
        setBase(cards);
        if (content.topics.length || legacy.length) setLoading(false);
        if (!content.catalog) { setGroups(emptyGroups); setCovers({}); catalog.current = []; }
        if (content.catalog) {
          const photos = content.catalog;
          if (!catalog.current.length) setCovers(preferenceCovers(cards, photos, emptyGroups, true));
          catalog.current = content.catalog;
          let more: boolean;
          do {
            const result = await indexMoments(phone, session, content.catalog, controller.signal);
            if (controller.signal.aborted || editing.current) return;
            setCovers(previous => preferenceCovers(cards, photos, result.groups, result.more, previous));
            setGroups(result.groups); setLoading(false);
            more = result.more;
            if (more) await new Promise<void>(done => setTimeout(done, 90));
          } while (more && !controller.signal.aborted && !editing.current);
        }
      } catch (e: any) {
        if (!controller.signal.aborted) {
          if (initial) setCovers({});
          setError(normalizeToastMessage(e || '照片分类读取失败，请重试'));
        }
      } finally { fetching = false; if (initial && !controller.signal.aborted) { initial = false; setLoading(false); } }
    };
    void refresh();
    const timer = setInterval(() => { void refresh(); }, 5000);
    return () => { controller.abort(); clearInterval(timer); };
  }, [phone, binding?.accountToken, binding?.apiBase, attempt]);
  const grid = preferenceGrid(contentWidth, items.length);
  const dirty = signature(selected) !== saved;
  const missing = selected.filter(item => !items.some(option => option.id === resolve(item)));
  const disabled = saving || loading || !dirty || missing.length > 0;
  const save = async () => {
    if (action.current || disabled) return;
    action.current = true; setSaving(true); setError('');
    const resolved = resolveMoments({ version: 2, selected }, groups);
    const next = items.filter(item => resolved.selected.some(prev => prev.id === item.id));
    try { await onSave({ version: 2, selected: next }); if (alive.current) { setSelected(next); setSaved(signature(next)); } }
    catch (e) { if (alive.current) setError(normalizeToastMessage(e || '保存失败，请重试')); }
    finally { action.current = false; if (alive.current) setSaving(false); }
  };
  const openEditor = (id: string) => { editing.current = true; setEditError(''); setEditor(id); };
  const change = async (edit: Edit) => {
    if (action.current || !current.current || !account) return;
    action.current = true; setSaving(true); setEditError('');
    try {
      const result = await indexMoments(phone, account, catalog.current, current.current.signal, { edit, batches: 0 });
      if (alive.current && !current.current.signal.aborted) {
        setGroups(result.groups);
        setCovers(preferenceCovers(base, catalog.current, result.groups, false));
      }
      return result.groups;
    } catch (e) { if (alive.current) setEditError(normalizeToastMessage(e || '人物更正失败，请重试')); }
    finally { action.current = false; if (alive.current) setSaving(false); }
  };
  if (editor !== null && account) return <PersonEditor token={account.accountToken} groups={groups}
    start={editor} busy={saving} error={editError} change={change} close={() => { editing.current = false; setEditor(null); }} />;
  return <View style={s.root} onLayout={e => setContentWidth(e.nativeEvent.layout.width)}>
    <PhotoPreferencesTitle />
    <Text style={s.description}>选择你想多看的照片，其他照片也有机会入选</Text>
    <ScrollView style={[s.list, items.length > 0 && { marginLeft: grid.leftInset }]} contentContainerStyle={!items.length ? s.emptyContent : undefined} showsVerticalScrollIndicator={false}>
      {loading && <View style={s.loading}><BrandLoading color="#fff" /></View>}
      {!loading && !items.length && !error && <Text style={s.message}>暂无可选的照片分类</Text>}
      <View style={s.grid}>
        {items.map(item => {
          const checked = selected.some(i => resolve(i) === item.id);
          const person = groups.people.find(p => p.id === item.id);
          const crop = person?.members[0] ?? covers[item.id];
          const detail = person && person.confirmed !== 'none' ? relationship(person) : '';
          return <Pressable key={item.id} disabled={saving || loading} accessibilityRole="checkbox"
            accessibilityLabel={`${item.label}${detail ? '，' + detail : ''}，${item.count}张照片`} accessibilityState={{ checked, disabled: saving || loading }}
            onLongPress={person ? () => openEditor(person.id) : undefined}
            onPress={() => setSelected(previous => checked ? previous.filter(i => resolve(i) !== item.id) : [...previous, item])}
            style={[s.tile, grid.tile]}>
            {item.avatar && account && crop !== null && <PreferenceCover uri={item.avatar} token={account.accountToken} member={crop} />}
            <LinearGradient colors={['#00000000', '#00000073']} locations={[0, .5]} style={s.shade} />
            <View style={s.caption}><Text style={s.label}>{item.label}</Text>
              {!!detail && <Text style={s.detail}>{detail}</Text>}</View>
            {checked ? <Image source={require('../../assets/preferences/selected.svg')} style={s.check} /> : <View style={[s.check, s.unchecked]} />}
          </Pressable>;
        })}
      </View>
      {!!missing.length && <Text style={s.message}>原有偏好暂不可用，可重置后选择新的分类。未保存前会保留原设置。</Text>}
      {!!error && <Text style={s.message}>{error}</Text>}
      {!loading && (!items.length || !!error) && <Pressable disabled={saving} onPress={() => setAttempt(n => n + 1)}><Text style={s.retry}>重新读取分类</Text></Pressable>}
    </ScrollView>
    <View style={s.options}>
    {groups.people.length > 0 && <Pressable accessibilityRole="button" onPress={() => openEditor('')} disabled={saving || loading} style={s.reset}>
      <Text style={s.resetText}>管理人物</Text></Pressable>}
    <Pressable accessibilityRole="button" accessibilityLabel="重置偏好"  disabled={saving || loading} onPress={() => setSelected([])} style={s.reset}><Image source={require('../../assets/preferences/reset.svg')} style={{ width: 16, height: 16 }} /><Text style={s.resetText}>重置偏好</Text></Pressable>
    </View>
    <Pressable accessibilityRole="button" accessibilityState={{ disabled, busy: saving }} disabled={disabled} onPress={() => void save()} style={[s.save, disabled && !saving && { opacity: .5 }]}>{saving ? <BrandLoading color="#000" /> : <Text style={s.saveText}>保存偏好</Text>}</Pressable>
  </View>;
}
const s = StyleSheet.create({
  title: { alignSelf: 'center', maxWidth: '80%', marginTop: 20, marginBottom: 8, fontFamily: 'ClashSemibold', fontSize: 20, lineHeight: 25, textAlign: 'center', color: '#fff' },
  root: { flex: 1, minHeight: 0 }, list: { flex: 1, minHeight: 0 }, emptyContent: { flexGrow: 1, justifyContent: 'center' }, loading: { flex: 1, minHeight: 120, alignItems: 'center', justifyContent: 'center' }, description: { color: '#ffffff8f', fontFamily: 'ClashRegular', fontSize: 12, lineHeight: 15, textAlign: 'center', marginBottom: 28 },
  // Yoga can stretch wrapped, absolutely filled cards to their intrinsic height of zero.
  grid: { flexDirection: 'row', flexWrap: 'wrap', alignItems: 'flex-start', gap: preferenceGap },
  tile: { borderRadius: 24, overflow: 'hidden', backgroundColor: '#29292d' },
  shade: { position: 'absolute', bottom: 0, left: 0, right: 0, height: 66 }, caption: { position: 'absolute', bottom: 12, left: 12, right: 2 },
  detail: { color: '#fff', fontSize: 11, lineHeight: 15 },
  options: { flexDirection: 'row', alignSelf: 'center', gap: 16 },
  label: { color: '#fff', fontSize: 14, lineHeight: 17, fontFamily: 'ClashSemibold' },
  check: { position: 'absolute', top: 12, right: 12, width: 16, height: 16 },
  unchecked: { borderRadius: 8, borderColor: '#fff', borderWidth: 1 },
  reset: { alignSelf: 'center', flexDirection: 'row', gap: 4, alignItems: 'center', marginTop: 21, padding: 8 }, resetText: { fontFamily: 'ClashRegular', fontSize: 14, lineHeight: 17, color: '#ffffff8f' },
  save: { alignSelf: 'center', width: 245, maxWidth: '90%', height: 56, borderRadius: 100, backgroundColor: '#fff', justifyContent: 'center', alignItems: 'center', marginTop: 8 }, saveText: { fontSize: 16, color: '#000', lineHeight: 24, fontFamily: 'ClashMedium' },
  message: { color: '#aaa', fontSize: 13, lineHeight: 20, paddingVertical: 20, textAlign: 'center' }, retry: { color: '#fff', textAlign: 'center', padding: 16 },
});
