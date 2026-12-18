// All variants share one sheet. Only the grid scrolls on shorter screens.
export const preferenceSheetHeight = (windowHeight: number) => Math.round(windowHeight * 748 / 852);

export const preferenceGap = 10;

export function preferenceGrid(contentWidth: number, count: number) {
  const columns = count <= 4 ? 2 : 3;
  // In the 393pt design the two-column grid starts 1pt farther left.
  const leftInset = columns === 2 ? -1 : 0;
  const width = Math.max(1, Math.floor((contentWidth - leftInset - (columns - 1) * preferenceGap) / columns));
  const height = Math.max(1, width + (columns === 2 ? -1 : 1));
  return { columns, leftInset, tile: { width, height } };
}
