type Animation = { start: (callback: (result: { finished: boolean }) => void) => void; stop: () => void };
type Clock = { setTimeout: (handler: () => void, delay: number) => ReturnType<typeof setTimeout>; clearTimeout: (handle: ReturnType<typeof setTimeout>) => void };

// A visual transition must never keep a login page inaccessible. Settle on
// completion, interruption, start failure, or deadline; not after unmount.
export function runEntrance(animation: Animation, settle: () => void, timeoutMs: number, clock: Clock = { setTimeout: (handler, delay) => setTimeout(handler, delay), clearTimeout: handle => clearTimeout(handle) }) {
  let disposed = false, settled = false;
  const finish = () => {
    if (disposed || settled) return;
    settled = true;
    clock.clearTimeout(timeout);
    animation.stop();
    settle();
  };
  const timeout = clock.setTimeout(finish, timeoutMs);
  try { animation.start(finish); } catch { finish(); }
  return () => { disposed = true; clock.clearTimeout(timeout); animation.stop(); };
}
