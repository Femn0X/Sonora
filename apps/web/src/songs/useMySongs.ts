"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import { ApiError } from "../lib/api";
import { fetchAllMySongs, type Fetcher, type SongSummary } from "./songsApi";

export type SongsStatus = "idle" | "loading" | "ready" | "error";

/** Loads the signed-in user's saved songs. Only fetches while `enabled` (so a closed menu costs nothing). */
export function useMySongs(enabled = true, fetcher?: Fetcher) {
  const [songs, setSongs] = useState<SongSummary[]>([]);
  const [status, setStatus] = useState<SongsStatus>("idle");
  const [error, setError] = useState<string | null>(null);
  const [truncated, setTruncated] = useState(false);
  const request = useRef(0);

  const reload = useCallback(async () => {
    const mine = ++request.current; // a slower, older response must never overwrite a newer one
    setStatus("loading");
    setError(null);
    try {
      const result = await fetchAllMySongs(fetcher);
      if (mine !== request.current) return;
      setSongs(result.songs);
      setTruncated(result.truncated);
      setStatus("ready");
    } catch (err) {
      if (mine !== request.current) return;
      setError(err instanceof ApiError ? err.message : "Could not reach the Sonora API. Is it running?");
      setStatus("error");
    }
  }, [fetcher]);

  useEffect(() => {
    if (!enabled) return;
    void reload();
    return () => {
      request.current++; // ignore anything still in flight after unmount / disable
    };
  }, [enabled, reload]);

  return { songs, status, error, truncated, reload };
}
