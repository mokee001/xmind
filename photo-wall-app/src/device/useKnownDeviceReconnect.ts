import { useEffect } from 'react';
import { watchBoundDevice } from './bleProvisioning';

// The binding is hydrated from this account's local credentials and cleared on
// confirmed unbind. A transient cloud lookup error must not cancel its BLE link.
// watchBoundDevice additionally requires this phone's physical pairing history.
export function useKnownDeviceReconnect(account: string, stage: string, ready: boolean,
  binding: { deviceId: string; bindingId?: string } | null) {
  const deviceId = binding?.deviceId, bindingId = binding?.bindingId;
  useEffect(() => {
    if (stage !== 'done' || !ready || !deviceId) return;
    return watchBoundDevice(deviceId);
  }, [account, stage, ready, deviceId, bindingId]);
}
