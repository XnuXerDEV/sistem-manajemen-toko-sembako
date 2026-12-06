import { describe, expect, it } from "vitest";
import type { AuthError, PostgrestError } from "@supabase/supabase-js";
import {
  describeRpcError,
  describeSignInError,
  unwrapRpcResult,
} from "./supabaseErrors";

function makeAuthError(
  overrides: Partial<AuthError> & { message: string },
): AuthError {
  return {
    code: undefined,
    status: undefined,
    name: "AuthError",
    ...overrides,
  } as AuthError;
}

function makeRpcError(
  overrides: Partial<PostgrestError> & { message: string },
): PostgrestError {
  return {
    code: null,
    details: null,
    hint: null,
    ...overrides,
  } as PostgrestError;
}

describe("describeSignInError", () => {
  it("memetakan kredensial salah ke pesan standar", () => {
    const info = describeSignInError(
      makeAuthError({ code: "invalid_credentials", message: "Invalid login credentials" }),
    );

    expect(info.kind).toBe("invalid-credentials");
    expect(info.message).toBe("Email atau kata sandi salah.");
  });

  it("memetakan email belum dikonfirmasi", () => {
    const info = describeSignInError(
      makeAuthError({ code: "email_not_confirmed", message: "Email not confirmed" }),
    );

    expect(info.kind).toBe("email-not-confirmed");
  });

  it("memetakan akun dinonaktifkan", () => {
    const info = describeSignInError(
      makeAuthError({ code: "user_banned", message: "User is banned" }),
    );

    expect(info.kind).toBe("account-disabled");
  });

  it("memetakan batas laju permintaan", () => {
    const info = describeSignInError(
      makeAuthError({ code: "over_request_rate_limit", message: "Too many requests" }),
    );

    expect(info.kind).toBe("rate-limited");
  });

  it("mendeteksi galat jaringan dari pesan", () => {
    const info = describeSignInError(
      makeAuthError({ code: "unexpected_failure", message: "TypeError: fetch failed" }),
    );

    expect(info.kind).toBe("network");
  });

  it("memetakan galat tak dikenal ke unexpected beserta pesan asli", () => {
    const info = describeSignInError(
      makeAuthError({ code: "some_new_code", message: "Hal baru terjadi" }),
    );

    expect(info.kind).toBe("unexpected");
    expect(info.message).toContain("Hal baru terjadi");
  });
});

describe("describeRpcError", () => {
  it("memetakan AUTH1 ke galat sesi", () => {
    const info = describeRpcError(makeRpcError({ code: "AUTH1", message: "Profil tidak aktif" }));

    expect(info?.kind).toBe("session-invalid");
    expect(info?.message).toContain("masuk kembali");
  });

  it("memetakan AUTH2 ke galat izin", () => {
    const info = describeRpcError(makeRpcError({ code: "AUTH2", message: "Role tidak diizinkan" }));

    expect(info?.kind).toBe("forbidden");
  });

  it("memetakan AUTH3 ke permintaan autentikasi ulang", () => {
    const info = describeRpcError(
      makeRpcError({ code: "AUTH3", message: "Re-auth required" }),
    );

    expect(info?.kind).toBe("reauth-required");
    expect(info?.message).toBe(
      "Masukkan ulang password Anda sebelum melakukan Force Takeover.",
    );
  });

  it("memetakan kode sesi kasir SES01-SES04", () => {
    expect(describeRpcError(makeRpcError({ code: "SES01", message: "x" }))?.kind).toBe(
      "cashier-session-conflict",
    );
    expect(describeRpcError(makeRpcError({ code: "SES02", message: "x" }))?.kind).toBe(
      "cashier-session-conflict",
    );
    expect(describeRpcError(makeRpcError({ code: "SES03", message: "x" }))?.kind).toBe(
      "cashier-session-expired",
    );
    expect(describeRpcError(makeRpcError({ code: "SES04", message: "x" }))?.kind).toBe(
      "cashier-session-conflict",
    );
  });

  it("mengembalikan null untuk kode yang tidak dikenal", () => {
    expect(
      describeRpcError(makeRpcError({ code: "PGRST116", message: "no rows" })),
    ).toBeNull();
    expect(
      describeRpcError(makeRpcError({ code: "42501", message: "permission denied" })),
    ).toBeNull();
  });
});



describe("unwrapRpcResult", () => {
  it("mengembalikan data untuk respons sukses {ok: true}", () => {
    const result = unwrapRpcResult({
      ok: true,
      data: { session_id: "abc-123", epoch: 1 },
    });

    expect(result.ok).toBe(true);
    if (result.ok) {
      expect(result.data).toEqual({ session_id: "abc-123", epoch: 1 });
    }
  });

  it("mengembalikan error untuk respons penolakan domain {ok: false, AUTH1}", () => {
    const result = unwrapRpcResult({
      ok: false,
      error: { code: "AUTH1", message: "Profil tidak aktif" },
    });

    expect(result.ok).toBe(false);
    if (!result.ok) {
      expect(result.error.kind).toBe("session-invalid");
      expect(result.error.message).toContain("masuk kembali");
    }
  });

  it("mengembalikan error untuk AUTH2", () => {
    const result = unwrapRpcResult({
      ok: false,
      error: { code: "AUTH2", message: "Role tidak diizinkan" },
    });

    expect(result.ok).toBe(false);
    if (!result.ok) {
      expect(result.error.kind).toBe("forbidden");
    }
  });

  it("mengembalikan error untuk SES01-SES04", () => {
    const r1 = unwrapRpcResult({
      ok: false,
      error: { code: "SES01", message: "Tidak ada sesi" },
    });
    expect(r1.ok).toBe(false);
    if (!r1.ok) expect(r1.error.kind).toBe("cashier-session-conflict");

    const r2 = unwrapRpcResult({
      ok: false,
      error: { code: "SES02", message: "Fencing gagal" },
    });
    expect(r2.ok).toBe(false);
    if (!r2.ok) expect(r2.error.kind).toBe("cashier-session-conflict");

    const r3 = unwrapRpcResult({
      ok: false,
      error: { code: "SES03", message: "Kedaluwarsa" },
    });
    expect(r3.ok).toBe(false);
    if (!r3.ok) expect(r3.error.kind).toBe("cashier-session-expired");

    const r4 = unwrapRpcResult({
      ok: false,
      error: { code: "SES04", message: "Sesi aktif lain" },
    });
    expect(r4.ok).toBe(false);
    if (!r4.ok) expect(r4.error.kind).toBe("cashier-session-conflict");
  });

  it("mengembalikan unexpected untuk kode error yang tidak dikenal", () => {
    const result = unwrapRpcResult({
      ok: false,
      error: { code: "UNKNOWN_CODE", message: "Aneh" },
    });

    expect(result.ok).toBe(false);
    if (!result.ok) {
      expect(result.error.kind).toBe("unexpected");
      expect(result.error.message).toContain("Aneh");
    }
  });

  it("memperlakukan bentuk respons lama (tanpa properti ok) sebagai galat unexpected", () => {
    const result = unwrapRpcResult({ session_id: "legacy-123" });

    expect(result.ok).toBe(false);
    if (!result.ok) {
      expect(result.error.kind).toBe("unexpected");
      expect(result.error.message).toContain("properti 'ok' tidak ditemukan");
    }
  });

  it("mengembalikan galat unexpected untuk respons null", () => {
    const result = unwrapRpcResult(null);

    expect(result.ok).toBe(false);
    if (!result.ok) {
      expect(result.error.kind).toBe("unexpected");
      expect(result.error.message).toContain("properti 'ok' tidak ditemukan");
    }
  });

  it("mengembalikan galat unexpected untuk respons objek kosong {}", () => {
    const result = unwrapRpcResult({});

    expect(result.ok).toBe(false);
    if (!result.ok) {
      expect(result.error.kind).toBe("unexpected");
      expect(result.error.message).toContain("properti 'ok' tidak ditemukan");
    }
  });

  it("memetakan pesan error dari respons penolakan domain", () => {
    const result = unwrapRpcResult({
      ok: false,
      error: { code: "IDE01", message: "Hash tidak cocok" },
    });

    expect(result.ok).toBe(false);
    if (!result.ok) {
      expect(result.error.kind).toBe("unexpected");
      expect(result.error.message).toContain("Hash tidak cocok");
    }
  });
});
