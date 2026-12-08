import { alcoholText, resolveUnit, Volume } from '../core/drinks';
import { scaled, short, sum, whole } from '../core/nutrition';
import { addDays, counted, type Meal, mealTotals, sameDay, startOfDay } from '../store/db';
import { activityFor, budget, useHealth } from '../store/health';
import { useSettings } from '../store/settings';
import { BarChart, LineChart } from './charts';
import { COLORS, Row, Section } from './components';

/** Calories, water and averages for the last seven days. */
export function TrendsView({ meals }: { meals: Meal[] }) {
  const s = useSettings();
  const health = useHealth();
  const unit = resolveUnit(s.volumeUnit);
  const today = startOfDay(new Date());
  // Demo entries are not real food: left out of the charts and the averages.
  const real = counted(meals);
  const week = Array.from({ length: 7 }, (_, i) => {
    const day = addDays(today, i - 6);
    const dayMeals = real.filter((m) => sameDay(m.date, day));
    const activity = s.healthEnabled ? activityFor(day) : undefined;
    return {
      day,
      totals: sum(dayMeals.map(mealTotals)),
      mealCount: dayMeals.filter((m) => m.kind !== 'drink').length,
      entryCount: dayMeals.length,
      burned: activity && (activity.activeKcal !== undefined || activity.restingKcal !== undefined) ? (activity.activeKcal ?? 0) + (activity.restingKcal ?? 0) : undefined,
      budget: budget(s.calorieGoal, activity?.activeKcal, s.healthEnabled && s.addActiveToGoal),
    };
  });
  const label = (d: Date) => d.toLocaleDateString(undefined, { weekday: 'narrow' });
  const logged = week.filter((d) => d.mealCount > 0);
  const tracked = week.filter((d) => d.entryCount > 0);
  const weight = s.healthEnabled ? health.weightHistory.filter((p) => p.date > Date.now() - 90 * 86400_000) : [];

  return (
    <div className="screen">
      <h1 className="large-title">Trends</h1>
      <Section title="Calories, last 7 days" footer={week.some((d) => d.burned !== undefined) ? 'Dark ticks show calories burned (active plus resting) from Apple Health.' : undefined}>
        <BarChart
          ariaLabel="Calories per day, last 7 days"
          goal={s.calorieGoal}
          bars={week.map((d) => ({ label: label(d.day), value: d.totals.kcal, color: d.totals.kcal > d.budget ? '#f29429' : 'var(--accent)', tick: d.burned }))}
        />
      </Section>
      <Section title="Water, last 7 days">
        <BarChart
          ariaLabel={`Water per day in ${Volume.symbol(unit)}, last 7 days`}
          height={160}
          goal={Volume.fromMl(unit, s.waterGoalMl)}
          bars={week.map((d) => ({ label: label(d.day), value: Volume.fromMl(unit, d.totals.hydrationMl), color: d.totals.hydrationMl >= s.waterGoalMl ? COLORS.water : 'rgba(41,153,235,0.55)' }))}
        />
      </Section>
      <Section
        title="Drinks and sugar, daily average"
        footer={tracked.length ? `Averaged over the ${tracked.length} of the last 7 days that have anything logged. Sugar and caffeine include what was in meals.` : undefined}
      >
        {tracked.length === 0 ? (
          <p className="muted">Log water or a drink to see averages here.</p>
        ) : (
          (() => {
            const avg = scaled(sum(tracked.map((d) => d.totals)), 1 / tracked.length);
            return (
              <>
                <Row label="Water" value={Volume.text(unit, avg.hydrationMl)} />
                <Row label="Caffeine" value={`${whole(avg.caffeineMg)} mg`} />
                <Row label="Sugar" value={`${whole(avg.sugarG)} g`} />
                <Row label="Alcohol" value={alcoholText(avg.alcoholG)} />
              </>
            );
          })()
        )}
      </Section>
      {weight.length > 0 && (
        <Section title="Weight, last 90 days">
          <LineChart points={weight.map((p) => ({ x: p.date, y: p.value }))} />
          <Row label="Latest" value={`${short(weight[weight.length - 1].value)} ${weight[weight.length - 1].unit}`} />
          {weight.length > 1 && (() => {
            const change = weight[weight.length - 1].value - weight[0].value;
            return <Row label="Change" value={`${change > 0 ? '+' : ''}${short(change)} ${weight[0].unit}`} />;
          })()}
        </Section>
      )}
      <Section title="Daily average" footer={logged.length ? `Averaged over the ${logged.length} of the last 7 days that have meals logged.` : undefined}>
        {logged.length === 0 ? (
          <p className="muted">Log a meal to see averages here.</p>
        ) : (
          (() => {
            const avg = scaled(sum(logged.map((d) => d.totals)), 1 / logged.length);
            return (
              <>
                <Row label="Calories" value={`${whole(avg.kcal)} kcal`} />
                <Row label="Protein" value={`${whole(avg.proteinG)} g`} />
                <Row label="Carbs" value={`${whole(avg.carbsG)} g`} />
                <Row label="Fat" value={`${whole(avg.fatG)} g`} />
                <Row label="Fibre" value={`${whole(avg.fiberG)} g`} />
              </>
            );
          })()
        )}
      </Section>
    </div>
  );
}
