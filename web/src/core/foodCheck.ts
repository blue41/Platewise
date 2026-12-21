import type { HealthAssessment, HealthRating } from './nutrition';

export type AnalysisPurpose = 'log' | 'check';

export const RATINGS: HealthRating[] = ['healthy', 'moderate', 'lessHealthy'];

/** Anything unrecognised reads as the middle rating, never as a failure. */
export function ratingFromPayload(name: string): HealthRating {
  if (name === 'healthy') return 'healthy';
  if (name === 'less_healthy') return 'lessHealthy';
  return 'moderate';
}

export function ratingPayloadName(r: HealthRating): string {
  return r === 'lessHealthy' ? 'less_healthy' : r;
}

export const RATING_LABEL: Record<HealthRating, string> = {
  healthy: 'Healthy choice',
  moderate: 'Fine in moderation',
  lessHealthy: 'Best kept occasional',
};

export const MAX_POINTS = 4;

/** Trims every line, drops empty ones and keeps the first few. */
export function assessment(rating: HealthRating, headline: string, positives: string[], concerns: string[], suggestions: string[]): HealthAssessment {
  const clean = (lines: string[]) => lines.map((l) => l.trim()).filter(Boolean).slice(0, MAX_POINTS);
  return { rating, headline: headline.trim(), positives: clean(positives), concerns: clean(concerns), suggestions: clean(suggestions) };
}

/** How a food would sit in the day. Worked out in the browser; none of it is sent. */
export function dayFit(kcal: number, budgetKcal: number, loggedKcal: number) {
  const leftBeforeKcal = budgetKcal - loggedKcal;
  const leftAfterKcal = leftBeforeKcal - kcal;
  return {
    kcal,
    budgetKcal,
    loggedKcal,
    leftBeforeKcal,
    leftAfterKcal,
    fits: leftAfterKcal >= 0,
    shareOfBudget: budgetKcal > 0 ? Math.max(0, kcal) / budgetKcal : 0,
  };
}
export type DayFit = ReturnType<typeof dayFit>;
