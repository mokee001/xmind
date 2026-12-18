export function shouldStartSheetDrag(dx: number, dy: number, startY: number, sheetTop: number, dragAreaHeight = 96) {
  // Scrollable sheets reserve dragging for the header. Horizontal swipes are never captured.
  return startY >= sheetTop && startY <= sheetTop + dragAreaHeight && dy > 6 && dy > Math.abs(dx) * 1.25;
}
export function shouldDismissSheet(dy: number, velocityY: number, sheetHeight: number) {
  return dy > Math.min(120, sheetHeight * .22) || (dy > 24 && velocityY > .65);
}
