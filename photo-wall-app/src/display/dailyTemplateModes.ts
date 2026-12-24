// Existing journals store "color"/"abstract". New templates persist their own
// IDs so two designs in the same category cannot replace each other on retry.
export const dailyModeByTemplate = {
  colorwalk_model_1: 'color',
  cool_model_1: 'abstract',
  colorwalk_model_2: 'colorwalk_model_2',
  sticker_model_1: 'sticker_model_1',
  go_model_1: 'go_model_1',
  petshare_model_1: 'petshare_model_1',
  petplanet_model_1: 'petplanet_model_1',
  christmas_model_1: 'christmas_model_1',
  traveljournal_model_1: 'traveljournal_model_1',
  calendar_model_1: 'calendar_model_1',
  dailylife_model_1: 'dailylife_model_1',
} as const;
export type DailyTemplateId = keyof typeof dailyModeByTemplate;
export type DailyTemplateMode = (typeof dailyModeByTemplate)[DailyTemplateId];

const templateIds = Object.keys(dailyModeByTemplate) as DailyTemplateId[];
export function dailyTemplateForMode(mode?: string): DailyTemplateId | undefined {
  return templateIds.find(id => dailyModeByTemplate[id] === mode);
}

export function dailyModeForTemplate(template?: string): DailyTemplateMode | undefined {
  const id = templateIds.find(candidate => candidate === template);
  return id && dailyModeByTemplate[id];
}

// Keep a restored job's local compatibility hint distinct from untrusted server errors.
export class DailyTemplateSystemError extends Error {}

export function dailyTemplateSystemMessage(template: DailyTemplateId, os: string, version: string | number) {
  if (os !== 'ios') return;
  // The travel renderer also needs Vision's image aesthetics request.
  const minimum = template === 'traveljournal_model_1' ? 18 : 17;
  if (Number.parseInt(String(version), 10) >= minimum) return;
  return `此主题需要 iOS ${minimum} 或以上系统`;
}

export function generationBudgetMs(mode: string) {
  // Manual Pet Park can review several batches. Auto matching keeps its original budget.
  return mode === 'pet' || dailyTemplateForMode(mode) === mode ? 1_800_000 : 600_000;
}

export const goThemeNames = { title: '超赞', english: 'gogo' } as const;

// Older calendar entries may only have the original ID or English title.
export function dailyTemplateDisplayTitle<T extends string | undefined>(templateId: string | undefined, title: T) {
  const isGo = templateId ? templateId === 'go_model_1' : title === 'go_model_1' || title === goThemeNames.english;
  return isGo ? goThemeNames.title : title;
}
