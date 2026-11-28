import { router } from "@inertiajs/react";
import { useEffect, useState } from "react";

interface ReloadPayload {
  only?: string[];
  reason?: string;
}

export interface LiveEventState {
  connected: boolean;
  lastEventReason: string | null;
}

export function useArvoLive(): LiveEventState {
  const [connected, setConnected] = useState(false);
  const [lastEventReason, setLastEventReason] = useState<string | null>(null);

  useEffect(() => {
    if (typeof EventSource === "undefined") {
      return;
    }
    const source = new EventSource("/live");

    source.addEventListener("open", () => {
      setConnected(true);
    });

    source.addEventListener("inertia.reload", (event) => {
      try {
        const data = JSON.parse((event as MessageEvent<string>).data) as ReloadPayload;
        if (data.reason) {
          setLastEventReason(data.reason);
        }
        const only = Array.isArray(data.only) && data.only.length > 0 ? data.only : undefined;
        router.reload(only ? { only } : {});
      } catch {
        router.reload();
      }
    });

    source.addEventListener("danaflow.event", (event) => {
      try {
        const data = JSON.parse((event as MessageEvent<string>).data) as { reason?: string };
        if (data.reason) {
          setLastEventReason(data.reason);
        }
      } catch {
        // Ignore malformed SSE payload
      }
    });

    source.addEventListener("error", () => {
      setConnected(false);
    });

    return () => {
      source.close();
      setConnected(false);
    };
  }, []);

  return { connected, lastEventReason };
}
