import { beforeEach, describe, expect, it, vi } from "vitest";
import type { Session } from "@supabase/supabase-js";
import { supabase } from "../lib/supabase";
import {
  LoginFailedError,
  getExistingSession,
  loginWithPassword,
  reauthenticateWithPassword,
  signOut,
} from "./authService";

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

function makeSession(userId: string, email: string | null): Session {
  return {
    user: { id: userId, email: email ?? undefined },
  } as unknown as Session;
}

beforeEach(() => {
  vi.clearAllMocks();
});

describe("loginWithPassword", () => {
  it("meneruskan email dan kata sandi ke Supabase Auth", async () => {
    const session = makeSession("u-1", "kasir@example.test");
    mockedAuth.signInWithPassword.mockResolvedValue({
      data: { user: null, session },
      error: null,
    } as never);

    const result = await loginWithPassword("kasir@example.test", "rahasia");

    expect(mockedAuth.signInWithPassword).toHaveBeenCalledWith({
      email: "kasir@example.test",
      password: "rahasia",
    });
    expect(result).toBe(session);
  });

  it("melempar LoginFailedError dengan pesan standar bila kredensial salah", async () => {
    mockedAuth.signInWithPassword.mockResolvedValue({
      data: { user: null, session: null },
      error: {
        name: "AuthError",
        code: "invalid_credentials",
        status: 400,
        message: "Invalid login credentials",
      } as never,
    } as never);

    await expect(loginWithPassword("salah@example.test", "pw")).rejects.toThrow(
      LoginFailedError,
    );
    await expect(loginWithPassword("salah@example.test", "pw")).rejects.toMatchObject({
      info: { kind: "invalid-credentials", message: "Email atau kata sandi salah." },
    });
  });

  it("melempar LoginFailedError bila sesi tidak diterima", async () => {
    mockedAuth.signInWithPassword.mockResolvedValue({
      data: { user: null, session: null },
      error: null,
    } as never);

    await expect(loginWithPassword("kasir@example.test", "pw")).rejects.toMatchObject({
      info: { kind: "unexpected" },
    });
  });
});

describe("getExistingSession", () => {
  it("mengembalikan sesi yang tersimpan", async () => {
    const session = makeSession("u-1", "kasir@example.test");
    mockedAuth.getSession.mockResolvedValue({
      data: { session },
      error: null,
    } as never);

    await expect(getExistingSession()).resolves.toBe(session);
  });

  it("mengembalikan null saat tidak ada sesi atau gagal baca", async () => {
    mockedAuth.getSession.mockResolvedValue({
      data: { session: null },
      error: null,
    } as never);
    await expect(getExistingSession()).resolves.toBeNull();

    mockedAuth.getSession.mockResolvedValue({
      data: { session: null },
      error: { name: "AuthError", message: "storage unavailable" } as never,
    } as never);
    await expect(getExistingSession()).resolves.toBeNull();
  });
});

describe("reauthenticateWithPassword", () => {
  it("mengambil email dari sesi aktif dan melakukan sign-in ulang", async () => {
    mockedAuth.getSession.mockResolvedValue({
      data: { session: makeSession("u-1", "admin@example.test") },
      error: null,
    } as never);
    mockedAuth.signInWithPassword.mockResolvedValue({
      data: { user: null, session: makeSession("u-1", "admin@example.test") },
      error: null,
    } as never);

    await reauthenticateWithPassword("password-baru");

    expect(mockedAuth.signInWithPassword).toHaveBeenCalledWith({
      email: "admin@example.test",
      password: "password-baru",
    });
  });

  it("melempar Password salah jika re-auth gagal", async () => {
    mockedAuth.getSession.mockResolvedValue({
      data: { session: makeSession("u-1", "admin@example.test") },
      error: null,
    } as never);
    mockedAuth.signInWithPassword.mockResolvedValue({
      data: { user: null, session: null },
      error: { name: "AuthError", message: "Invalid login credentials" } as never,
    } as never);

    await expect(reauthenticateWithPassword("salah")).rejects.toThrow(
      "Password salah.",
    );
  });
});

describe("signOut", () => {
  it("meneruskan permintaan keluar ke Supabase Auth", async () => {
    mockedAuth.signOut.mockResolvedValue({ error: null } as never);

    await signOut();

    expect(mockedAuth.signOut).toHaveBeenCalledTimes(1);
  });
});
