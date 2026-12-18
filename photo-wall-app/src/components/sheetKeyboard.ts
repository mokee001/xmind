import { Keyboard, type KeyboardEvent } from 'react-native';

type Frame = KeyboardEvent['endCoordinates'];

// The transparent iOS Modal fills the window. Keyboard coordinates already include
// the home indicator, and a partially dismissed keyboard may extend below the window.
function overlap(frame: Frame | undefined, height: number) {
  if (!frame || frame.height <= 0 || frame.screenY >= height) return 0;
  if (frame.screenY === 0) return Math.min(frame.height, height);
  if (frame.screenY + frame.height < height - 1) return 0; // Undocked keyboard.
  return Math.min(frame.height, height - frame.screenY);
}

export function followSheetKeyboard(height: number, update: (inset: number) => void) {
  let inset = overlap(Keyboard.metrics(), height);
  update(inset);
  const move = (event: KeyboardEvent, next: number) => {
    // A single switch can produce both willChangeFrame and willShow.
    if (event.isEventFromThisApp === false || next === inset) return;
    inset = next;
    if (event.duration > 0) Keyboard.scheduleLayoutAnimation(event);
    update(next);
  };
  const change = (event: KeyboardEvent) => move(event, overlap(event.endCoordinates, height));
  const subscriptions = [
    Keyboard.addListener('keyboardWillChangeFrame', change),
    Keyboard.addListener('keyboardWillShow', change),
    Keyboard.addListener('keyboardWillHide', event => move(event, 0)),
  ];
  return () => subscriptions.forEach(listener => listener.remove());
}
