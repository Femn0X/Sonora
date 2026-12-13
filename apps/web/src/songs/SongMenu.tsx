"use client";

import { useState } from "react";
import { SongList } from "./SongList";
import { useMySongs } from "./useMySongs";
import type { Fetcher, SongSummary } from "./songsApi";

/**
 * "Songs" menu for the DAW's top bar: pick another saved song without going back to the home page.
 * It only fetches while open. If the current song has unsaved changes you're asked before leaving them behind.
 */
interface Props {
  currentProjectId?: string;
  hasUnsavedChanges?: boolean;
  /** Injectable for tests */
  fetcher?: Fetcher;
  navigate?: (url: string) => void;
  confirmLeave?: (message: string) => boolean;
}

export function SongMenu({
  currentProjectId, hasUnsavedChanges = false, fetcher,
  navigate = (url) => { window.location.href = url; },
  confirmLeave = (message) => window.confirm(message),
}: Props) {
  const [open, setOpen] = useState(false);
  const { songs, status, error, truncated, reload } = useMySongs(open, fetcher);

  function choose(song: SongSummary) {
    if (hasUnsavedChanges && !confirmLeave("You have unsaved changes in this song. Open another song and leave them behind?")) return;
    setOpen(false);
    navigate(`/daw/${song.id}`);
  }

  return (
    <div style={{ position: "relative" }}>
      <button onClick={() => setOpen((o) => !o)} aria-expanded={open} style={{ padding: "6px 14px", borderRadius: 6 }} title="Open one of your saved songs">
        📂 Songs
      </button>
      {open && (
        <div
          role="dialog"
          aria-label="Your songs"
          style={{ position: "absolute", top: "110%", left: 0, zIndex: 30, width: 420, maxHeight: 420, overflowY: "auto", background: "#1b1b1b", border: "1px solid #333", borderRadius: 8, padding: 8, boxShadow: "0 8px 24px rgba(0,0,0,0.5)" }}
        >
          <div style={{ display: "flex", alignItems: "center", padding: "2px 6px 6px" }}>
            <strong style={{ fontSize: 12, color: "#ccc", flex: 1 }}>Your songs</strong>
            <button onClick={reload} style={{ fontSize: 11 }} aria-label="Refresh the list">↻</button>
            <button onClick={() => setOpen(false)} style={{ fontSize: 11, marginLeft: 4 }} aria-label="Close">✕</button>
          </div>
          <SongList songs={songs} status={status} error={error} truncated={truncated} onReload={reload} currentId={currentProjectId} onOpen={choose} />
        </div>
      )}
    </div>
  );
}
