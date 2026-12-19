// One illustrative day, sampled every 15 minutes. This is a display fixture, never a scoring model.
export const stops = [12, 29, 64, 84];
export const end = 96;
const heart = [
  57,55,55,53, 51,54,51,53, 50,48,50,51, 53,56,57,54,
  51,50,49,53, 54,52,53,57, 55,57,59,62, 67,72,85,75,
  72,78,76,74, 81,78,74,71, 72,76,77,81, 75,71,68,72,
  84,87,80,79, 76,72,72,75, 80,83,75,78, 92,112,131,142,
  148,155,129,95, 83,78,76,77, 84,91,86,81, 76,72,78,80,
  76,74,71,68, 69,64,67,66, 64,63,61,64, 62,60,59,58,57
];

export function sample(index) {
  const hour = Math.floor(index / 4);
  const time = (hour % 12 || 12) + ':' + String(index % 4 * 15).padStart(2, '0') + (hour >= 12 && hour < 24 ? ' PM' : ' AM');
  const base = { time, bpm: heart[index] };
  if (index < 28 || index >= 94) {
    const minutes = (index < 28 ? index : index - end) * 15 + 28;
    const filled = Math.max(0, Math.round(minutes / 480 * 100));
    return { ...base, phase: 'sleep', label: 'Asleep', name: 'Sleep goal', icon: 'moon', value: filled, unit: '%', filled };
  }
  if (index < 60) {
    const label = index < 32 ? 'Waking up' : index < 48 ? 'Morning' : 'Midday';
    return { ...base, phase: 'wake', label, name: 'Recovery', icon: 'heart', value: 85, unit: '%', filled: 85 };
  }
  if (index <= 66) {
    const strain = [4.1, 5.0, 7.3, 8.6, 10.3, 11.5, 12.1][index - 60];
    return { ...base, phase: 'run', label: 'Afternoon run', name: 'Strain', icon: 'strain', value: strain.toFixed(1),
      unit: '/ 21', filled: strain / 21 * 100 };
  }
  const energy = Math.round(57 - (index - 67) * .9);
  return { ...base, phase: 'rest', label: index < 76 ? 'After the run' : 'Winding down',
    name: 'Energy', icon: 'bolt', value: energy, unit: '/ 100', filled: energy };
}

export function jump(index, direction) {
  const phase = sample(index).phase;
  const at = stops.findIndex(point => sample(point).phase === phase);
  return stops[(at + direction + stops.length) % stops.length];
}

// Convert the heart-rate fixture into the envelope of a small, deterministic waveform.
export function amplitude(fraction) {
  const x = fraction * end;
  const index = Math.floor(x);
  const from = heart[index];
  const bpm = from + (heart[Math.min(end, index + 1)] - from) * (x - index);
  const variation = .57 + .24 * Math.cos(x * 2.3) + .19 * Math.cos(x * 7.1);
  return Math.min(37, (bpm - 36) * .36 * variation + 1.8);
}
