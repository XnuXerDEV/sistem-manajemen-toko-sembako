import { act, render, screen } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { supabase } from "../lib/supabase";
import {
  ensureOnline,
  probeBackend,
  useConnectionStatus,
} from "./statusService";

vi.mock("../lib/supabase", () => ({
  supabase: {
    from: vi.fn(),
  },
}));

function mockProbe(response: { error: unknown; status: number }) {
  const abortSignal = vi.fn().mockResolvedValue(response);
  vi.mocked(supabase.from).mockReturnValue({
    select: vi.fn().mockReturnValue({
      limit: vi.fn().mockReturnValue({ abortSignal }),
    }),
  } as never);
  return abortSignal;
}

beforeEach(() => {
  vi.clearAllMocks();
});

afterEach(() => {
  vi.useRealTimers();
});

describe("statusService", () => {
  it("mengembalikan offline untuk respons status 0", async () => {
    mockProbe({ error: { message: "network failure" }, status: 0 });
    await expect(probeBackend()).resolves.toBe("offline");
  });

  it("mengembalikan offline untuk error jaringan", async () => {
    vi.mocked(supabase.from).mockReturnValue({
      select: vi.fn().mockReturnValue({
        limit: vi.fn().mockReturnValue({
          abortSignal: vi.fn().mockRejectedValue(new TypeError("Failed to fetch")),
        }),
      }),
    } as never);
    await expect(probeBackend()).resolves.toBe("offline");
  });

  it("mengembalikan offline saat timeout", async () => {
    vi.useFakeTimers();
    vi.mocked(supabase.from).mockReturnValue({
      select: vi.fn().mockReturnValue({
        limit: vi.fn().mockReturnValue({
          abortSignal: vi.fn().mockReturnValue(new Promise(() => undefined)),
        }),
      }),
    } as never);

    const resultPromise = probeBackend();
    await vi.advanceTimersByTimeAsync(8000);
    await expect(resultPromise).resolves.toBe("offline");
  });

  it("mengembalikan online untuk 403", async () => {
    mockProbe({ error: { message: "Forbidden" }, status: 403 });
    await expect(probeBackend()).resolves.toBe("online");
  });

  it("mengembalikan server-error untuk status 500", async () => {
    mockProbe({ error: { message: "Server error" }, status: 500 });
    await expect(probeBackend()).resolves.toBe("server-error");
  });

  it("ensureOnline selalu memanggil server dan hanya true saat online", async () => {
    const abortSignal = mockProbe({ error: null, status: 200 });
    await expect(ensureOnline()).resolves.toBe(true);
    expect(abortSignal).toHaveBeenCalledTimes(1);

    mockProbe({ error: { message: "offline" }, status: 0 });
    await expect(ensureOnline()).resolves.toBe(false);
  });

  it("klik memicu cek dan cek berjalan menolak cek kedua", async () => {
    let resolveProbe: ((value: { error: null; status: number }) => void) | undefined;
    vi.mocked(supabase.from).mockReturnValue({
      select: vi.fn().mockReturnValue({
        limit: vi.fn().mockReturnValue({
          abortSignal: vi.fn().mockReturnValue(
            new Promise((resolve) => {
              resolveProbe = resolve;
            }),
          ),
        }),
      }),
    } as never);

    function TestComponent() {
      const { status } = useConnectionStatus();
      return <div data-testid="status">{status}</div>;
    }

    render(<TestComponent />);
    await act(async () => Promise.resolve());
    expect(supabase.from).toHaveBeenCalledTimes(1);

    window.dispatchEvent(new PointerEvent("pointerdown"));
    window.dispatchEvent(new PointerEvent("pointerdown"));
    expect(supabase.from).toHaveBeenCalledTimes(1);

    resolveProbe?.({ error: null, status: 200 });
  });

  it("interval 5 menit memicu pemeriksaan", async () => {
    vi.useFakeTimers();
    mockProbe({ error: null, status: 200 });

    function TestComponent() {
      useConnectionStatus();
      return null;
    }

    render(<TestComponent />);
    await act(async () => Promise.resolve());
    expect(supabase.from).toHaveBeenCalledTimes(1);

    await act(async () => {
      await vi.advanceTimersByTimeAsync(300000);
    });
    expect(supabase.from).toHaveBeenCalledTimes(2);
  });

  it("listener dan interval dibersihkan saat unmount", async () => {
    vi.useFakeTimers();
    mockProbe({ error: null, status: 200 });
    const removeListener = vi.spyOn(window, "removeEventListener");

    function TestComponent() {
      useConnectionStatus();
      return null;
    }

    const { unmount } = render(<TestComponent />);
    await act(async () => Promise.resolve());
    unmount();

    expect(removeListener).toHaveBeenCalledWith(
      "pointerdown",
      expect.any(Function),
    );
  });

  it("status berubah tidak memasang ulang listener", async () => {
    mockProbe({ error: null, status: 200 });
    const addListener = vi.spyOn(window, "addEventListener");

    function TestComponent() {
      const { status, checkConnection } = useConnectionStatus();
      return (
        <button onClick={() => void checkConnection()}>{status}</button>
      );
    }

    render(<TestComponent />);
    await act(async () => Promise.resolve());
    const callsAfterMount = addListener.mock.calls.filter(
      ([type]) => type === "pointerdown",
    ).length;

    await act(async () => {
      screen.getByRole("button").click();
    });

    expect(
      addListener.mock.calls.filter(([type]) => type === "pointerdown").length,
    ).toBe(callsAfterMount);
  });
});
