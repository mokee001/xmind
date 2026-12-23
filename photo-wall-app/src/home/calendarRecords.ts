import { dailyTemplateDisplayTitle } from '../display/dailyTemplateModes';

export type CalendarRecord = { id: string; date: string; title?: string; templateId?: string };
export function calendarEntries<T extends CalendarRecord>(records: T[], now = Date.now()) {
  const ordered = records.filter(record => Number.isFinite(Date.parse(record.date)))
    .slice().sort((a, b) => Date.parse(b.date) - Date.parse(a.date));
  return ordered.map((record, index) => {
    const start = Date.parse(record.date);
    const end = index ? Date.parse(ordered[index - 1].date) : now;
    return { ...record, title: dailyTemplateDisplayTitle(record.templateId, record.title),
      displayDays: Math.max(1, Math.ceil(Math.max(0, end - start) / 86400000)) };
  });
}
