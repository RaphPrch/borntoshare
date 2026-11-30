/**
 * What the browsers send on their own (CSP violations, errors of a page): public routes without session, so small
 * bodies only, a limited number logged per minute, and the addresses without their query (a query may carry a token).
 */

/** The body of the request, or a status when it is too big (413) or not JSON (400). */
export async function readSmallJson(request: Request, maxBytes: number): Promise<{ payload: unknown } | { status: number }> {
  const length = Number(request.headers.get('content-length') ?? 0);
  if (length > maxBytes) return { status: 413 };
  const raw = (await request.text()).slice(0, maxBytes);
  try {
    return { payload: JSON.parse(raw) };
  } catch {
    return { status: 400 };
  }
}

/** The origin and path of an address; the keywords of the browser (inline, eval…) as they are. */
export function withoutQuery(value: unknown): string | null {
  const text = String(value ?? '').trim();
  if (!text) return null;
  try {
    const url = new URL(text);
    return `${url.origin}${url.pathname}`.slice(0, 300);
  } catch {
    return text.split(/[?#]/)[0].slice(0, 300);
  }
}

/** At most `perMinute` logged a minute; `onDropped` is told how many were not, when the next minute starts. */
export function perMinuteLimit(perMinute: number, onDropped: (dropped: number) => void): () => boolean {
  let windowStart = 0;
  let inWindow = 0;
  let dropped = 0;
  return () => {
    const now = Date.now();
    if (now - windowStart > 60_000) {
      if (dropped > 0) onDropped(dropped);
      windowStart = now;
      inWindow = 0;
      dropped = 0;
    }
    if (inWindow >= perMinute) {
      dropped += 1;
      return false;
    }
    inWindow += 1;
    return true;
  };
}
