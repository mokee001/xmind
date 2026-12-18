import React, { useState } from 'react';
import { Image } from 'expo-image';
import { View } from 'react-native';
// One neutral default across the feed, profile and settings list.
export function DefaultAvatar({ size = 48 }: { size?: number }) {
  return <View accessibilityLabel="默认头像" style={{ width: size, height: size, borderRadius: size / 2, backgroundColor: '#2c2c31', overflow: 'hidden', alignItems: 'center' }}>
    <View style={{ position: 'absolute', top: size * .2, width: size * .28, height: size * .28, borderRadius: size, backgroundColor: '#babac2' }} />
    <View style={{ position: 'absolute', top: size * .56, width: size * .6, height: size * .5, borderRadius: size, backgroundColor: '#babac2' }} />
  </View>;
}

export function Avatar({ uri, size = 48 }: { uri?: string; size?: number }) {
  const [failedUri, setFailedUri] = useState<string>();
  return <View style={{ width: size, height: size }}>
    <DefaultAvatar size={size} />
    {!!uri && failedUri !== uri && <Image source={{ uri }} onError={() => setFailedUri(uri)} contentFit="cover" style={{ position: 'absolute', width: size, height: size, borderRadius: size / 2 }} />}
  </View>;
}
