export type Binding = { deviceId: string; bindingId?: string; name: string; accountToken: string; apiBase: string };
export type DisplayRecord = { id: string; revision: string; date: string; image: { uri: string }; title: string; templateId?: string; taskId?: string };
export type PendingDisplay = { timingId?: string; bindingId?: string; startedAt?: number; acceptedAt?: number; revision: string; uri: string; title: string; templateId?: string };
export type DisplayLedger = { records: DisplayRecord[]; pending?: PendingDisplay; successNotification?: string };
export type DeviceStatus = { device_id: string; binding_id?: string; created_at?: number; last_seen?: number; name?: string; claimed?: boolean; revision?: string; displayed_revision?: string; state?: string; error?: string; publish_task?: { id: string; revision: string } };
export function publicationBindingChanged(pending: PendingDisplay | undefined, task: { id: string; bindingId?: string; acceptedAt?: number } | undefined, binding: Binding, device: DeviceStatus): boolean {
  if (device.device_id !== binding.deviceId) return false;
  const originalBinding = pending?.bindingId || task?.bindingId || binding.bindingId;
  if (originalBinding && device.binding_id && originalBinding !== device.binding_id) return true;
  // Older journals did not store a binding ID. A recreated, empty device record
  // newer than the accepted publication cannot deliver that earlier publication.
  // Never infer cancellation merely from a missing receipt or a network error.
  const acceptedAt = pending?.acceptedAt || task?.acceptedAt;
  return !pending?.bindingId && !task?.bindingId && !!acceptedAt &&
    typeof device.created_at === 'number' && Number.isFinite(device.created_at) && device.created_at * 1000 > acceptedAt &&
    device.revision === '' && device.displayed_revision === '' &&
    device.publish_task?.id !== (pending?.timingId || task?.id);
}
export function confirmDisplay(ledger: DisplayLedger, device: DeviceStatus, binding: Binding, now: string): DisplayLedger {
  let pending = ledger.pending;
  if (pending && publicationBindingChanged(pending, undefined, binding, device)) return ledger;
  // Reconcile only with the same tracked task's canonical server receipt.
  // Never let another publication confirm this task's image.
  if (pending?.timingId && device.device_id === binding.deviceId &&
      device.publish_task?.id === pending.timingId && typeof device.publish_task.revision === 'string') {
    pending = { ...pending, revision: device.publish_task.revision };
  }
  // A queued/generated image is never a successful display. Require the exact hardware ACK.
  if (!pending || device.device_id !== binding.deviceId || device.displayed_revision !== pending.revision) return ledger;
  const record = { id: `${binding.deviceId}:${pending.revision}`, revision: pending.revision, date: now, image: { uri: pending.uri }, title: pending.title, templateId: pending.templateId, taskId: pending.timingId };
  return { ...ledger, pending: undefined, successNotification: pending.revision, records: ledger.records.some(item => item.id === record.id) ? ledger.records : [...ledger.records, record] };
}
export function validateClaim(data: any, expectedId: string, apiBase: string): Binding {
  if (data?.device?.device_id !== expectedId || data.device.claimed !== true || typeof data.account_token !== 'string' || !data.account_token) throw new Error('服务未确认设备绑定，请重试');
  return { deviceId: expectedId, ...(data.device.binding_id ? { bindingId: data.device.binding_id } : {}), name: data.device.name || 'EchO 1.0', accountToken: data.account_token, apiBase };
}

export function publicationRevision(result: any): string {
  // Preserve opaque revision strings; reject numbers that have lost precision.
  const exact = result?.device?.revision;
  if (typeof exact === 'string' && exact) return exact;
  if (typeof result?.revision === 'string' && result.revision) return result.revision;
  if (Number.isSafeInteger(result?.revision)) return String(result.revision);
  throw new Error('服务返回的投屏版本号无效，请刷新设备状态');
}
