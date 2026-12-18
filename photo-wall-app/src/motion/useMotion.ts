import { useEffect, useRef, useState } from 'react';
import { AccessibilityInfo, Animated, AppState, Easing, Platform } from 'react-native';

export function useMotionSettings() {
  const [reduced, setReduced] = useState<boolean | null>(null);
  const [active, setActive] = useState(AppState.currentState !== 'background' && AppState.currentState !== 'inactive');
  useEffect(() => {
    let mounted = true;
    void AccessibilityInfo.isReduceMotionEnabled().then(value => { if (mounted) setReduced(value); }).catch(() => { if (mounted) setReduced(false); });
    const motion = AccessibilityInfo.addEventListener('reduceMotionChanged', setReduced);
    const app = AppState.addEventListener('change', state => setActive(state === 'active'));
    return () => { mounted = false; motion.remove(); app.remove(); };
  }, []);
  return { reduced, active };
}

// Continue from the visible position after foregrounding; reset only at the
// duplicate strip's identical seam. No timers or per-frame React renders.
export function useLoopProgress(duration: number, enabled = true, initial = 0) {
  const progress = useRef(new Animated.Value(initial)).current;
  const { reduced, active } = useMotionSettings();
  useEffect(() => {
    if (!enabled || reduced !== false || !active) return;
    let alive = true;
    let animation: Animated.CompositeAnimation | undefined;
    const run = (from: number) => {
      if (!alive) return;
      animation = Animated.timing(progress, { toValue: 1, duration: Math.max(1, duration * (1 - from)), easing: Easing.linear, useNativeDriver: Platform.OS !== 'web', isInteraction: false });
      animation.start(({ finished }) => {
        if (!alive || !finished) return;
        progress.setValue(0); run(0);
      });
    };
    progress.stopAnimation(run);
    return () => { alive = false; animation?.stop(); };
  }, [duration, enabled, reduced, active, progress]);
  return progress;
}
