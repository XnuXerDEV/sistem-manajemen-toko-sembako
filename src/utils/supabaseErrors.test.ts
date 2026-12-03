import { describe, expect, it } from "vitest";
import type { AuthError, PostgrestError } from "@supabase/supabase-js";
import {
  describeRpcError,
  describeSignInError,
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
