import { useCallback, useEffect, useRef, useState } from 'react';
import { AccessibilityInfo, Animated, AppState, Easing, Platform } from 'react-native';
import { DURATION } from './timeline';

export function useOpeningPlayer(ready: boolean) {
  const time = useRef(new Animated.Value(0)).current;
  const animation = useRef<Animated.CompositeAnimation | null>(null);
  const [playing, setPlaying] = useState(false);
  const [finished, setFinished] = useState(false);
  const [selected, setSelected] = useState<number | null>(null);
  const generation = useRef(0);

  const seek = useCallback((ms: number) => {
    generation.current++;
    animation.current?.stop();
    time.setValue(Math.min(DURATION, Math.max(0, ms)));
    setPlaying(false);
    setFinished(ms >= DURATION);
    setSelected(ms);
  }, [time]);

  const replay = useCallback((speed = 1) => {
    const run = ++generation.current;
    animation.current?.stop();
    time.setValue(0);
    setPlaying(true);
    setFinished(false);
    setSelected(null);
    animation.current = Animated.timing(time, {
      toValue: DURATION,
      duration: DURATION / speed,
      easing: Easing.linear,
      useNativeDriver: Platform.OS !== 'web',
      isInteraction: false,
    });
    animation.current.start(({ finished: complete }) => {
      if (generation.current !== run) return;
      setPlaying(false);
      if (complete) { setFinished(true); setSelected(DURATION); }
    });
  }, [time]);

  useEffect(() => {
    if (!ready) return;
    let active = true;
    AccessibilityInfo.isReduceMotionEnabled().then(reduce => {
      if (active) reduce ? seek(DURATION) : replay();
    }).catch(() => { if (active) replay(); });
    const motion = AccessibilityInfo.addEventListener('reduceMotionChanged', reduce => {
      if (reduce) seek(DURATION);
    });
    const app = AppState.addEventListener('change', state => {
      // A returning user should never be trapped midway through a launch sequence.
      if (state !== 'active') seek(DURATION);
    });
    return () => { active = false; generation.current++; animation.current?.stop(); motion.remove(); app.remove(); };
  }, [ready, replay, seek]);

  return { time, playing, finished, selected, replay, seek };
}
