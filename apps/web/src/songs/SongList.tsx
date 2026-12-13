"use client";

import type { SongSummary } from "./songsApi";
import type { SongsStatus } from "./useMySongs";
import { formatRelativeTime } from "./relativeTime";

const MISSING_DATA_HELP = "The saved data for this song is gone (it was created before songs were stored on disk). Create a new song instead.";

interface Props {
  songs: SongSummary[];
  status: SongsStatus;
  error: string | null;
  truncated?: boolean;
  onReload: () => void;
  /** Highlight (and don't offer to reopen) the song that's currently open */
  currentId?: string;
  /** Called when an openable song is chosen. Without it, rows are plain links to /daw/<id>. */
  onOpen?: (song: SongSummary) => void;
  now?: number;
}

const badge: React.CSSProperties = { fontSize: 10, padding: "1px 6px", borderRadius: 8, background: "#2a2a35", color: "#a8a8c8", marginLeft: 6, whiteSpace: "nowrap" };

export function SongList({ songs, status, error, truncated, onReload, currentId, onOpen, now }: Props) {
  if (status === "idle" || (status === "loading" && songs.length === 0)) return <p style={{ color: "#888", fontSize: 13 }}>Loading your songs…</p>;

  if (status === "error") {
    return (
      <div role="alert" style={{ color: "#ff9a7a", fontSize: 13 }}>
        Couldn’t load your songs: {error}{" "}
        <button onClick={onReload} style={{ marginLeft: 6, fontSize: 12 }}>Try again</button>
      </div>
    );
  }

  if (songs.length === 0) return <p style={{ color: "#888", fontSize: 13 }}>No saved songs yet. Create one above and it will show up here.</p>;

  return (
    <div>
      <ul style={{ listStyle: "none", margin: 0, padding: 0 }}>
        {songs.map((song) => {
          const isCurrent = song.id === currentId;
          const rowStyle: React.CSSProperties = {
            display: "flex", alignItems: "center", gap: 10, padding: "8px 10px", borderBottom: "1px solid #232323",
            background: isCurrent ? "#252a3a" : "transparent", opacity: song.openable ? 1 : 0.55,
          };
          const open = song.openable && !isCurrent;
          return (
            <li key={song.id} style={rowStyle} data-testid="song-row">
              <div style={{ flex: 1, minWidth: 0 }}>
                <div style={{ display: "flex", alignItems: "center", flexWrap: "wrap" }}>
                  <strong style={{ fontSize: 14, color: "#eee", overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>{song.title}</strong>
                  {song.originProjectId && <span style={badge}>remix</span>}
                  {song.versionCount > 1 && <span style={badge}>{song.versionCount} versions</span>}
                  {isCurrent && <span style={{ ...badge, background: "#3a4a7a", color: "#dfe6ff" }}>open now</span>}
                </div>
                <div style={{ fontSize: 11, color: "#7a7a7a" }}>
                  {song.bpm} BPM · {song.keySignature} · edited {formatRelativeTime(song.updatedAt, now)}
                </div>
              </div>
              {open ? (
                onOpen ? (
                  <button onClick={() => onOpen(song)} style={{ fontSize: 12 }}>Open</button>
                ) : (
                  <a href={`/daw/${song.id}`} style={{ fontSize: 12, color: "#9c8cff" }}>Open →</a>
                )
              ) : !song.openable ? (
                <span title={MISSING_DATA_HELP} style={{ fontSize: 11, color: "#c89a5a" }}>data missing</span>
              ) : null}
            </li>
          );
        })}
      </ul>
      {truncated && <p style={{ color: "#888", fontSize: 12 }}>Showing your {songs.length} most recent songs.</p>}
    </div>
  );
}
