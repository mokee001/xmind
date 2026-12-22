// Existing journals store "color"/"abstract". New templates persist their own
// IDs so two designs in the same category cannot replace each other on retry.
export const dailyModeByTemplate = {
  colorwalk_model_1: 'color',
  cool_model_1: 'abstract',
  colorwalk_model_2: 'colorwalk_model_2',
  sticker_model_1: 'sticker_model_1',
  petshare_model_1: 'petshare_model_1',
  christmas_model_1: 'christmas_model_1',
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

export function generationBudgetMs(mode: string) {
  return mode === 'colorwalk_model_2' || mode === 'sticker_model_1' || mode === 'petshare_model_1' || mode === 'christmas_model_1'
    ? 1_800_000 : 600_000;
}
