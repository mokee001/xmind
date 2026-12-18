import { useEffect } from 'react';
import { AppState, Platform } from 'react-native';
import * as MediaLibrary from 'expo-media-library';
import { maintainAlbum, pauseAlbumMaintenance, pruneAlbumTransfers, wakeAlbumMaintenance } from './albumMaintenance';
import { recordAlbumChanges } from './albumLibrary';
import { activateAutomation, isAlbumSyncRunning } from './automation';
import { DEVICE_LOCAL } from '../login/loginSession';

// Owned by the app root: navigating away from home/preferences never tears down a batch.
export function useAlbumMaintenance(identity: string | null, ready: boolean) {
  useEffect(() => {
    if (!ready || Platform.OS !== 'ios') return;
    const phone = identity || DEVICE_LOCAL;
    let live = true, force = true, registered = false, checking = false;
    let media: ReturnType<typeof MediaLibrary.addListener> | undefined;
    const run = async () => {
      if (!live || checking || AppState.currentState !== 'active' || isAlbumSyncRunning()) return;
      checking = true;
      try {
        // Registering Expo's listener fetches PhotoKit assets. Never do that
        // before the user grants access from the photo authorization button.
        const permission = await MediaLibrary.getPermissionsAsync(false, ['photo']);
        if (!live || AppState.currentState !== 'active') return;
        const allowed = permission.granted || permission.accessPrivileges === 'limited';
        if (allowed && !media) media = MediaLibrary.addListener(event => {
          void pruneAlbumTransfers().catch(() => {});
          void recordAlbumChanges(phone, event).then(() => {
            if (!live) return;
            wakeAlbumMaintenance(phone); void run();
          }).catch(() => { force = true; });
        });
        if (!allowed) { media?.remove(); media = undefined; }
        // Unknown means no consent yet, not a previously granted scope revoked.
        if (permission.status === 'undetermined') return;
        const reconcile = force; force = false;
        await maintainAlbum(phone, reconcile);
        if (live && allowed && !registered) registered = await activateAutomation(phone);
      } catch { /* Retry the passive status check on the next foreground tick. */ }
      finally { checking = false; }
    };
    const foreground = () => {
      force = true;
      void pruneAlbumTransfers().catch(() => {}).then(run);
    };
    foreground();
    const timer = setInterval(() => { void run(); }, 3000);
    const app = AppState.addEventListener('change', state => {
      if (state === 'active') foreground();
      // No new timer work outside the foreground. The current bounded slice
      // can finish under its iOS allowance; URLSession owns the resulting files.
    });
    return () => { live = false; clearInterval(timer); media?.remove(); app.remove(); void pauseAlbumMaintenance(); };
  }, [identity, ready]);
}
