import { Platform } from 'react-native';
import { requireOptionalNativeModule } from 'expo-modules-core';
import type { AccessStatus } from './accessStatus';
const native = Platform.OS === 'ios' ? requireOptionalNativeModule<{
  getStatusAsync(): Promise<AccessStatus>;
  getNetworkStatusAsync?(): Promise<AccessStatus>;
}>('AppAccess') : null;
const unknown: AccessStatus = { bluetooth: 'unknown', power: 'unknown', cellular: 'unknown', network: 'unknown' };
export async function readAccess(checkBluetooth = false): Promise<AccessStatus> {
  try {
    if (native && checkBluetooth) return await native.getStatusAsync();
    if (native?.getNetworkStatusAsync) {
      const status = await native.getNetworkStatusAsync();
      return { ...status, bluetooth: 'unknown', power: 'unknown' };
    }
  } catch { /* Unknown is not denied or offline. */ }
  return unknown;
}
