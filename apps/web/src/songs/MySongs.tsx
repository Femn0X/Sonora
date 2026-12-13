"use client";

import { SongList } from "./SongList";
import { useMySongs } from "./useMySongs";
import type { Fetcher } from "./songsApi";

/** The "Your songs" section of the home page. */
export function MySongs({ fetcher }: { fetcher?: Fetcher }) {
  const { songs, status, error, truncated, reload } = useMySongs(true, fetcher);
  return (
    <section aria-label="Your songs" style={{ marginTop: 32 }}>
      <div style={{ display: "flex", alignItems: "baseline", gap: 12 }}>
        <h2 style={{ margin: 0, fontSize: 18 }}>Your songs</h2>
        <button onClick={reload} style={{ fontSize: 12 }} aria-label="Refresh your songs">↻ Refresh</button>
      </div>
      <div style={{ marginTop: 8, border: "1px solid #262626", borderRadius: 8, padding: "4px 0" }}>
        <SongList songs={songs} status={status} error={error} truncated={truncated} onReload={reload} />
      </div>
    </section>
  );
}
