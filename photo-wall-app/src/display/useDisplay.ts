import { issueCopy, taskNeedsReceipt } from './displayRecovery';
import { ensureAlbumAccount } from './albumAccount';
import { displayFailureMessage, shouldNotifyDisplayFailure } from './displayFeedback';
import { pauseAlbumMaintenance } from './albumMaintenance';
import { restoreCloudBinding } from './restoreBinding';
import { reconcileUnbind } from './unbindDevice';
import { getDisplayStatus, subscribeDisplayStatus, displayButtonLabel, displayAction, type DisplayMode } from './displayStatus';
import { activateAutomation, syncAlbum, isAlbumSyncRunning, unbindAlbumDevice, restoreDisplayTask } from './automation';
import { useEffect, useRef, useState } from 'react';
import { AppState, Platform } from 'react-native';
import type { FoundDevice } from '../device/bleProvisioning';
import type { Binding, DisplayLedger } from './displayFlow';
import { dailyTemplateAvailable, type DailyTemplateId } from './dailyTemplate';
import { dailyModeByTemplate, dailyTemplateForMode, DailyTemplateSystemError, dailyTemplateSystemMessage } from './dailyTemplateModes';
import { reuseOrClaimDevice, readDevice } from './displayApi';
import { ledgerDirectory, loadBinding, loadAccountCredential, loadLedger, saveBinding, saveLedger } from './displayStorage';

export function useDisplay(phone: string, reportError: (message: string) => void, ensureThemePhotos: () => Promise<boolean>) {
  const [ready, setReady] = useState(false);
  const [bindingError, setBindingError] = useState('');
  const bindingEpoch = useRef(0);
  const refreshingBinding = useRef(false);
  const changingBinding = useRef(false);
  const [binding, setBinding] = useState<Binding | null>(null);
  const [ledger, setLedger] = useState<DisplayLedger>({ records: [] });
  const [message, setMessage] = useState('');
  const [status, setStatus] = useState(() => getDisplayStatus(phone));
  const [error, setError] = useState('');
  const current = useRef<{ binding: Binding; directory: string; ledger: DisplayLedger } | null>(null);
  const operation = useRef<AbortController | null>(null);
  const mounted = useRef(true);
  const reporting = useRef(reportError); reporting.current = reportError;
  const lastFailure = useRef('');
  const claimed = useRef<Binding | null>(null);
  const active = () => mounted.current && AppState.currentState === 'active';
  async function consumeSuccess(directory: string, history: DisplayLedger) {
    if (!history.successNotification || !active()) return history;
    const next = { ...history, successNotification: undefined };
    // Deliver while foregrounded before consuming the durable notification.
    // Otherwise backgrounding during the disk write can silently lose it.
    lastFailure.current = ''; reporting.current('投屏成功');
    await saveLedger(directory, next);
    return next;
  }
  useEffect(() => {
    const unsubscribe = subscribeDisplayStatus((account, next) => { if (account === phone) setStatus(next); });
    setStatus(getDisplayStatus(phone));
    return unsubscribe;
  }, [phone]);
  async function install(saved: Binding) {
    await saveBinding(phone, saved);
    const directory = await ledgerDirectory(phone, saved);
    await restoreDisplayTask(phone, directory);
    const history = await consumeSuccess(directory, await loadLedger(directory));
    if (!mounted.current) return;
    current.current = { binding: saved, directory, ledger: history };
    setBinding(saved); setLedger(history);
  }
  useEffect(() => {
    mounted.current = true;
    if (Platform.OS === 'web') { setReady(true); return; }
    void activateAutomation(phone).catch(() => {});
    // Hydrate locally even while a global worker is busy; page remounts must not
    // lose the device, task or history just because a network query is deferred.
    void (async () => {
      try {
        const saved = await loadBinding(phone), credential = await loadAccountCredential(phone);
        if (saved && (!credential || credential.accountToken === saved.accountToken) && mounted.current) await install(saved);
      }
      finally { if (mounted.current) { setReady(true); void refreshBinding(); } }
    })().catch(() => { if (mounted.current) setBindingError('设备记录读取失败，请重试'); });
    const listener = AppState.addEventListener('change', state => { if (state === 'active') void refreshBinding(); });
    return () => { mounted.current = false; bindingEpoch.current++; listener.remove(); };
  }, [phone]);
  async function refreshBinding() {
    if (refreshingBinding.current || changingBinding.current || operation.current || isAlbumSyncRunning()) return;
    refreshingBinding.current = true;
    const epoch = bindingEpoch.current;
    const valid = () => mounted.current && epoch === bindingEpoch.current;
    try {
      const saved = await restoreCloudBinding(phone);
      if (!valid()) return;
      if (saved) {
        if (JSON.stringify(saved) !== JSON.stringify(current.current?.binding)) await install(saved);
      } else {
        current.current = null; claimed.current = null;
        setBinding(null); setLedger({ records: [] });
      }
      if (valid()) setBindingError('');
    } catch {
      if (!valid()) return;
      // A failed query is not an unbind. Keep the last known device available for retry.
      if (!current.current) {
        try { const cached = await loadBinding(phone), credential = await loadAccountCredential(phone); if (cached && (!credential || credential.accountToken === cached.accountToken) && valid()) await install(cached); } catch { /* Show unknown state below. */ }
      }
      if (valid()) setBindingError('设备状态同步失败，请重试');
    } finally {
      refreshingBinding.current = false;
      if (valid()) setReady(true);
    }
  }

  async function bind(device: FoundDevice, signal: AbortSignal) {
    if (changingBinding.current) throw new Error('正在处理设备连接，请稍后重试');
    if (refreshingBinding.current) throw new Error('正在同步设备状态，请稍后重试');
    changingBinding.current = true;
    bindingEpoch.current++;
    try {
    const previous = claimed.current?.deviceId === device.deviceId ? claimed.current : current.current?.binding;
    // Reuse an existing valid credential after Wi-Fi changes instead of consuming a new token.
    const credential = await ensureAlbumAccount(phone);
    let saved = await reuseOrClaimDevice(previous, device.deviceId, device.setupToken || '', signal, credential?.accountToken);
    if (!saved.bindingId) { const state = await readDevice(saved, signal); saved = { ...saved, bindingId: state.binding_id }; }
    await reconcileUnbind(phone, saved, [{ device_id: saved.deviceId, claimed: true, binding_id: saved.bindingId }]);
    // Retain in memory if secure storage fails, so retry does not consume a used setup token.
    claimed.current = saved;
    // Persist immediately: the setup token is single-use and cannot recover a lost credential.
    await saveBinding(phone, saved);
    claimed.current = null;
    if (signal.aborted || !mounted.current) return;
    await install(saved); setError(''); setBindingError('');
    } finally { changingBinding.current = false; }
  }
  async function run(mode: 'check' | DisplayMode, simulated?: Date, networkConfirmedFor?: string) {
    const dailyTemplate = dailyTemplateForMode(mode);
    if (!current.current) { if (mode === 'manual' || mode === 'default' || mode === 'test' || mode === 'pet' || mode === 'template' || dailyTemplate) reporting.current('请先连接并绑定设备'); return; }
    if (changingBinding.current || operation.current || isAlbumSyncRunning() || !active()) return;
    const context = current.current;
    const controller = new AbortController(); operation.current = controller;

    try {
      if (dailyTemplate) {
        // Do not replace a retryable task or start photo sync for a theme that isn't live.
        const systemMessage = dailyTemplateSystemMessage(dailyTemplate, Platform.OS, Platform.Version);
        if (systemMessage) { reporting.current(systemMessage); return; }
        try {
          const available = await dailyTemplateAvailable(context.binding, controller.signal, dailyTemplate);
          if (!active() || current.current !== context || controller.signal.aborted) return;
          if (!available) { reporting.current('该主题暂未上线'); return; }
        } catch (failure) {
          if (active() && current.current === context && !controller.signal.aborted) reporting.current(displayFailureMessage(failure));
          return;
        }
      }
      if (mode === 'template' || mode === 'pet' || dailyTemplate) {
        // Keep the explicit theme while the user visits Photos settings. The operation
        // lock prevents foreground polling from starting an unrelated first display.
        if (!await ensureThemePhotos() || !mounted.current || current.current !== context || controller.signal.aborted) return;
      }
      await syncAlbum(phone, mode, text => { if (mounted.current) setMessage(text); }, simulated, networkConfirmedFor);
      const history = await consumeSuccess(context.directory, await loadLedger(context.directory));
      if (mounted.current && current.current === context) { context.ledger = history; setLedger(history); setError(''); }
    } catch (failure) {
      if (mounted.current) {
        const task = getDisplayStatus(phone).task;
        if (task?.state === 'active') return; // The bounded worker is still recovering.
        const text = failure instanceof DailyTemplateSystemError ? failure.message
          : task?.issue ? issueCopy[task.issue].hint : displayFailureMessage(failure, taskNeedsReceipt(task));
        setError(text);
        if (shouldNotifyDisplayFailure(mode, lastFailure.current, text)) { reporting.current(text); lastFailure.current = text; }
      }
    } finally {
      try {
        const history = await consumeSuccess(context.directory, await loadLedger(context.directory));
        if (mounted.current && current.current === context) { context.ledger = history; setLedger(history); }
      } catch { /* Preserve the last known ledger when storage is unavailable. */ }
      operation.current = null;
    }
  }
  async function unbind() {
    if (changingBinding.current) throw new Error('正在处理设备连接，请稍后重试');
    const context = current.current;
    if (!context) return;
    if (operation.current) throw new Error('正在同步照片，请稍后再解绑');
    if (refreshingBinding.current) throw new Error('正在同步设备状态，请稍后重试');
    changingBinding.current = true;
    bindingEpoch.current++;
    try {
    await unbindAlbumDevice(phone, context.binding);
    setBindingError('');
    current.current = null; claimed.current = null;
    setBinding(null); setLedger({ records: [] }); setError(''); setMessage('');
    } finally { changingBinding.current = false; }
  }
  const publishDefault = () => run('default');
  const publishPet = () => run('pet');
  const publishTemplate = () => run('template');
  const publishDaily = (template: DailyTemplateId) => run(dailyModeByTemplate[template]);
  const refresh = () => run('manual');
  const publish = (first = false) => run(first ? 'first' : 'manual');
  const resume = () => {
    const task = getDisplayStatus(phone).task;
    if (task && task.state !== 'succeeded' && (task.autoResume || taskNeedsReceipt(task))) void run('manual');
  };
  const networkConnected = (deviceId: string) => {
    if (current.current?.binding.deviceId === deviceId && getDisplayStatus(phone).task?.issue === 'device_network') {
      void run('auto', undefined, deviceId);
    }
  };
  const testSchedule = (date: Date) => run('test', date);
  useEffect(() => {
    if (!binding || Platform.OS === 'web') return;
    void activateAutomation(phone).catch(() => setError('后台任务暂不可用，打开 App 仍可自动同步'));
    void run('auto');
    const timer = setInterval(() => { void run('auto'); }, 15000);
    const subscription = AppState.addEventListener('change', state => { if (state === 'active') void run('auto'); });
    return () => { clearInterval(timer); subscription.remove(); };
  }, [binding]);
  const taskOpen = !!status.task && status.task.state !== 'succeeded';
  return { status, action: displayAction(status), resume, networkConnected, taskOpen, ready, binding, bindingError, refreshBinding, records: ledger.records, pending: !!ledger.pending, busy: status.task ? status.task.state === 'active' : status.phase !== 'idle', buttonLabel: displayButtonLabel(status), message: status.task?.state === 'active' ? displayButtonLabel(status) : status.task?.issue ? issueCopy[status.task.issue].hint : '', error, bind, unbind, publish, publishPet, publishTemplate, publishDaily, publishDefault, refresh, testSchedule };
}
