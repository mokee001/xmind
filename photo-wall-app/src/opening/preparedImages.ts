import { Image, type ImageRef } from 'expo-image';
import { Platform } from 'react-native';
import { artwork } from './assets';

const decoded = new Map<number, ImageRef>();
const photos = [artwork.openingPlay, artwork.openingFlame, artwork.redPhoto,
  artwork.whitePhotoBase, artwork.whitePhoto, artwork.partyPhoto, artwork.bluePhoto, artwork.bottomPhoto];

export async function prepareOpeningImages() {
  if (Platform.OS === 'web') return;
  // Asset.loadAsync only makes the file available. Keep decoded native images
  // alive too, so the animation never shows a base/blank card while decoding.
  await Promise.all(photos.map(async source => {
    if (!decoded.has(source)) decoded.set(source, await Image.loadAsync(source));
  }));
}

export function preparedOpeningImage(source: number) {
  return decoded.get(source) ?? source;
}
