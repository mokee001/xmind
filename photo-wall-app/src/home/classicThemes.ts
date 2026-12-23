// Keep the permission preview and More Themes in sync, including unreleased cards.
const classicThemes = [
  { id: 'cats', title: '牛仔拼布', english: 'Denim Patchwork', category: 'pets', count: 5, background: '#c9daf6', darkText: true, hidden: true },
  { id: 'polaroid', title: '宝丽来拍立得', english: 'Polaroid', category: 'polaroid', count: 8, background: '#1a1a1a', darkText: false, hidden: false },
  { id: 'party', title: '好友聚会', english: 'Party with Friend', category: 'daily', count: 12, background: '#1a1a1a', darkText: false, hidden: true },
  { id: 'dogs', title: '宠物公园', english: 'Pet Park', category: 'pets', count: 5, background: '#b8da5a', darkText: true, hidden: false },
] as const;

export type ClassicThemeId = (typeof classicThemes)[number]['id'];
export const visibleClassicThemes = classicThemes.filter(theme => !theme.hidden);
