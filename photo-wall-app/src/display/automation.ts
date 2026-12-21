import { inspectBoundDevice } from '../device/bleProvisioning';
import { deviceNetworkEvidence } from '../device/deviceCheck';
import { readAccess } from '../permissions/readAccess';
import { recoveryPatch, receiptExpired, RECOVERY_WINDOW_MS, RECEIPT_WINDOW_MS } from './displayRecovery';
import { displayFailureMessage } from './displayFeedback';
import { maintainAlbum, pauseAlbumMaintenance } from './albumMaintenance';
import { photoReviewPolicy } from '../photoReview.cjs';
import { createDisplayTiming, recordTiming, timingNow, newTimingId } from './displayTiming';
import { restoreLogin, clearLogin, loadLoginSession, DEVICE_LOCAL } from '../login/loginSession';
import * as MediaLibrary from 'expo-media-library';
import { revokeLoginSession } from '../login/sessionLifecycle';
import { prepareFirstDisplay, cancelFirstDisplayPreparation } from './firstDisplayPreparation';
import { Asset } from 'expo-asset';
import { syncRecognizedAlbum } from './syncRecognizedAlbum';
import { loadPhotoPreferences } from './photoPreferences';
import { unbindDevice, hasPendingUnbind } from './unbindDevice';
import type { Binding, DeviceStatus, DisplayLedger } from './displayFlow';
import { getDisplayStatus, setDisplayStatus, restoreTaskStatus, type DisplayTask, type DisplayMode, type DisplayPhase } from './displayStatus';
import { Platform } from 'react-native';
import * as SecureStore from 'expo-secure-store';
import * as FileSystem from 'expo-file-system/legacy';
import * as BackgroundTask from 'expo-background-task';
import * as TaskManager from 'expo-task-manager';
import { loadAccountCredential, loadBinding, ledgerDirectory, loadLedger, saveLedger, cachePreview } from './displayStorage';
import { api, headers, readDevice } from './displayApi';
import { confirmDisplay, publicationRevision, publicationBindingChanged } from './displayFlow';
import { prepareAlbumWall } from './albumPublish';
import { prepareDailyTemplate } from './dailyTemplate';
import { dailyModeForTemplate, dailyTemplateForMode, generationBudgetMs } from './dailyTemplateModes';
import { dailySlot, isDue } from './schedule';
const TASK = 'echo-daily-album';
const ACCOUNT = 'echo.automation.account';
// This is an earliest start request. iOS chooses when to wake the app.
const MINIMUM_INTERVAL = 15;
const options = { keychainAccessible: SecureStore.AFTER_FIRST_UNLOCK_THIS_DEVICE_ONLY };
type State = { task?: DisplayTask; completed: number; retryAfter?: number; error?: string; requiresNewDisplay?: boolean; draft?: { localFile?: boolean; wallId?: string; uri: string; title: string; sending?: boolean; preferencesKey?: string; templateId?: string } };
async function cancelPublication(directory: string, state: State, ledger: DisplayLedger, reason: string): Promise<State> {
  // Keep the artwork and old journal for diagnosis; only end its live execution.
  await FileSystem.writeAsStringAsync(`${directory}cancelled-display-${Date.now()}.json`, JSON.stringify({ reason, state, pending: ledger.pending }));
  await saveLedger(directory, { ...ledger, pending: undefined });
  const next = { completed: dailySlot(new Date()), requiresNewDisplay: true, error: reason };
  await FileSystem.writeAsStringAsync(`${directory}automation.json`, JSON.stringify(next));
  return next;
}
function recoverLegacySend(state: State) {
  if (state.draft?.sending && !state.task) state.task = {
    id: newTimingId(), mode: dailyModeForTemplate(state.draft.templateId) ?? 'manual',
    templateId: state.draft.templateId, source: 'manual', phase: 'sending', state: 'uncertain',
    startedAt: Date.now(), updatedAt: Date.now(), deadlineAt: Date.now(), detail: '暂未收到设备回应', issue: 'response_timeout',
  };
}
function recoverPendingTask(state: State, ledger: DisplayLedger) {
  if (state.task || !ledger.pending) return;
  const pending = ledger.pending;
  const acceptedAt = pending.acceptedAt || pending.startedAt || Date.now();
  const expired = Date.now() >= acceptedAt + RECEIPT_WINDOW_MS;
  state.task = {
    id: pending.timingId || newTimingId(), mode: dailyModeForTemplate(pending.templateId) ?? 'manual',
    templateId: pending.templateId, source: 'manual', phase: 'refreshing',
    state: expired ? 'failed' : 'active', issue: expired ? 'response_timeout' : undefined,
    startedAt: pending.startedAt || acceptedAt, acceptedAt, updatedAt: Date.now(),
    deadlineAt: acceptedAt + RECEIPT_WINDOW_MS, recoveryUntil: acceptedAt + RECEIPT_WINDOW_MS,
    detail: expired ? '暂未收到设备回应' : '屏幕刷新中', previewUri: pending.uri, bindingId: pending.bindingId,
  };
}
function abortablePreparation<T>(work: Promise<T>, signal: AbortSignal): Promise<T> {
  return new Promise((resolve, reject) => {
    const aborted = () => reject(new Error('本次处理超时'));
    signal.addEventListener('abort', aborted, { once: true });
    if (signal.aborted) aborted();
    work.then(resolve, reject).finally(() => signal.removeEventListener('abort', aborted));
  });
}
let running = false;
let signingOut = false;
let activationQueue = Promise.resolve();
export const isAlbumSyncRunning = () => running;
const taskOptions = () => TaskManager.getTaskOptionsAsync<BackgroundTask.BackgroundTaskOptions | null>(TASK);
export async function activateAutomation(phone: string) {
  if (Platform.OS === 'web' || signingOut) return false;
  // The home screen and the album listener can both activate on launch.
  const activation = activationQueue.then(async () => {
    if (await restoreLogin() !== phone || signingOut) return false;
    await SecureStore.setItemAsync(ACCOUNT, phone, options);
    if (await BackgroundTask.getStatusAsync() !== BackgroundTask.BackgroundTaskStatus.Available) return false;
    const previous = await taskOptions();
    if (previous?.minimumInterval === MINIMUM_INTERVAL) return true;
    // Expo skips registration for a known name, so an old interval needs replacing.
    try {
      if (previous) await BackgroundTask.unregisterTaskAsync(TASK);
      await BackgroundTask.registerTaskAsync(TASK, { minimumInterval: MINIMUM_INTERVAL });
      if ((await taskOptions())?.minimumInterval !== MINIMUM_INTERVAL) throw new Error('Background task registration was not persisted');
      return true;
    } catch (error) {
      if (previous) await BackgroundTask.registerTaskAsync(TASK, previous).catch(() => {});
      throw error;
    }
  });
  activationQueue = activation.then(() => {}, () => {});
  return activation;
}
// Recover the journal before rendering controls. A worker survives page navigation;
// a process restart resumes unfinished work within its original time budget.
export async function restoreDisplayTask(phone: string, directory: string) {
  if (running) {
    if (getDisplayStatus(phone).task) return;
    const path = `${directory}automation.json`;
    if (!(await FileSystem.getInfoAsync(path)).exists) return;
    const saved: State = JSON.parse(await FileSystem.readAsStringAsync(path));
    if (!getDisplayStatus(phone).task && saved.task) restoreTaskStatus(phone, saved.task);
    return;
  }
  running = true;
  try {
    const path = `${directory}automation.json`;
    if (!(await FileSystem.getInfoAsync(path)).exists) { restoreTaskStatus(phone); return; }
    const state: State = JSON.parse(await FileSystem.readAsStringAsync(path));
    recoverLegacySend(state);
    const ledger = await loadLedger(directory);
    recoverPendingTask(state, ledger);
    if (state.task) state.task.previewUri = state.task.previewUri || ledger.pending?.uri || state.draft?.uri;
    if (state.task?.state === 'active' && !ledger.pending) {
      state.task = { ...state.task, state: Date.now() < state.task.deadlineAt ? 'active' : 'failed', issue: state.draft?.sending ? 'response_timeout' : 'timeout', detail: state.draft?.sending ? '暂未收到设备回应' : '这次等待较久，请重试' };
      await FileSystem.writeAsStringAsync(path, JSON.stringify(state));
    }
    if (state.task && ['paused', 'uncertain'].includes(state.task.state)) {
      state.task = { ...state.task, state: 'active', recoveryUntil: Date.now() + RECOVERY_WINDOW_MS, deadlineAt: Date.now() + RECOVERY_WINDOW_MS };
    }
    await FileSystem.writeAsStringAsync(path, JSON.stringify(state));
    restoreTaskStatus(phone, state.task);
  } finally { running = false; }
}
export async function syncAlbum(phone: string, mode: 'check' | DisplayMode, progress: (text: string) => void = () => {}, simulated?: Date, networkConfirmedFor?: string) {
  if (Platform.OS === 'web' || running || signingOut) return;
  running = true;
  const invokedAt = Date.now();
  const invokedClock = timingNow();
  const explicitTheme = ['default', 'pet', 'template'].includes(mode) || !!dailyTemplateForMode(mode);
  const source = mode === 'manual' || explicitTheme ? 'manual' : 'automatic';
  let waitingForDevice = false;
  let publicationRequested = false;
  const controller = new AbortController();
  // Bound each execution; uploaded photos are skipped on retry by the existing API.
  let timeout = setTimeout(() => { controller.abort(); updateTask({ state: 'failed', issue: 'timeout', detail: '这次等待较久，请重试' }); },
    ['first', 'default', 'check'].includes(mode) ? 240000 : generationBudgetMs(mode));
  let saveState: ((state: State) => Promise<void>) | undefined;
  let state: State | undefined;
  let writes = Promise.resolve();
  function updateTask(patch: Partial<DisplayTask>) {
    if (!state?.task) return;
    state.task = { ...state.task, ...patch, updatedAt: Date.now() };
    restoreTaskStatus(phone, state.task);
    void saveState?.(state).catch(() => { controller.abort(); });
  }
  const report = (text: string) => { updateTask({ detail: text }); progress(text); };
  const phase = (value: DisplayPhase) => { updateTask({ phase: value, state: 'active' }); setDisplayStatus(phone, value, state?.task?.source || source); };
  let timing: ReturnType<typeof createDisplayTiming> | undefined;
  try {
    if (await restoreLogin() !== phone) { setDisplayStatus(phone, 'idle'); return; }
    const binding = await loadBinding(phone); if (!binding) { setDisplayStatus(phone, 'idle'); return; }
    if (await hasPendingUnbind(phone, binding)) {
      if (mode === 'auto' || mode === 'check') return;
      throw new Error('设备解绑尚未确认，请在设备绑定设置中重试解绑');
    }
    const directory = await ledgerDirectory(phone, binding);
    const path = `${directory}automation.json`;
    state = (await FileSystem.getInfoAsync(path)).exists ? JSON.parse(await FileSystem.readAsStringAsync(path)) : { completed: dailySlot(new Date()) };
    recoverLegacySend(state!);
    saveState = value => {
      const snapshot = JSON.stringify(value);
      writes = writes.then(() => FileSystem.writeAsStringAsync(path, snapshot));
      return writes;
    };
    await saveState(state!);
    let ledger = await loadLedger(directory);
    recoverPendingTask(state!, ledger);
    if (state!.requiresNewDisplay) {
      restoreTaskStatus(phone);
      if (mode === 'auto' || mode === 'check') return;
      state!.requiresNewDisplay = false;
    }
    async function endInvalidPublication(reason: string): Promise<never> {
      await writes;
      state = await cancelPublication(directory, state!, ledger, reason);
      waitingForDevice = false;
      restoreTaskStatus(phone);
      throw Object.assign(new Error(reason), { code: 'display_binding_changed' });
    }
    // A crash can occur between saving the hardware ACK and closing the task.
    // Recover that terminal state before querying or preparing another artwork.
    if (!ledger.pending && state!.task && state!.task.state !== 'succeeded' && ledger.records.some(record => record.taskId === state!.task!.id)) {
      state!.draft = undefined; state!.error = undefined; state!.retryAfter = undefined;
      state!.completed = dailySlot(new Date());
      updateTask({ state: 'succeeded', phase: 'idle', detail: '投屏成功' });
      await saveState(state!); return;
    }
    // Older unbind flows could remove history.pending while leaving an accepted
    // task behind. That task is still a publication, never fresh preparation.
    const acceptedWithoutLedger = !ledger.pending && !!state!.task?.acceptedAt &&
      state!.task.state !== 'succeeded' && !state!.task.publicationFailed;
    const outstandingPublication = !!ledger.pending || !!state!.draft?.sending || acceptedWithoutLedger;
    // Older journals omit autoResume. An explicit opt-out must still be respected.
    const waitingForWifi = mode === 'auto' && !outstandingPublication && state!.task?.state === 'failed' &&
      state!.task.issue === 'device_network' && state!.task.autoResume !== false && !state!.task.publicationFailed;
    // A network-change callback can only resume its interrupted task, never start a new display.
    if (networkConfirmedFor && (networkConfirmedFor !== binding.deviceId || !waitingForWifi)) return;
    // A regular poll must not abort an in-progress photo review or upload.
    // Always reconcile an outstanding receipt, even before the next daily slot.
    const now = simulated || new Date();
    if (!outstandingPublication) {
      if (mode === 'check') { restoreTaskStatus(phone, state!.task); return; }
      if (mode === 'auto' && (!state!.task || state!.task.state === 'succeeded')) {
        if (state!.retryAfter && now.getTime() < state!.retryAfter) return;
        if (ledger.records.length && !isDue(now, state!.completed, state!.retryAfter) && !(state!.error && state!.retryAfter)) return;
      }
    }
    if (explicitTheme && state!.task && mode !== state!.task.mode &&
        ['failed', 'paused'].includes(state!.task.state) && !outstandingPublication) {
      await FileSystem.writeAsStringAsync(`${directory}task-${state!.task.id}-superseded.json`, JSON.stringify(state));
      state = { completed: state!.completed }; await saveState(state);
    }
    // Journal explicit intent before the first network round trip, so even a
    // failed device query can be resumed under the same task ID.
    if (mode !== 'auto' && mode !== 'check' && (mode !== 'test' || (simulated || new Date()).getHours() >= 5) && !ledger.pending && !state!.draft?.sending && (!state!.task || state!.task.state === 'succeeded')) {
      state!.task = { id: newTimingId(), mode, source, state: 'active', phase: mode === 'default' ? 'sending' : 'syncing', detail: '正在确认设备状态…', startedAt: invokedAt, updatedAt: invokedAt, deadlineAt: invokedAt + (mode === 'default' || mode === 'first' ? 240000 : generationBudgetMs(mode)) };
      await saveState(state!); restoreTaskStatus(phone, state!.task);
    }
    const explicit = mode !== 'auto' && mode !== 'check';
    const task = state!.task;
    let observedDevice: DeviceStatus | undefined;
    if (task && task.state !== 'succeeded') {
      if (waitingForWifi) {
        if (task.bindingId && binding.bindingId && task.bindingId !== binding.bindingId) { restoreTaskStatus(phone, task); return; }
        // The confirmed device restarts immediately after provisioning. Otherwise
        // require a fresh live reading, or a newer heartbeat when BLE is absent.
        if (!networkConfirmedFor) {
          const link = await inspectDisplayNetwork(binding.deviceId, controller.signal);
          const { wifi } = deviceNetworkEvidence(link);
          if (wifi === false) { restoreTaskStatus(phone, task); return; }
          if (wifi !== true) {
            if ((await readAccess()).network === 'unavailable') { restoreTaskStatus(phone, task); return; }
            observedDevice = await readDevice(binding, controller.signal).catch(() => undefined);
            const disconnectedAt = task.updatedAt || task.startedAt;
            if (!observedDevice || observedDevice.device_id !== binding.deviceId || !observedDevice.claimed ||
              !Number.isFinite(disconnectedAt) || !deviceNetworkEvidence(link, observedDevice, Date.now(), disconnectedAt).recent) {
              restoreTaskStatus(phone, task); return;
            }
          }
        }
        state!.retryAfter = undefined;
        state!.error = undefined;
      }
      if (explicit || waitingForWifi) {
        updateTask({ state: 'active', issue: undefined, autoResume: false, recoveryAttempts: 0, retryAt: undefined,
          recoveryUntil: outstandingPublication ? Date.now() + RECOVERY_WINDOW_MS : undefined,
          deadlineAt: Date.now() + (outstandingPublication ? RECOVERY_WINDOW_MS : generationBudgetMs(task.mode)) });
      } else if (task.state === 'failed' && task.autoResume && ['phone_offline', 'photo_permission'].includes(task.issue || '')) {
        const access = await readAccess();
        const permission = !outstandingPublication && task.mode !== 'default' ? await MediaLibrary.getPermissionsAsync(false, ['photo']) : undefined;
        if (access.network === 'unavailable' || (permission && !permission.granted && permission.accessPrivileges !== 'limited')) { restoreTaskStatus(phone, task); return; }
        updateTask({ state: 'active', issue: undefined, autoResume: false, recoveryAttempts: 0, retryAt: undefined,
          recoveryUntil: outstandingPublication ? Date.now() + RECOVERY_WINDOW_MS : undefined, deadlineAt: Date.now() + generationBudgetMs(task.mode) });
      } else if (task.state === 'failed' && !outstandingPublication) { restoreTaskStatus(phone, task); return; }
      else if (mode === 'auto' && task.retryAt && Date.now() < task.retryAt) { restoreTaskStatus(phone, task); return; }
      if (!outstandingPublication && state!.task!.state === 'active' && Date.now() >= state!.task!.deadlineAt) {
        updateTask({ state: 'failed', issue: 'timeout', detail: '这次等待较久，请重试', autoResume: false }); return;
      }
    }
    await pauseAlbumMaintenance();
    if (await restoreLogin() !== phone) { setDisplayStatus(phone, 'idle'); return; }
    // Native path status is evidence of phone connectivity. A failed HTTP request
    // alone is not evidence that either the phone or the device is offline.
    if ((await readAccess()).network === 'unavailable') throw Object.assign(new Error('手机暂未联网'), { code: 'phone_offline' });
    waitingForDevice = !!ledger.pending;
    if (waitingForDevice) {
      if (state!.task?.state === 'active') phase('refreshing');
    }
    let device: DeviceStatus;
    try { device = observedDevice ?? await readDevice(binding, controller.signal); }
    catch (error) {
      if ((error as { code?: string }).code === 'binding_not_found' && outstandingPublication) {
        await endInvalidPublication('设备已解绑，本次投屏已结束，请重新绑定后投屏');
      }
      throw error;
    }
    if ((outstandingPublication || waitingForWifi) && publicationBindingChanged(ledger.pending, state!.task, binding, device)) {
      await endInvalidPublication('设备绑定已更新，原投屏已结束，请重新投屏');
    }
    const publicationBindingId = device.binding_id || binding.bindingId;
    if (state!.task && !outstandingPublication) updateTask({ bindingId: publicationBindingId });
    if (ledger.pending && state!.draft?.sending) {
      state = { task: state?.task, completed: dailySlot(new Date()) }; await saveState(state);
    }
    // An explicit retry may resolve an aged, unacknowledged upload under the
    // server publication lock. Missing /devices receipts alone are never proof.
    if (explicit && !ledger.pending && state!.draft?.sending && state!.task &&
        typeof state!.task.startedAt === 'number' && Date.now() - state!.task.startedAt >= RECEIPT_WINDOW_MS && publicationBindingId) {
      const oldTask = state!.task;
      const resolution = await api(binding.apiBase, `/api/devices/${encodeURIComponent(binding.deviceId)}/publish-tasks/${encodeURIComponent(oldTask.id)}/resolve`, {
        method: 'POST', headers: { ...headers(binding), 'X-Device-Binding': publicationBindingId }, signal: controller.signal,
      }, 15000);
      if (resolution?.task_id !== oldTask.id || resolution?.device_id !== binding.deviceId || resolution?.binding_id !== publicationBindingId ||
          !['accepted', 'cancelled'].includes(resolution?.state)) throw new Error('服务未确认投屏任务');
      if (resolution.state === 'accepted') {
        if (typeof resolution.revision !== 'string' || !resolution.revision || resolution.device?.device_id !== binding.deviceId ||
            resolution.device?.binding_id !== publicationBindingId) throw new Error('服务未确认投屏任务');
        device = resolution.device;
        const replaced = typeof device.revision === 'string' && device.revision && device.revision !== resolution.revision &&
          typeof device.publish_task?.id === 'string' && device.publish_task.id.trim() &&
          device.publish_task.id !== oldTask.id && device.publish_task.revision === device.revision;
        if (!replaced) {
          ledger = { ...ledger, pending: { timingId: oldTask.id, bindingId: publicationBindingId, startedAt: oldTask.startedAt,
            acceptedAt: oldTask.acceptedAt || Date.now(), revision: resolution.revision, uri: state!.draft.uri,
            title: state!.draft.title, templateId: state!.draft.templateId } };
          await saveLedger(directory, ledger); waitingForDevice = true;
          updateTask({ acceptedAt: ledger.pending!.acceptedAt, recoveryUntil: Date.now() + RECEIPT_WINDOW_MS }); phase('refreshing');
        } else {
          await FileSystem.writeAsStringAsync(`${directory}task-${oldTask.id}-resolved.json`, JSON.stringify({ reason: 'replaced', state }));
          state = { completed: state!.completed }; await saveState(state);
        }
      } else {
        // A durable server fence rejects any late upload under the old key.
        await FileSystem.writeAsStringAsync(`${directory}task-${oldTask.id}-resolved.json`, JSON.stringify({ reason: 'cancelled', state }));
        state = { completed: state!.completed }; await saveState(state);
      }
      // A generic retry is still the user's original artwork choice. Only a
      // confirmed cancellation or replacement releases the previous task key.
      if (!state!.task && mode === 'manual' &&
        (['first', 'default', 'pet', 'template'].includes(oldTask.mode) || dailyTemplateForMode(oldTask.mode))) mode = oldTask.mode;
    }
    // A lost POST response is resolved only by this task's server receipt.
    if (!ledger.pending && state!.draft?.sending && state!.task && device.publish_task?.id === state!.task.id && typeof device.publish_task.revision === 'string' && device.publish_task.revision) {
      ledger = { ...ledger, pending: { timingId: state!.task!.id, bindingId: publicationBindingId, startedAt: state!.task!.startedAt, acceptedAt: state!.task!.acceptedAt || Date.now(), revision: device.publish_task!.revision, uri: state!.draft.uri, title: state!.draft.title, templateId: state!.draft.templateId } };
      await saveLedger(directory, ledger); waitingForDevice = true;
      if (state!.task!.state === 'active') {
        updateTask({ acceptedAt: ledger.pending!.acceptedAt, recoveryUntil: Date.now() + RECEIPT_WINDOW_MS, recoveryAttempts: 0, retryAt: undefined }); phase('refreshing');
      }
    }
    const confirmed = confirmDisplay(ledger, device, binding, new Date().toISOString());
    if (confirmed !== ledger) {
      if (ledger.pending?.timingId) await recordTiming(directory, ledger.pending.timingId, 'display_ack_observed', {
        templateId: dailyModeForTemplate(ledger.pending.templateId) ? ledger.pending.templateId : undefined,
        revision: ledger.pending.revision, durationMs: ledger.pending.startedAt ? Math.max(0, Date.now() - ledger.pending.startedAt) : undefined });
      ledger = confirmed; await saveLedger(directory, ledger); state!.draft = undefined; state!.error = undefined; state!.retryAfter = undefined; state!.completed = dailySlot(new Date()); waitingForDevice = false; updateTask({ state: 'succeeded', phase: 'idle', detail: '投屏成功' }); setDisplayStatus(phone, 'idle'); progress('投屏成功'); return; }
    if (ledger.pending) {
      // Device state describes its current revision, which may be an old or
      // unrelated publication. Only a matching error may terminate this task.
      const receiptRevision = device.publish_task?.id === ledger.pending.timingId ? device.publish_task?.revision : undefined;
      if (device.state === 'error' && device.revision === (receiptRevision || ledger.pending.revision)) {
        waitingForDevice = false;
        updateTask({ publicationFailed: true });
        await saveLedger(directory, { ...ledger, pending: undefined });
        throw new Error(device.error || '画面刷新失败或被替换，请手动同步重试');
      }
      report(device.state === 'downloading' ? '设备正在下载画面…' : device.state === 'refreshing' ? '屏幕正在刷新…' : '画面已发送，等待屏幕刷新…');
      if (receiptExpired(state!.task!, ledger.pending.acceptedAt || ledger.pending.startedAt)) updateTask({ state: 'failed', issue: 'response_timeout', autoResume: false, detail: '暂未收到设备回应' });
      return;
    }
    if (state!.draft?.sending) {
      if (receiptExpired(state!.task!)) updateTask({ state: 'failed', issue: 'response_timeout', autoResume: false, detail: '暂未收到设备回应' });
      // Keep the original sending journal. Missing receipts never authorize a POST.
      return;
    }
    if (acceptedWithoutLedger) {
      updateTask({ state: receiptExpired(state!.task!) ? 'failed' : state!.task!.state, phase: 'refreshing', issue: 'response_timeout', detail: '暂未收到设备回应' });
      return;
    }
    if (mode === 'check') { restoreTaskStatus(phone, state!.task); return; }
    if (mode === 'test' && now.getHours() < 5) { setDisplayStatus(phone, 'idle'); progress('模拟时间尚未到达下一次 05:00，未触发投屏'); return; }
    const previous = state!.task;
    if (previous && previous.state !== 'succeeded') {
      if (mode === 'auto' && previous.state === 'failed') { restoreTaskStatus(phone, previous); return; }
      mode = previous.mode;
      // A confirmed hardware failure is terminal for its publication key.
      // Explicit retry gets a new key linked to the old task; uncertain sends keep theirs.
      state!.task = previous.publicationFailed || previous.generationFailed
        ? { ...previous, id: newTimingId(), retryOf: previous.id, publicationFailed: false, generationFailed: false, acceptedAt: undefined, state: 'active', startedAt: Date.now(), updatedAt: Date.now(), deadlineAt: Date.now() + generationBudgetMs(mode) }
        : { ...previous, state: 'active', updatedAt: Date.now() };
    } else {
      state!.task = { id: newTimingId(), mode, source, state: 'active', phase: mode === 'default' ? 'sending' : 'syncing', detail: '正在准备本次投屏…', startedAt: invokedAt, updatedAt: invokedAt, deadlineAt: invokedAt + generationBudgetMs(mode) };
    }
    state!.task!.bindingId = publicationBindingId;
    await saveState(state!);
    restoreTaskStatus(phone, state!.task);
    clearTimeout(timeout);
    timeout = setTimeout(() => { controller.abort(); cancelFirstDisplayPreparation(phone); }, Math.max(1, state!.task.deadlineAt - Date.now()));
    timing = createDisplayTiming(directory, state!.task.id);
    const dailyTemplate = dailyTemplateForMode(mode);
    await timing.mark('invoked', { templateId: dailyTemplate, durationMs: Math.round(timingNow() - invokedClock) });
    phase(state!.draft ? 'sending' : mode === 'default' ? 'sending' : 'syncing');
    if (!waitingForWifi) {
      const connection = await inspectDisplayNetwork(binding.deviceId, controller.signal);
      if (deviceNetworkEvidence(connection).wifi === false) throw Object.assign(new Error('请为设备连接 Wi-Fi'), { code: 'device_wifi_disconnected' });
    }
    if (mode !== 'default') {
      const permission = await MediaLibrary.getPermissionsAsync(false, ['photo']);
      if (!permission.granted && permission.accessPrivileges !== 'limited') throw Object.assign(new Error('允许访问照片后继续'), { code: 'photo_permission' });
    }
    const firstDisplay = mode === 'first' || ((mode === 'manual' || mode === 'auto') && !ledger.records.some(record => !['默认画面（临时测试）', '开屏画面'].includes(record.title)));
    const preferences = await loadPhotoPreferences(phone, binding);
    const templateKey = dailyTemplate ?? (mode === 'default' ? 'opening-746-28462-20261216'
      : mode === 'pet' ? 'pets.five_pet_collage' : mode === 'template' ? 'template_1' : firstDisplay ? 'first-local' : 'auto-photo-fit-v1');
    const preferencesKey = JSON.stringify({ photoReviewPolicy, preferences, template: templateKey });
    if (state!.draft && state!.draft.preferencesKey !== preferencesKey) state!.draft = undefined;
    if (!state!.draft) {
      const preparationStarted = timingNow();
      let wall: { wallId?: string; localFile?: boolean; uri: string; title: string; templateId?: string };
      if (mode === 'default') {
        report('正在准备开屏画面…');
        const asset = Asset.fromModule(require('../../assets/testing/default-display.jpg'));
        await asset.downloadAsync();
        if (!asset.localUri) throw new Error('开屏画面读取失败');
        // The bundled artwork is already finished; upload it directly through publish.
        wall = { localFile: true, uri: asset.localUri, title: '开屏画面' };
      } else if (firstDisplay) {
        phase('generating');
        const prepared = await timing.measure('first_preparation_wait', () => abortablePreparation(prepareFirstDisplay(phone, report), controller.signal));
        if (prepared.timing) await timing.mark('first_preparation_details', { preparationId: prepared.timing.id, selectionMs: prepared.timing.selectionMs, renderMs: prepared.timing.renderMs, totalMs: prepared.timing.totalMs, cacheHit: prepared.createdAt < invokedAt });
        if (controller.signal.aborted) throw new Error('首次投屏已暂停');
        wall = { localFile: true, uri: prepared.uri, title: '我的一天', templateId: 'template_1' };
      } else if (dailyTemplate) {
        wall = await prepareDailyTemplate(binding, controller.signal, report, phone, preferences,
          dailyTemplate, state!.task!.id, state!.task!.deadlineAt, () => phase('generating'));
      } else {
        wall = await prepareAlbumWall(binding, controller.signal, report, phase, preferences, phone, firstDisplay, timing, { deadlineAt: state!.task!.deadlineAt, previousTemplate: ledger.records.filter(record => record.templateId).at(-1)?.templateId, requestedTemplate: mode === 'template' ? 'template_1' : undefined, requireFivePet: mode === 'pet' });
      }
      updateTask({ templateId: wall.templateId });
      await timing.mark('artwork_preparation', { templateId: dailyTemplate, durationMs: Math.round(timingNow() - preparationStarted) });
      // Keep the prepared file beside the ledger until the hardware acknowledges this revision.
      const uri = wall.localFile ? `${directory}artwork-${Date.now()}.jpg` : await timing.measure('preview_download', () => cachePreview(directory, wall.uri, binding.accountToken, controller.signal));
      if (wall.localFile) await FileSystem.copyAsync({ from: wall.uri, to: uri });
      state!.draft = { ...wall, uri, preferencesKey }; updateTask({ previewUri: uri }); await saveState(state!);
    }
    if (await restoreLogin() !== phone) { setDisplayStatus(phone, 'idle'); return; }
    if (controller.signal.aborted || Date.now() >= state!.task!.deadlineAt) throw new Error('本次处理超时');
    state!.draft.sending = true; await saveState(state!);
    if (controller.signal.aborted) { state!.draft.sending = false; throw new Error('本次准备已暂停，请重试'); }
    phase('sending');
    report('正在向屏幕发送画面…');
    let result;
    const sendStarted = timingNow();
    await timing.mark('publish_started', { templateId: dailyTemplate });
    await writes;
    if (controller.signal.aborted) { state!.draft.sending = false; throw new Error('本次准备已暂停，请重试'); }
    publicationRequested = true;
    if (state!.draft.localFile) {
      const body = new FormData();
      body.append('file', { uri: state!.draft.uri, name: 'wall.jpg', type: 'image/jpeg' } as any);
      result = await api(binding.apiBase, `/api/devices/${encodeURIComponent(binding.deviceId)}/publish`, {
        method: 'POST', headers: { ...headers(binding), ...(publicationBindingId ? { 'X-Device-Binding': publicationBindingId } : {}), 'X-Echo-Trace-Id': timing.id, 'Idempotency-Key': timing.id }, body, signal: controller.signal,
      }, 120000);
    } else {
      result = await api(binding.apiBase, `/api/devices/${encodeURIComponent(binding.deviceId)}/publish-last-wall`, {
        method: 'POST', headers: { ...headers(binding), ...(publicationBindingId ? { 'X-Device-Binding': publicationBindingId } : {}), 'Content-Type': 'application/json', 'X-Echo-Trace-Id': timing.id, 'Idempotency-Key': timing.id },
        body: JSON.stringify({ wall_id: state!.draft.wallId }), signal: controller.signal,
      }, 30000);
    }
    if (result?.device?.device_id !== binding.deviceId || !result.revision) throw new Error('服务未确认投屏任务');
    const acceptedRevision = publicationRevision(result);
    await timing.mark('publish_accepted', { templateId: dailyTemplate, durationMs: Math.round(timingNow() - sendStarted), revision: acceptedRevision });
    await saveLedger(directory, { ...ledger, pending: { timingId: timing.id, bindingId: publicationBindingId, startedAt: state!.task!.startedAt, acceptedAt: Date.now(), revision: acceptedRevision, uri: state!.draft.uri, title: state!.draft.title, templateId: state!.draft.templateId } });
    waitingForDevice = true;
    updateTask({ acceptedAt: Date.now(), recoveryUntil: Date.now() + RECEIPT_WINDOW_MS, recoveryAttempts: 0, retryAt: undefined, issue: undefined }); phase('refreshing');
    // Simulation never advances the production schedule into the future.
    state = { task: state?.task, completed: dailySlot(new Date()) }; await saveState(state);
    report('画面已发送，等待屏幕刷新…');
  } catch (error) {
    await timing?.mark('attempt_failed', { durationMs: Math.round(timingNow() - invokedClock), outcome: 'error' });
    if (state?.task && saveState) {
      const { status, code } = error as { status?: number; code?: string };
      if (publicationRequested && status && status >= 400 && status < 500 && ![408, 429].includes(status) && code !== 'display_task_uncertain') {
        if (code === 'display_task_busy' && state.draft) state.draft.sending = false;
        else state.draft = undefined;
      }
      const outstanding = waitingForDevice || !!state.draft?.sending || (!!state.task.acceptedAt && !state.task.publicationFailed);
      if (code === 'daily_template_terminal' && !outstanding && !state.draft) updateTask({ generationFailed: true });
      updateTask(recoveryPatch(state.task, error, outstanding));
      // A terminal model response may mention a network timeout. It must not
      // start a fresh (potentially billable) generation on the next auto poll.
      if (state.task.publicationFailed || state.task.generationFailed) updateTask({ state: 'failed', autoResume: false });
      state.retryAfter = Date.now() + 15000; state.error = state.task.detail;
      await saveState(state);
    } else setDisplayStatus(phone, 'idle');
    throw error;
  } finally { clearTimeout(timeout); await writes.catch(() => {}); running = false; }
}
if (Platform.OS !== 'web' && !TaskManager.isTaskDefined(TASK)) TaskManager.defineTask(TASK, async () => {
  try {
    const phone = await SecureStore.getItemAsync(ACCOUNT, options);
    if (!phone || await restoreLogin() !== phone || signingOut) return BackgroundTask.BackgroundTaskResult.Success;
    // Serialize access to the library but don't let a device failure suppress uploads.
    let failed = false;
    try { await syncAlbum(phone, 'auto'); } catch { failed = true; }
    if (await SecureStore.getItemAsync(ACCOUNT, options) === phone && await restoreLogin() === phone && !running && !signingOut) {
      await maintainAlbum(phone, false, true);
    }
    return failed ? BackgroundTask.BackgroundTaskResult.Failed : BackgroundTask.BackgroundTaskResult.Success;
  } catch { return BackgroundTask.BackgroundTaskResult.Failed; }
});

export async function unbindAlbumDevice(phone: string, binding: Binding) {
  if (running) throw new Error('正在同步照片，请稍后再解绑');
  running = true;
  try {
    await pauseAlbumMaintenance();
    await unbindDevice(phone, binding);
    const directory = await ledgerDirectory(phone, binding);
    const path = `${directory}automation.json`;
    const state: State = (await FileSystem.getInfoAsync(path)).exists ? JSON.parse(await FileSystem.readAsStringAsync(path)) : { completed: dailySlot(new Date()) };
    await cancelPublication(directory, state, await loadLedger(directory), '设备已解绑，本次投屏已结束');
    restoreTaskStatus(phone);
    // Background invocations now find no binding and cannot send another picture.
  } finally { running = false; }
}

export async function syncPreferenceLibrary(phone: string, progress: (text: string) => void) {
  const task = getDisplayStatus(phone).task;
  if (running || (task && task.state !== 'succeeded' && task.state !== 'failed')) throw new Error('相册正在同步，请稍后刷新识别结果');
  running = true;
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), 240000);
  try {
    await pauseAlbumMaintenance();
    if (await restoreLogin() !== phone) throw new Error('请先登录');
    const session = await loadLoginSession();
    const account = session?.phone === phone ? session : await loadAccountCredential(phone);
    if (!account) throw new Error('照片服务尚未连接，请稍后重试');
    setDisplayStatus(phone, 'syncing', 'manual');
    await syncRecognizedAlbum(phone, account, controller.signal, progress);
  } finally { clearTimeout(timeout); setDisplayStatus(phone, 'idle'); running = false; }
}

export async function logoutAccount(): Promise<void> {
  if (running) throw new Error('照片正在同步，请稍后再退出登录');
  signingOut = true;
  try {
    await pauseAlbumMaintenance();
    await revokeLoginSession();
    await clearLogin();
    // The scheduled task also checks the saved login before doing any work.
    if (Platform.OS !== 'web') {
      await activationQueue;
      await SecureStore.deleteItemAsync(ACCOUNT).catch(() => {});
    }
  } finally { signingOut = false; }
}

// The device can briefly report disconnected while renewing its Wi-Fi link.
// A second, positive reading from the same hardware can clear that observation.
// A missing response or an older cloud heartbeat cannot.
async function inspectDisplayNetwork(deviceId: string, signal: AbortSignal) {
  const read = () => inspectBoundDevice(deviceId).catch(() => undefined);
  const first = await read();
  if (deviceNetworkEvidence(first).wifi !== false) return first;
  await abortablePreparation(new Promise<void>(resolve => setTimeout(resolve, 1000)), signal);
  const second = await abortablePreparation(read(), signal);
  return deviceNetworkEvidence(second).wifi === true ? second : first;
}
