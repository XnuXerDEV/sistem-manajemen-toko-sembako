import { act, render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { useEffect } from "react";
import type { Session } from "@supabase/supabase-js";
import { supabase } from "../lib/supabase";
import { AuthProvider } from "./AuthProvider";
import { useAuth } from "./useAuth";

vi.mock("../lib/supabase", () => ({
  supabase: {
    auth: {
      signInWithPassword: vi.fn(),
      signOut: vi.fn(),
      getSession: vi.fn(),
      onAuthStateChange: vi.fn(),
    },
    from: vi.fn(),
  },
}));

const mockedAuth = vi.mocked(supabase.auth);
const mockedFrom = supabase.from as unknown as ReturnType<typeof vi.fn>;

type ProfileResult = { data: unknown; error: unknown };

function makeSession(userId: string, email: string | null): Session {
  return {
    user: { id: userId, email: email ?? undefined },
  } as unknown as Session;
}

function profileResult(
  userId: string,
  fullName: string,
  roleCode: string,
): ProfileResult {
  return {
    data: {
      user_id: userId,
      full_name: fullName,
      role_code: roleCode,
      is_active: true,
    },
    error: null,
  };
}

function mockProfileFetch(maybeSingle: ReturnType<typeof vi.fn>) {
  const eq = vi.fn(() => ({ maybeSingle }));
  const select = vi.fn(() => ({ eq }));
  mockedFrom.mockImplementation(() => ({ select }));
}

function mockProfileQueue(results: ProfileResult[]) {
  const maybeSingle = vi.fn();
  for (const result of results) {
    maybeSingle.mockResolvedValueOnce(result);
  }
  mockProfileFetch(maybeSingle);
  return maybeSingle;
}

function deferred<T>() {
  let resolve!: (value: T) => void;
  let reject!: (reason?: unknown) => void;
  const promise = new Promise<T>((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

let authEventHandler: ((event: string, session: Session | null) => void) | null =
  null;

function emitAuthEvent(event: string, session: Session | null) {
  authEventHandler?.(event, session);
}

function Probe() {
  const auth = useAuth();

  return (
    <div>
      <div data-testid="status">{auth.status}</div>
      <div data-testid="user">
        {auth.user ? `${auth.user.fullName}:${auth.user.role}` : "null"}
      </div>
      <div data-testid="reason">
        {auth.unauthenticatedReason === null
          ? "null"
          : auth.unauthenticatedReason}
      </div>
      <button
        type="button"
        onClick={() => {
          auth.login("kasir@example.test", "pw").catch(() => {});
        }}
      >
        login
      </button>
      <button type="button" onClick={() => void auth.logout()}>
        logout
      </button>
    </div>
  );
}

function renderProvider() {
  return render(
    <AuthProvider>
      <Probe />
    </AuthProvider>,
  );
}

beforeEach(() => {
  vi.clearAllMocks();
  authEventHandler = null;
  mockedAuth.onAuthStateChange.mockImplementation((handler) => {
    authEventHandler = handler as unknown as typeof authEventHandler;
    return {
      data: {
        subscription: { unsubscribe: vi.fn() },
      },
    } as never;
  });
});

describe("AuthProvider", () => {
  it("memulihkan sesi dan profil saat halaman dimuat ulang", async () => {
    mockedAuth.getSession.mockResolvedValue({
      data: { session: makeSession("u-1", "kasir@example.test") },
      error: null,
    } as never);
    mockProfileQueue([profileResult("u-1", "Rina Kasir", "CASHIER")]);

    renderProvider();

    await waitFor(() => {
      expect(screen.getByTestId("status")).toHaveTextContent("authenticated");
    });
    expect(screen.getByTestId("user")).toHaveTextContent("Rina Kasir:CASHIER");
    expect(screen.getByTestId("reason")).toHaveTextContent("null");
  });

  it("berstatus tanpa sesi (alasan null) saat tidak ada sesi tersimpan", async () => {
    mockedAuth.getSession.mockResolvedValue({
      data: { session: null },
      error: null,
    } as never);

    renderProvider();

    await waitFor(() => {
      expect(screen.getByTestId("status")).toHaveTextContent("unauthenticated");
    });
    expect(screen.getByTestId("reason")).toHaveTextContent("null");
  });

  it("hanya mengambil profil sekali untuk sesi pengguna yang sama", async () => {
    const session = makeSession("u-1", "kasir@example.test");
    mockedAuth.getSession.mockResolvedValue({
      data: { session },
      error: null,
    } as never);
    const maybeSingle = mockProfileQueue([
      profileResult("u-1", "Rina Kasir", "CASHIER"),
    ]);

    renderProvider();
    await waitFor(() => {
      expect(screen.getByTestId("status")).toHaveTextContent("authenticated");
    });

    act(() => {
      emitAuthEvent("INITIAL_SESSION", session);
      emitAuthEvent("TOKEN_REFRESHED", session);
    });

    expect(maybeSingle).toHaveBeenCalledTimes(1);
    expect(screen.getByTestId("user")).toHaveTextContent("Rina Kasir:CASHIER");
  });

  it("SIGNED_IN untuk pengguna yang sama tidak me-remount rute terautentikasi", async () => {
    const session = makeSession("u-1", "kasir@example.test");
    mockedAuth.getSession.mockResolvedValue({
      data: { session },
      error: null,
    } as never);
    const maybeSingle = mockProfileQueue([
      profileResult("u-1", "Rina Kasir", "CASHIER"),
    ]);
    const mount = vi.fn();

    function AuthenticatedRoute() {
      const { status } = useAuth();
      if (status !== "authenticated") return <div>Memeriksa sesi...</div>;
      return <MountedPage mount={mount} />;
    }

    function MountedPage({ mount: onMount }: { mount: () => void }) {
      useEffect(() => {
        onMount();
      }, [onMount]);
      return <div>Halaman admin tetap aktif</div>;
    }

    render(
      <AuthProvider>
        <AuthenticatedRoute />
      </AuthProvider>,
    );

    await screen.findByText("Halaman admin tetap aktif");
    await waitFor(() => expect(mount).toHaveBeenCalledTimes(1));

    await act(async () => {
      emitAuthEvent("SIGNED_IN", session);
    });

    await waitFor(() => {
      expect(screen.getByText("Halaman admin tetap aktif")).toBeInTheDocument();
      expect(mount).toHaveBeenCalledTimes(1);
      expect(maybeSingle).toHaveBeenCalledTimes(1);
    });
  });

  it("mengakhiri sesi dengan alasan profile-unavailable saat profil gagal diverifikasi", async () => {
    mockedAuth.getSession.mockResolvedValue({
      data: { session: makeSession("u-1", "kasir@example.test") },
      error: null,
    } as never);
    const maybeSingle = mockProfileQueue([{ data: null, error: null }]);

    renderProvider();

    await waitFor(() => {
      expect(screen.getByTestId("status")).toHaveTextContent("unauthenticated");
    });
    expect(screen.getByTestId("reason")).toHaveTextContent("profile-unavailable");
    expect(maybeSingle).toHaveBeenCalledTimes(1);
    expect(mockedAuth.signOut).toHaveBeenCalledTimes(1);
  });

  it("profil pengguna lama yang terlambat tidak menimpa sesi pengguna baru", async () => {
    const sessionA = makeSession("u-a", "andi@example.test");
    const sessionB = makeSession("u-b", "budi@example.test");
    mockedAuth.getSession.mockResolvedValue({
      data: { session: null },
      error: null,
    } as never);

    const slowProfileA = deferred<ProfileResult>();
    const maybeSingle = vi
      .fn()
      .mockImplementationOnce(() => slowProfileA.promise)
      .mockResolvedValueOnce(profileResult("u-b", "Budi Admin", "ADMIN"));
    mockProfileFetch(maybeSingle);

    renderProvider();
    await waitFor(() => {
      expect(screen.getByTestId("status")).toHaveTextContent("unauthenticated");
    });

    act(() => {
      emitAuthEvent("SIGNED_IN", sessionA);
    });
    act(() => {
      emitAuthEvent("SIGNED_IN", sessionB);
    });

    await waitFor(() => {
      expect(screen.getByTestId("user")).toHaveTextContent("Budi Admin:ADMIN");
    });

    await act(async () => {
      slowProfileA.resolve(profileResult("u-a", "Andi Kasir", "CASHIER"));
    });

    expect(screen.getByTestId("status")).toHaveTextContent("authenticated");
    expect(screen.getByTestId("user")).toHaveTextContent("Budi Admin:ADMIN");
    expect(maybeSingle).toHaveBeenCalledTimes(2);
  });

  it("kegagalan profil pengguna lama tidak mengakhiri sesi pengguna baru", async () => {
    const sessionA = makeSession("u-a", "andi@example.test");
    const sessionB = makeSession("u-b", "budi@example.test");
    mockedAuth.getSession.mockResolvedValue({
      data: { session: null },
      error: null,
    } as never);

    const slowProfileA = deferred<ProfileResult>();
    const maybeSingle = vi
      .fn()
      .mockImplementationOnce(() => slowProfileA.promise)
      .mockResolvedValueOnce(profileResult("u-b", "Budi Admin", "ADMIN"));
    mockProfileFetch(maybeSingle);

    renderProvider();
    await waitFor(() => {
      expect(screen.getByTestId("status")).toHaveTextContent("unauthenticated");
    });

    act(() => {
      emitAuthEvent("SIGNED_IN", sessionA);
    });
    act(() => {
      emitAuthEvent("SIGNED_IN", sessionB);
    });

    await waitFor(() => {
      expect(screen.getByTestId("user")).toHaveTextContent("Budi Admin:ADMIN");
    });

    await act(async () => {
      slowProfileA.reject(new Error("jaringan terputus"));
    });

    expect(screen.getByTestId("status")).toHaveTextContent("authenticated");
    expect(screen.getByTestId("user")).toHaveTextContent("Budi Admin:ADMIN");
    expect(mockedAuth.signOut).not.toHaveBeenCalled();
  });

  it("memetakan SIGNED_OUT dari luar menjadi sesi berakhir", async () => {
    mockedAuth.getSession.mockResolvedValue({
      data: { session: makeSession("u-1", "kasir@example.test") },
      error: null,
    } as never);
    mockProfileQueue([profileResult("u-1", "Rina Kasir", "CASHIER")]);

    renderProvider();

    await waitFor(() => {
      expect(screen.getByTestId("status")).toHaveTextContent("authenticated");
    });

    act(() => {
      emitAuthEvent("SIGNED_OUT", null);
    });

    expect(screen.getByTestId("status")).toHaveTextContent("unauthenticated");
    expect(screen.getByTestId("reason")).toHaveTextContent("session-expired");
  });

  it("menyelesaikan login dan memuat profil", async () => {
    mockedAuth.getSession.mockResolvedValue({
      data: { session: null },
      error: null,
    } as never);
    mockedAuth.signInWithPassword.mockResolvedValue({
      data: { user: null, session: makeSession("u-1", "kasir@example.test") },
      error: null,
    } as never);
    mockProfileQueue([profileResult("u-1", "Rina Kasir", "CASHIER")]);

    renderProvider();
    await waitFor(() => {
      expect(screen.getByTestId("status")).toHaveTextContent("unauthenticated");
    });

    await userEvent.click(screen.getByRole("button", { name: "login" }));

    await waitFor(() => {
      expect(screen.getByTestId("status")).toHaveTextContent("authenticated");
    });
    expect(screen.getByTestId("user")).toHaveTextContent("Rina Kasir:CASHIER");
    expect(mockedAuth.signInWithPassword).toHaveBeenCalledWith({
      email: "kasir@example.test",
      password: "pw",
    });
  });

  it("mencatat logout pengguna sebagai logged-out", async () => {
    mockedAuth.getSession.mockResolvedValue({
      data: { session: makeSession("u-1", "kasir@example.test") },
      error: null,
    } as never);
    mockProfileQueue([profileResult("u-1", "Rina Kasir", "CASHIER")]);
    mockedAuth.signOut.mockResolvedValue({ error: null } as never);

    renderProvider();
    await waitFor(() => {
      expect(screen.getByTestId("status")).toHaveTextContent("authenticated");
    });

    await userEvent.click(screen.getByRole("button", { name: "logout" }));

    await waitFor(() => {
      expect(screen.getByTestId("reason")).toHaveTextContent("logged-out");
    });
    expect(mockedAuth.signOut).toHaveBeenCalledTimes(1);
  });
});
