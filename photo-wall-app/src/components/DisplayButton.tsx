import React from 'react';
import { Pressable, StyleSheet, Text, type StyleProp, type ViewStyle } from 'react-native';
import { BrandLoading } from './BrandLoading';

export function DisplayButton({ label, loading, disabled = false, spinnerOnly = false, style, onPress }: { label: string; loading: boolean; disabled?: boolean; spinnerOnly?: boolean; style?: StyleProp<ViewStyle>; onPress: () => void }) {
  return <Pressable accessibilityRole="button" accessibilityLabel={label}
    accessibilityState={{ disabled: loading || disabled, busy: loading }} disabled={loading || disabled}
    onPress={() => { if (!loading && !disabled) onPress(); }} style={[styles.button, style]}>
    {loading && <BrandLoading size={22} color="#141418" accessible={false} />}
    {!(loading && spinnerOnly) && <Text accessibilityLiveRegion="polite" style={styles.label}>{label}</Text>}
  </Pressable>;
}
const styles = StyleSheet.create({
  button: { width: 283, maxWidth: '100%', height: 56, alignSelf: 'center', borderRadius: 100, backgroundColor: '#fff', borderColor: 'rgba(0,0,0,0.2)', borderWidth: 0.5, flexDirection: 'row', justifyContent: 'center', alignItems: 'center', gap: 12, paddingHorizontal: 32 },
  label: { fontFamily: 'ClashMedium', fontSize: 16, lineHeight: 24, color: '#000' },
});
