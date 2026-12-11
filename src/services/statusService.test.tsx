import { act, render, screen, waitFor } from "@testing-library/react";
import {
  afterEach,
  beforeAll,
  beforeEach,
  describe,
  expect,
  it,
  vi,
} from "vitest";

const fetchMock = vi.fn(
  async (_input: RequestInfo | URL, _init?: RequestInit) =>
    new Response("[]", {
      status: 200,
      headers: { "Content-Type": "application/json" },
    }),
);
let service!: typeof import("./statusService");

beforeAll(async () => {
  vi.stubEnv("VITE_SUPABASE_URL", "https://test.supabase.invalid");
  vi.stubEnv("VITE_SUPABASE_PUBLISHABLE_KEY", "public-test-key");
  vi.stubGlobal("fetch", fetchMock);
  vi.resetModules();
  service = await import("./statusService");
});

function respondWith(...responses: Array<number | "reject" | "pending">) {
  let responseIndex = 0;
  fetchMock.mockReset();
  fetchMock.mockImplementation(async (_input, init) => {
    const response = responses[Math.min(responseIndex++, responses.length - 1)];
    if (response === "reject") {
      throw new TypeError("Failed to fetch");
    }
    if (response === "pending") {
      return new Promise<Response>((_resolve, reject) => {
        init?.signal?.addEventListener("abort", () =>
          reject(new DOMException("Aborted", "AbortError")),
        );
      });
    }
    const status = response ?? 200;
    return new Response(status < 400 ? "[]" : JSON.stringify({ message: "Probe failed" }), {
      status,
      headers: { "Content-Type": "application/json" },
    });
  });
  return fetchMock;
}

function setBrowserOnline(online: boolean) {
  Object.defineProperty(navigator, "onLine", {
    configurable: true,
    value: online,
  });
}

function StatusHarness() {
  const { status, checkConnection } = service.useConnectionStatus();
  return (
    <>
      <output>{status}</output>
      <button onClick={() => void checkConnection()}>Coba Lagi</button>
    </>
  );
}

beforeEach(() => {
  vi.clearAllMocks();
  respondWith(200);
  setBrowserOnline(true);
});

afterEach(() => {
  vi.useRealTimers();
  setBrowserOnline(true);
});

describe("statusService", () => {
  it("mengonfirmasi endpoint backend lewat fetch ke tabel roles", async () => {
    const request = respondWith(403);

    await expect(service.probeBackend()).resolves.toBe("online");
    expect(request).toHaveBeenCalledOnce();
    expect(String(request.mock.calls[0][0])).toContain("/rest/v1/roles");
  });

  it("mengembalikan offline saat fetch gagal atau timeout", async () => {
    respondWith("reject");
    await expect(service.probeBackend()).resolves.toBe("offline");

    vi.useFakeTimers();
    const request = respondWith("pending");
    const result = service.probeBackend();
    await vi.advanceTimersByTimeAsync(4000);
    await expect(result).resolves.toBe("offline");
    expect(request.mock.calls[0][1]?.signal?.aborted).toBe(true);
  });

  it("mengembalikan server-error untuk respons 5xx", async () => {
    respondWith(503);
    await expect(service.probeBackend()).resolves.toBe("server-error");
  });

  it("meminta server pada setiap tindakan penting", async () => {
    const request = respondWith(200, 503);
    await expect(service.ensureOnline()).resolves.toBe(true);
    await expect(service.ensureOnline()).resolves.toBe(false);
    expect(request).toHaveBeenCalledTimes(2);
  });

  it("baru menandai terputus setelah dua probe gagal dan pulih pada probe sukses", async () => {
    respondWith(503, 503, 200);

    function TestComponent() {
      const { status, checkConnection } = service.useConnectionStatus();
      return (
        <>
          <output>{status}</output>
          <button onClick={() => void checkConnection()}>Cek lagi</button>
        </>
      );
    }

    render(<TestComponent />);
    await waitFor(() => expect(fetchMock).toHaveBeenCalledTimes(1));
    expect(screen.getByText("online")).toBeInTheDocument();

    expect(await screen.findByText("server-error")).toBeInTheDocument();

    await act(async () => {
      screen.getByRole("button", { name: "Cek lagi" }).click();
    });
    await waitFor(() => expect(screen.getByText("online")).toBeInTheDocument());
    expect(fetchMock).toHaveBeenCalledTimes(3);
  });

  it("memeriksa saat event koneksi, tab aktif, dan interval, bukan setiap klik", async () => {
    respondWith(200);

    function TestComponent() {
      service.useConnectionStatus(500);
      return <button>Aksi</button>;
    }

    render(<TestComponent />);
    await waitFor(() => expect(fetchMock).toHaveBeenCalledTimes(1));

    await act(async () => {
      window.dispatchEvent(new Event("offline"));
    });
    await waitFor(() => expect(fetchMock).toHaveBeenCalledTimes(2));

    await act(async () => {
      window.dispatchEvent(new Event("online"));
      window.dispatchEvent(new PointerEvent("pointerdown"));
    });
    expect(fetchMock).toHaveBeenCalledTimes(2);

    const now = Date.now();
    const dateNow = vi.spyOn(Date, "now").mockReturnValue(now);
    Object.defineProperty(document, "visibilityState", {
      configurable: true,
      value: "visible",
    });
    await act(async () => {
      dateNow.mockReturnValue(now + 15000);
      document.dispatchEvent(new Event("visibilitychange"));
    });
    await waitFor(() => expect(fetchMock).toHaveBeenCalledTimes(3));
    dateNow.mockRestore();

    await waitFor(() => expect(fetchMock).toHaveBeenCalledTimes(4));
  });

  it("menandai terputus setelah event offline memicu dua penolakan jaringan", async () => {
    vi.useFakeTimers();
    const request = respondWith(200, "reject", "reject");
    render(<StatusHarness />);
    await act(async () => {
      await Promise.resolve();
      await Promise.resolve();
      await Promise.resolve();
    });
    expect(request).toHaveBeenCalledTimes(1);

    await act(async () => {
      window.dispatchEvent(new Event("offline"));
      await Promise.resolve();
    });
    expect(screen.getByText("online")).toBeInTheDocument();
    expect(request).toHaveBeenCalledTimes(2);

    await act(async () => {
      await vi.advanceTimersByTimeAsync(1000);
    });
    expect(screen.getByText("offline")).toBeInTheDocument();
    expect(request).toHaveBeenCalledTimes(3);
  });

  it("menghitung navigator offline sebagai kegagalan tanpa menunggu fetch", async () => {
    vi.useFakeTimers();
    const request = respondWith(200);
    render(<StatusHarness />);
    await act(async () => {
      await Promise.resolve();
      await Promise.resolve();
      await Promise.resolve();
    });

    setBrowserOnline(false);
    await act(async () => {
      window.dispatchEvent(new Event("offline"));
      await Promise.resolve();
    });
    expect(request).toHaveBeenCalledTimes(1);
    expect(screen.getByText("online")).toBeInTheDocument();

    await act(async () => {
      await vi.advanceTimersByTimeAsync(1000);
    });
    expect(screen.getByText("offline")).toBeInTheDocument();
    expect(request).toHaveBeenCalledTimes(1);
  });

  it("menandai terputus dalam sembilan detik saat event offline diikuti probe yang menggantung", async () => {
    vi.useFakeTimers();
    const request = respondWith(200, "pending", "pending");
    render(<StatusHarness />);
    await act(async () => {
      await Promise.resolve();
      await Promise.resolve();
      await Promise.resolve();
    });
    expect(request).toHaveBeenCalledTimes(1);

    await act(async () => {
      window.dispatchEvent(new Event("offline"));
      await Promise.resolve();
    });
    expect(request).toHaveBeenCalledTimes(2);
    await act(async () => {
      await vi.advanceTimersByTimeAsync(9000);
    });

    expect(screen.getByText("offline")).toBeInTheDocument();
    expect(request).toHaveBeenCalledTimes(3);
    expect(request.mock.calls[1][1]?.signal?.aborted).toBe(true);
    expect(request.mock.calls[2][1]?.signal?.aborted).toBe(true);
  });

  it("menjalankan satu cek susulan bila event offline tiba saat probe aktif", async () => {
    vi.useFakeTimers();
    let resolveFirst!: (response: Response) => void;
    const request = fetchMock;
    request.mockReset();
    request.mockImplementationOnce(
      () =>
        new Promise<Response>((resolve) => {
          resolveFirst = resolve;
        }),
    );
    render(<StatusHarness />);
    await act(async () => {
      await Promise.resolve();
      await Promise.resolve();
      await Promise.resolve();
    });
    expect(request).toHaveBeenCalledTimes(1);

    setBrowserOnline(false);
    await act(async () => {
      window.dispatchEvent(new Event("offline"));
      await Promise.resolve();
    });
    expect(request).toHaveBeenCalledTimes(1);

    await act(async () => {
      resolveFirst(
        new Response("[]", {
          status: 200,
          headers: { "Content-Type": "application/json" },
        }),
      );
      await Promise.resolve();
      await Promise.resolve();
      await Promise.resolve();
    });
    await act(async () => {
      await vi.advanceTimersByTimeAsync(1000);
    });

    expect(screen.getByText("offline")).toBeInTheDocument();
    expect(request).toHaveBeenCalledTimes(1);
  });

  it("menyelesaikan timeout keras meski fetch mengabaikan AbortSignal", async () => {
    vi.useFakeTimers();
    const request = respondWith(200);
    render(<StatusHarness />);
    await act(async () => {
      await Promise.resolve();
      await Promise.resolve();
      await Promise.resolve();
    });
    expect(request).toHaveBeenCalledTimes(1);
    request.mockImplementation(
      async () => new Promise<Response>(() => {}),
    );

    await act(async () => {
      window.dispatchEvent(new Event("offline"));
      await Promise.resolve();
    });

    await act(async () => {
      await vi.advanceTimersByTimeAsync(9000);
    });

    expect(screen.getByText("offline")).toBeInTheDocument();
    expect(request).toHaveBeenCalledTimes(3);
    expect(request.mock.calls[1][1]?.signal?.aborted).toBe(true);
    expect(request.mock.calls[2][1]?.signal?.aborted).toBe(true);
  });

  it("menerapkan batas lima belas detik pada event saat masih online", async () => {
    vi.useFakeTimers();
    const request = respondWith(200);
    render(<StatusHarness />);
    await act(async () => {
      await Promise.resolve();
      await Promise.resolve();
      await Promise.resolve();
    });

    await act(async () => {
      window.dispatchEvent(new Event("offline"));
      await Promise.resolve();
      window.dispatchEvent(new Event("online"));
      await Promise.resolve();
    });

    expect(request).toHaveBeenCalledTimes(2);
  });

  it("memeriksa segera saat event online setelah status terputus", async () => {
    vi.useFakeTimers();
    const request = respondWith(200, 200);
    render(<StatusHarness />);
    await act(async () => {
      await Promise.resolve();
      await Promise.resolve();
      await Promise.resolve();
    });

    setBrowserOnline(false);
    await act(async () => {
      window.dispatchEvent(new Event("offline"));
      await Promise.resolve();
      await vi.advanceTimersByTimeAsync(1000);
    });
    expect(screen.getByText("offline")).toBeInTheDocument();

    setBrowserOnline(true);
    await act(async () => {
      window.dispatchEvent(new Event("online"));
      await Promise.resolve();
      await Promise.resolve();
      await Promise.resolve();
    });
    expect(screen.getByText("online")).toBeInTheDocument();
    expect(request).toHaveBeenCalledTimes(2);
  });
});
