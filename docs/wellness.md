# Using Pulsewire

## Use

1. Open **Today → Explore Sample Data** to try 60 days of fictional readings before granting Health access. The example uses the same calculations and never enters the local cache, journal or sync queue.
2. Open **Settings → Health Metrics**. Choose individual metrics or tap **Select Sleep, Heart & Activity** when available. Tap **Review Health Access** to grant read-only access. Manage existing permissions in Health. iOS keeps these permissions private, so missing readings can also mean missing access.
3. Tap **Refresh on This iPhone** on Today. Open a ring for details, inspect the stress and energy breakdown or tap a 15-minute block. **Settings → Data Coverage** shows the latest reading for each selected metric.
4. Sharing is optional. With an approved destination, **Sync Now** replaces local refresh and enables background sync. **Sync Health Now** is also available in Shortcuts. Slack shares only stress and energy estimates. A [custom webhook](sharing.md#webhook-sync-and-delivery) receives available history for all selected metrics and score summaries once you approve the destination and selection.

## Daily report

The iPhone rebuilds a rolling report from up to 61 days of readable samples on each refresh. Edits, deletions and changes to available history can revise past scores. Early days may have too little history for a baseline. Missing readings leave gaps. The protected report file is excluded from backups and cleared when the metric selection changes. Without a destination, **Refresh on Open** is on by default. Pulsewire recalculates locally after a Health access review and when opened with no report, a report at least 15 minutes old or a report from another day. You can also refresh manually.

**Settings → Privacy & Data** contains an offline copy of the [privacy policy](../PRIVACY.md). Clearing the cached report removes the local report and requests removal of the shared summary. It also turns off automatic local refresh when no sync destination is configured. It leaves the journal, Health data, queued uploads, sync progress and remote copies intact. With a destination enabled, the next sync rebuilds the report.

- **Recovery & vitals** estimates morning recovery from main sleep, overnight HRV, sleeping heart rate and the recent HRV trend. A score needs sleep and at least one heart signal with seven earlier days from the same source. Resting heart rate can substitute for sleeping heart rate. HRV methods stay separate. Tap any measurement to see its history. Personal ranges describe your readings and have no diagnostic meaning. The existing readiness estimate in the stress and energy breakdown includes a weekly comparison and can differ from morning recovery.
- **Sleep** groups overlapping sleep records by source and wake day. Performance gives 85% weight to time asleep against your goal and 15% to continuity. A gap can reduce continuity without an explicit awake sample. Check the night selector if your latest night is incomplete. Set a wake time to see a sleep start based on your goal, seven days of shortfalls, recent strain and naps. Allow extra time to fall asleep. **Sleep & Reminders** can schedule a single silent reminder 30 minutes before this start. Reschedule after changing the plan.
- **Fitness** estimates cardio strain from heart rate reserve and observed time at effort on a logarithmic 0–21 scale. It skips long gaps. Recorded workout effort can substitute when heart rate coverage is low. Five zones begin at 50%, 60%, 70%, 80% and 90% of estimated reserve. The personal range uses at least seven scored days in the previous four weeks and adjusts for available recovery. Strength work and sparse sampling can leave effort understated.
- **Insights** compares 7 or 30 days with the preceding period. Open a row for up to 60 days of values. **Journal & habits** works independently of Health access. Save a mood, note or custom habit, edit a day, or erase the journal. Comparisons require at least five explicit yes days and five no days with next-morning recovery. Skipped answers are excluded. A difference in averages cannot establish cause and effect.
- **Review my day** lists the observations used by an optional on-device recap. On supported iPhones, tap to generate it with Apple Intelligence. Check the observations for accuracy. Journal content never enters this prompt, sync, widgets, or backups.
- **Settings → Widget & Watch** is off by default. Enabling it sends only sleep performance, morning recovery, cardio strain and the refresh timestamp to a protected App Group file for the widget and the paired Watch via Watch Connectivity. The Watch relies on iPhone refreshes. Scores expire at local midnight and may remain visible until the widget refreshes or the Watch reconnects. Consider Lock Screen visibility before enabling.

Supported metrics: sleep stages, heart rate, resting heart rate, heart rate variability (SDNN and RMSSD), walking heart rate average, heart rate recovery (1-min), VO2 max, blood oxygen, sleeping wrist temperature, respiratory rate, breathing disturbances, steps, active energy, exercise minutes, workouts, workout effort (manual and estimated), time in daylight, and mindful minutes.

## How the estimates work

**These 0–100 scores are personal wellness estimates.** Physical activation has many causes. The scores cannot identify emotions, diagnose illness, measure remaining calories or guide treatment. Confidence describes available evidence. The coefficients, cutoffs and scores have no clinical validation.

### Personal baseline

The `pulsewire-wellness-v4` calculator uses only selected, readable inputs. It looks back up to 60 prior days with one source per metric. A current source with at least eight days of coverage takes priority, followed by coverage and a stable source identifier tie-break. Workouts from any source can exclude a resting reading. HRV methods stay separate. Typical levels use daily medians, and deviations use the median absolute deviation scaled by 1.4826, a minimum spread and a cap of three in either direction.

### Stress and daytime balance

- Compare quiet, awake HRV with at least seven prior days within three hours of the same local clock time. Movement, workouts and 30 minutes of workout recovery suppress stress. A reading from before a nap or workout cannot resume the score afterward.
- Use the freshest qualifying HRV method, preferring RMSSD on ties. Combine up to three five-minute groups from the last 90 minutes on a log scale. When available, nearby resting heart rate contributes 30% and HRV contributes 70%. Lower HRV and higher heart rate raise the score from a typical value of 30. Isolated HRV or strongly conflicting signals reduce the size of the change.
- The timeline assigns each completed 15-minute period since wake its own evidence. A reading can support just one block. Values of 55 or more count as elevated and 25 or less as restful. Activity, naps and gaps have separate labels. These are classified intervals, not continuous measurements.
- Stress expires 90 minutes after its HRV reading. Energy requires a heart rate or HRV reading within 90 minutes and expires with that signal. Refreshing cannot extend validity. A cached v3 display is replaced at the next calculation.

### Recovery and energy

- Morning energy needs a main sleep of at least three hours ending within the last 30 hours and seven earlier sleep days. Duration versus goal, continuity, regularity, overnight HRV and heart rate inform the starting value. The shortfall is a weighted average of missed sleep across up to ten calendar days with a four-day decay constant. Missing nights are skipped.
- Sleep regularity compares 15-minute samples of asleep stages across 14 complete local days. It requires five adjacent day pairs and skips missing days and daylight-saving transitions. Sleeping heart rate needs three readings during recorded sleep. Resting heart rate can separately inform energy.
- Readiness compares at least three recorded nights in the latest seven wake dates with at least seven earlier nights outside that window. It combines sleep, overnight recovery and the weekly log-HRV trend. Multiple shifted vitals or an extreme deviation lower confidence. No vitals status is shown without a comparison.
- Time awake, activity and observed stress draw down energy proportionally. The model uses saturating sleep pressure, a small body-clock adjustment anchored to habitual sleep midpoint, and capped nap and rest credits. The point breakdown reconciles to the displayed estimate.
- Heart-rate-reserve workload (TRIMP) requires paired readings during exercise or active movement. With insufficient workout evidence, the calculator uses one available activity measure in priority order of active energy, exercise minutes or steps. The current workout total follows wake time when known. The 7-day and 28-day exponentially weighted averages use calendar days to avoid charging overnight activity twice.

For background on the design, see [HRV measurement conditions](https://pubmed.ncbi.nlm.nih.gov/31451951/), [ambulatory measurement and confounding factors](https://pmc.ncbi.nlm.nih.gov/articles/PMC11539922/) and [the two-process model of sleep regulation](https://pubmed.ncbi.nlm.nih.gov/26762182/). These references describe underlying concepts. The scoring formula is specific to Pulsewire.
