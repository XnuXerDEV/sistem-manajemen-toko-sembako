import { beforeEach, describe, expect, it, vi } from "vitest";
import { supabase } from "../lib/supabase";
import { fetchOwnProfile, ProfileUnavailableError } from "./profileService";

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

function mockProfileQuery(result: { data: unknown; error: unknown }) {
  const maybeSingle = vi.fn().mockResolvedValue(result);
  const eq = vi.fn(() => ({ maybeSingle }));
  const select = vi.fn(() => ({ eq }));
  (supabase.from as unknown as ReturnType<typeof vi.fn>).mockImplementation(
    () => ({ select }),
  );
  return { select, eq, maybeSingle };
}

beforeEach(() => {
  vi.clearAllMocks();
});

describe("fetchOwnProfile", () => {
  it("mengembalikan profil milik sendiri dari tabel profiles", async () => {
    const { select, eq } = mockProfileQuery({
      data: {
        user_id: "u-1",
        full_name: "Rina Kasir",
        role_code: "CASHIER",
        is_active: true,
      },
      error: null,
    });

    const profile = await fetchOwnProfile("u-1");

    expect(select).toHaveBeenCalledWith("user_id, full_name, role_code, is_active");
    expect(eq).toHaveBeenCalledWith("user_id", "u-1");
    expect(profile).toEqual({
      user_id: "u-1",
      full_name: "Rina Kasir",
      role_code: "CASHIER",
      is_active: true,
    });
  });

  it("melempar ProfileUnavailableError saat baris tidak ada", async () => {
    mockProfileQuery({ data: null, error: null });

    await expect(fetchOwnProfile("tidak-ada")).rejects.toThrow(
      ProfileUnavailableError,
    );
  });

  it("melempar ProfileUnavailableError saat profil tidak aktif", async () => {
    mockProfileQuery({
      data: {
        user_id: "u-2",
        full_name: "Rina Kasir",
        role_code: "CASHIER",
        is_active: false,
      },
      error: null,
    });

    await expect(fetchOwnProfile("u-2")).rejects.toThrow("tidak aktif");
  });

  it("melempar ProfileUnavailableError saat kueri gagal (fail closed)", async () => {
    mockProfileQuery({
      data: null,
      error: { code: "42501", message: "permission denied", details: null, hint: null },
    });

    await expect(fetchOwnProfile("u-3")).rejects.toThrow(
      ProfileUnavailableError,
    );
  });
});
