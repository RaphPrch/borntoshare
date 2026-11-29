import { t } from '#lib/i18n/index.ts';
import { intlLocale } from '#lib/i18n/index.ts';
// Display formatting shared by every screen (dates, initials).

const DATE_OPTIONS: Intl.DateTimeFormatOptions = { day: '2-digit', month: '2-digit', year: 'numeric' };
const TIME_OPTIONS: Intl.DateTimeFormatOptions = { hour: '2-digit', minute: '2-digit' };

const toValidDate = (value: unknown): Date | null => {
  const raw = String(value ?? '').trim();
  if (!raw) return null;
  const date = new Date(raw);
  return Number.isNaN(date.getTime()) ? null : date;
};

/** dd/mm/yyyy hh:mm (optionally :ss). Empty input -> `empty`; unparsable input is shown as-is. */
export function formatDateTime(
  value: unknown,
  { seconds = false, empty = '—' }: { seconds?: boolean; empty?: string } = {}
): string {
  const raw = String(value ?? '').trim();
  if (!raw) return empty;
  const date = toValidDate(raw);
  if (!date) return raw;
  return date.toLocaleString(intlLocale(), {
    ...DATE_OPTIONS,
    ...TIME_OPTIONS,
    ...(seconds ? { second: '2-digit' } : {})
  });
}

/** dd/mm/yyyy. Empty input -> `empty`; unparsable input is shown as-is. */
export function formatDate(value: unknown, { empty = '—' }: { empty?: string } = {}): string {
  const raw = String(value ?? '').trim();
  if (!raw) return empty;
  const date = toValidDate(raw);
  return date ? date.toLocaleDateString(intlLocale(), DATE_OPTIONS) : raw;
}

/** hh:mm in the language of the interface. Empty or unparsable input -> `empty`. */
export function formatTime(value: unknown, { empty = '' }: { empty?: string } = {}): string {
  const date = value instanceof Date ? value : typeof value === 'number' ? new Date(value) : toValidDate(value);
  return date && !Number.isNaN(date.getTime()) ? date.toLocaleTimeString(intlLocale(), TIME_OPTIONS) : empty;
}

/** Day and month in words, in the language of the interface: « mardi 24 novembre » (heads of the dashboards). */
export function formatLongDay(value: Date = new Date()): string {
  return value.toLocaleDateString(intlLocale(), { weekday: 'long', day: 'numeric', month: 'long' });
}

/** Two-letter initials: "Jane Doe" -> "JD", "john.doe" -> "JD", "System" -> "SY". */
export function initials(value?: string | null, fallback = '??'): string {
  const raw = String(value ?? '').trim();
  if (!raw) return fallback;
  const parts = raw.split(/[\s._-]+/).filter(Boolean);
  const first = (parts[0]?.[0] ?? '').toUpperCase();
  const second = (parts[1]?.[0] ?? parts[0]?.[1] ?? '').toUpperCase();
  return `${first}${second}`.trim() || fallback;
}

/** Compact relative time: "42s ago", "5m ago", "3h ago", "2d ago". */
export function timeAgo(iso?: string | null): string {
  if (!iso) return '';
  const diff = Date.now() - new Date(iso).getTime();
  // A clock slightly ahead must not show a negative duration
  const sec = Math.max(0, Math.floor(diff / 1000));
  if (sec < 60) return t('{sec}s ago', { sec });
  const min = Math.floor(sec / 60);
  if (min < 60) return t('{min}m ago', { min });
  const hr = Math.floor(min / 60);
  if (hr < 24) return t('{hr}h ago', { hr });
  return t('{floor}d ago', { floor: Math.floor(hr / 24) });
}

/** Time left before a future date (next scheduled run): "in 4 min", "in 2 h", "due" when past. */
export function timeUntil(iso?: string | null): string {
  if (!iso) return '';
  const sec = Math.floor((new Date(iso).getTime() - Date.now()) / 1000);
  if (!Number.isFinite(sec)) return '';
  if (sec <= 30) return t('due now');
  const min = Math.round(sec / 60);
  if (min < 60) return t('in {min} min', { min: Math.max(1, min) });
  const hr = Math.round(min / 60);
  if (hr < 24) return t('in {hr} h', { hr });
  return t('in {d} d', { d: Math.round(hr / 24) });
}


const BYTE_UNITS = ['o', 'Ko', 'Mo', 'Go', 'To', 'Po'];
/** 1,5 Go · 200 Mo: a size the way the folder cards write it ('—' when unknown) */
export function formatBytes(bytes: unknown, empty = '—'): string {
  if (bytes == null || bytes === '' || !Number.isFinite(Number(bytes))) return empty;
  let value = Number(bytes);
  let unit = 0;
  while (value >= 1024 && unit < BYTE_UNITS.length - 1) {
    value /= 1024;
    unit += 1;
  }
  return `${value.toLocaleString('fr-FR', { maximumFractionDigits: value < 10 && unit ? 1 : 0 })} ${BYTE_UNITS[unit]}`;
}
