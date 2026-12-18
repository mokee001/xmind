import React, { useEffect, useMemo, useState } from 'react';
import { StyleSheet } from 'react-native';
import { Image } from 'expo-image';
import { momentPortrait } from 'local-photo-curation';
import type { CoverCrop } from './preferenceCovers';

// The server thumbnail is already a centred square. Use the original authorized
// local frame for portraits and group shots, never a second crop of that thumbnail.
export const PreferenceCover = React.memo(function PreferenceCover({ uri, token, member }: {
  uri: string; token: string; member?: CoverCrop;
}) {
  if (member) return <LocalCover key={[member.key, member.version, ...member.box].join(':')} crop={member} />;
  return <TopicCover key={uri} uri={uri} token={token} />;
});

function LocalCover({ crop }: { crop: CoverCrop }) {
  const [source, setSource] = useState<{ uri: string }>();
  const { key, version, box: [x, y, r, b] } = crop;
  useEffect(() => {
    let active = true;
    void momentPortrait(key, version, [x, y, r, b]).then(uri => {
      if (active && uri) setSource({ uri });
    }).catch(() => {});
    return () => { active = false; };
  }, [key, version, x, y, r, b]);
  // A missing or revoked asset must not fall through to its remote original.
  return source ? <Image source={source} cachePolicy="none" contentFit="cover" style={StyleSheet.absoluteFillObject} /> : null;
}

function TopicCover({ uri, token }: { uri: string; token: string }) {
  const [fallback, setFallback] = useState(false);
  const source = useMemo(() => ({
    uri: fallback ? uri : uri + (uri.includes('?') ? '&' : '?') + 'cover=1',
    headers: { 'X-Account-Token': token },
  }), [uri, token, fallback]);
  return <Image source={source} cachePolicy="none" contentFit="cover" style={StyleSheet.absoluteFillObject}
    onError={fallback ? undefined : () => setFallback(true)} />;
}
