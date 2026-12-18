import type { NativeStackNavigationOptions } from '@react-navigation/native-stack';

export const pushScreenOptions: NativeStackNavigationOptions = {
  headerShown: false,
  animation: 'slide_from_right',
  animationTypeForReplace: 'push',
  contentStyle: { backgroundColor: '#000' },
  gestureEnabled: true,
};
