import { beforeEach, describe, expect, it, vi } from "vitest";
import { supabase } from "../lib/supabase";
import { ensureOnline } from "./statusService";
import {
  forceTakeoverSession,
  getDeviceKey,
  openCashierSession,
  releaseCashierSession,
  validateCashierSession,
} from "./cashierService";

vi.mock("../lib/supabase", () => ({
  supabase: {
    rpc: vi.fn(),
  },
}));

vi.mock("./statusService", () => ({
  ensureOnline: vi.fn(),
}));

const mockedRpc = vi.mocked(supabase.rpc);
const mockedEnsureOnline = vi.mocked(ensureOnline);

beforeEach(() => {
  vi.clearAllMocks();
  mockedEnsureOnline.mockResolvedValue(true);
  mockedRpc.mockResolvedValue({
    data: { ok: true, data: {} },
    error: null,
  } as never);
  vi.spyOn(Storage.prototype, "getItem").mockReturnValue("stored-device-key");
  vi.spyOn(Storage.prototype, "setItem").mockImplementation(() => undefined);
});

describe("cashierService", () => {
  it("open memanggil RPC dengan nama dan parameter yang benar", async () => {
    mockedRpc.mockResolvedValue({
      data: {
        ok: true,
        data: {
          session_id: "s-open",
          epoch: 1,
          status: "ACTIVE",
          started_at: "2026-12-05T00:00:00Z",
          expires_at: "2026-12-06T00:00:00Z",
        },
      },
      error: null,
    } as never);

    await openCashierSession();

    expect(mockedRpc).toHaveBeenCalledWith(
      "cashier_session_open",
      expect.objectContaining({
        p_device_key: "stored-device-key",
        p_device_name: "Browser",
        p_user_agent: navigator.userAgent,
        p_platform: navigator.platform,
      }),
    );
  });

  it.each([
    ["SES01", "Tidak ada sesi kasir aktif untuk pengguna ini."],
    ["SES02", "Sesi kasir tidak lagi menjadi sesi aktif (fencing gagal)."],
    ["SES03", "Sesi kasir telah kedaluwarsa."],
    ["SES04", "Sudah ada sesi kasir aktif milik pengguna lain."],
  ])("open memetakan kode %s ke pesan sesi yang spesifik", async (code, message) => {
    mockedRpc.mockResolvedValue({
      data: null,
      error: { code, message: "RPC error" },
    } as never);

    await expect(openCashierSession()).rejects.toMatchObject({
      code,
      info: { message },
    });
  });

  it("validate memanggil RPC validate tanpa parameter", async () => {
    mockedRpc.mockResolvedValue({
      data: {
        ok: true,
        data: {
          session_id: "s-validate",
          epoch: 2,
          status: "ACTIVE",
          started_at: "2026-12-05T00:00:00Z",
          expires_at: "2026-12-06T00:00:00Z",
        },
      },
      error: null,
    } as never);

    await validateCashierSession();
    expect(mockedRpc).toHaveBeenCalledWith("cashier_session_validate");
  });

  it("release memanggil RPC release tanpa parameter", async () => {
    mockedRpc.mockResolvedValue({
      data: { ok: true, data: {} },
      error: null,
    } as never);

    await releaseCashierSession();
    expect(mockedRpc).toHaveBeenCalledWith("cashier_session_release");
  });

  it("force takeover memanggil RPC dengan alasan dan metadata", async () => {
    mockedRpc.mockResolvedValue({
      data: {
        ok: true,
        data: {
          revoked_session_id: "s-old",
          epoch: 3,
        },
      },
      error: null,
    } as never);

    await expect(forceTakeoverSession("Kasir tidak melepas sesi")).resolves.toEqual({
      revoked_session_id: "s-old",
      epoch: 3,
    });
    expect(mockedRpc).toHaveBeenCalledWith(
      "cashier_session_force_takeover",
      expect.objectContaining({
        p_reason: "Kasir tidak melepas sesi",
        p_device_key: "stored-device-key",
        p_device_name: "Browser",
        p_user_agent: navigator.userAgent,
        p_platform: navigator.platform,
      }),
    );
  });

  it("ensureOnline false mencegah semua RPC", async () => {
    mockedEnsureOnline.mockResolvedValue(false);

    await expect(validateCashierSession()).rejects.toThrow(
      "Tidak terhubung ke server. Periksa internet lalu coba lagi.",
    );
    await expect(openCashierSession()).rejects.toThrow(
      "Tidak terhubung ke server. Periksa internet lalu coba lagi.",
    );
    await expect(releaseCashierSession()).rejects.toThrow(
      "Tidak terhubung ke server. Periksa internet lalu coba lagi.",
    );
    await expect(
      forceTakeoverSession("Alasan"),
    ).rejects.toThrow("Tidak terhubung ke server. Periksa internet lalu coba lagi.");
    expect(mockedRpc).not.toHaveBeenCalled();
  });

  it("fallback UUID dipakai jika localStorage melempar error", () => {
    vi.restoreAllMocks();
    vi.spyOn(Storage.prototype, "getItem").mockImplementation(() => {
      throw new Error("storage unavailable");
    });
    vi.spyOn(Storage.prototype, "setItem").mockImplementation(() => {
      throw new Error("storage unavailable");
    });
    vi.spyOn(crypto, "randomUUID").mockReturnValue(
      "12345678-1234-4234-8234-123456789abc",
    );

    expect(getDeviceKey()).toBe("12345678-1234-4234-8234-123456789abc");
  });
});
