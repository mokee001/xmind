// Local calendar arithmetic preserves 05:00 across daylight-saving changes.
export function dailySlot(now: Date) {
  const slot = new Date(now); slot.setHours(5, 0, 0, 0);
  if (now < slot) slot.setDate(slot.getDate() - 1);
  return slot.getTime();
}
export function isDue(now: Date, completed: number, retryAfter = 0) {
  return now.getTime() >= retryAfter && dailySlot(now) > completed;
}
