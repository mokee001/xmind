import React, { memo, useEffect, useId, useMemo, useState } from 'react';
import { Animated, Platform } from 'react-native';
import { Asset } from 'expo-asset';
import * as FileSystem from 'expo-file-system/legacy';
import Svg, { G, SvgXml } from 'react-native-svg';
import { openingZoomFrame } from '../opening/zoomGeometry';
import { resolveOutsideStroke } from './svgOutsideStroke';

const sources = new Map<number, Promise<string>>();
function sourceXml(source: number) {
  let result = sources.get(source);
  if (!result) {
    result = Asset.fromModule(source).downloadAsync().then(async asset => {
      const uri = asset.localUri ?? asset.uri;
      const xml = await (Platform.OS === 'web' ? (await fetch(uri)).text() : FileSystem.readAsStringAsync(uri));
      return resolveOutsideStroke(xml);
    });
    sources.set(source, result);
    result.catch(() => sources.delete(source));
  }
  return result;
}

export async function prepareVectorArtwork(assets: number[]) {
  await Promise.all(assets.map(sourceXml));
}

function useXml(source: number, onReady?: () => void) {
  const instanceId = useId().replace(/[^a-zA-Z0-9_]/g, '_');
  const [xml, setXml] = useState<string | null>(null);
  useEffect(() => {
    let active = true;
    setXml(null);
    sourceXml(source).then(value => { if (active) setXml(value); }).catch(console.error);
    return () => { active = false; };
  }, [source]);
  useEffect(() => {
    if (!xml || !onReady) return;
    const frame = requestAnimationFrame(onReady);
    return () => cancelAnimationFrame(frame);
  }, [xml, onReady]);
  // Each mounted SVG needs its own definitions: Figma exports reuse mask IDs,
  // and Metro's web asset handles are objects rather than numeric native IDs.
  return useMemo(() => xml?.replace(/\bid="([^"]+)"/g, `id="vector${instanceId}_$1"`)
    .replace(/url\(#([^)]+)\)/g, `url(#vector${instanceId}_$1)`)
    .replace(/((?:xlink:)?href)="#([^"]+)"/g, `$1="#vector${instanceId}_$2"`) ?? null, [xml, instanceId]);
}

/** Keep the original SVG document intact; scale its vector viewport, not an Image. */
export const VectorArtwork = memo(function VectorArtwork({ source, width, height, intrinsicWidth = width, intrinsicHeight = height, onReady }: {
  source: number; width: number; height: number; intrinsicWidth?: number; intrinsicHeight?: number; onReady?: () => void;
}) {
  const xml = useXml(source, onReady);
  return <Svg width={width} height={height} viewBox={`0 0 ${intrinsicWidth} ${intrinsicHeight}`} accessible={false}>
    <SvgXml xml={xml} />
  </Svg>;
});

/** Redraw inside a bounded screen-sized SVG on each frame. UIKit layer scaling
 * would rasterize even a vector view and magnify that backing bitmap. */
export const ZoomVectorArtwork = memo(function ZoomVectorArtwork({ source, width, height, target, centerProgress, x, y, pivotX, pivotY }: {
  source: number; width: number; height: number; target: number; centerProgress: Animated.Value;
  x: number; y: number; pivotX: number; pivotY: number;
}) {
  const xml = useXml(source);
  const [progress, setProgress] = useState(0);
  useEffect(() => {
    const p = centerProgress.addListener(({ value }) => setProgress(value));
    return () => centerProgress.removeListener(p);
  }, [centerProgress]);
  const motion = openingZoomFrame(progress, target, { width, height, x, y, pivotX, pivotY });
  return <Svg width={width} height={height} viewBox={`0 0 ${width} ${height}`} accessible={false}>
    <G transform={`translate(${motion.cx} ${motion.cy}) scale(${motion.zoom}) translate(${-pivotX} ${-pivotY})`}>
      <SvgXml xml={xml} />
    </G>
  </Svg>;
});
