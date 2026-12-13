import { apiFetch } from "../lib/api";

/** One saved song as returned by GET /api/v1/projects/mine */
export interface SongSummary {
  id: string;
  title: string;
  bpm: number;
  keySignature: string;
  visibility: string;
  originProjectId: string | null;
  originType: string | null;
  headVersionId: string | null;
  createdAt: string;
  updatedAt: string;
  versionCount: number;
  /** false when the version's saved data is gone, so opening it would fail */
  openable: boolean;
}

export interface SongPage {
  projects: SongSummary[];
  nextCursor: string | null;
}

export type Fetcher = <T>(path: string, init?: RequestInit) => Promise<T>;

export const PAGE_SIZE = 50;
export const MAX_PAGES = 10; // 500 songs; beyond that the list says so instead of paging forever

export function fetchMySongs(opts: { limit?: number; cursor?: string | null } = {}, fetcher: Fetcher = apiFetch): Promise<SongPage> {
  const q = new URLSearchParams({ limit: String(opts.limit ?? PAGE_SIZE) });
  if (opts.cursor) q.set("cursor", opts.cursor);
  return fetcher<SongPage>(`/api/v1/projects/mine?${q}`);
}

/** Follow `nextCursor` until the end (or MAX_PAGES), de-duplicating in case a song moved between pages while loading. */
export async function fetchAllMySongs(fetcher: Fetcher = apiFetch, maxPages = MAX_PAGES): Promise<{ songs: SongSummary[]; truncated: boolean }> {
  const seen = new Set<string>();
  const songs: SongSummary[] = [];
  let cursor: string | null = null;
  for (let page = 0; page < maxPages; page++) {
    const result: SongPage = await fetchMySongs({ cursor }, fetcher);
    for (const song of result.projects) {
      if (!seen.has(song.id)) {
        seen.add(song.id);
        songs.push(song);
      }
    }
    if (!result.nextCursor) return { songs, truncated: false };
    cursor = result.nextCursor;
  }
  return { songs, truncated: true };
}
