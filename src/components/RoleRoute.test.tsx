import { render, screen } from "@testing-library/react";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { RoleRoute } from "./RoleRoute";
import { useAuth } from "../auth/useAuth";
import type { AuthContextValue, RoleCode } from "../auth/types";

vi.mock("../auth/useAuth", () => ({ useAuth: vi.fn() }));

const mockedUseAuth = vi.mocked(useAuth);

function authValue(
  overrides: Partial<AuthContextValue> & { role?: RoleCode | null },
): AuthContextValue {
  const { role, ...rest } = overrides;

  return {
    status: "authenticated",
    user:
      role === null
        ? null
        : {
            id: "u-1",
            email: "orang@example.test",
            fullName: "Pengguna Uji",
            role: role ?? "CASHIER",
          },
    unauthenticatedReason: null,
    login: vi.fn().mockResolvedValue(undefined),
    logout: vi.fn().mockResolvedValue(undefined),
    ...rest,
  };
}

function renderAt(path: string, allow: RoleCode[]) {
  return render(
    <MemoryRouter initialEntries={[path]}>
      <Routes>
        <Route
          path="/terlindungi"
          element={
            <RoleRoute allow={allow}>
              <div>isi-halaman</div>
            </RoleRoute>
          }
        />
        <Route path="/login" element={<div>halaman-masuk</div>} />
      </Routes>
    </MemoryRouter>,
  );
}

beforeEach(() => {
  vi.clearAllMocks();
});

describe("RoleRoute", () => {
  it("menampilkan halaman untuk role yang diizinkan", () => {
    mockedUseAuth.mockReturnValue(authValue({ role: "CASHIER" }));

    renderAt("/terlindungi", ["CASHIER", "ADMIN"]);

    expect(screen.getByText("isi-halaman")).toBeInTheDocument();
  });

  it("menolak role yang tidak terdaftar dengan halaman akses ditolak", () => {
    mockedUseAuth.mockReturnValue(authValue({ role: "CASHIER" }));

    renderAt("/terlindungi", ["OWNER", "ADMIN"]);

    expect(screen.getByText(/tidak memiliki akses/i)).toBeInTheDocument();
    expect(screen.getByText(/Pemilik \(OWNER\)/i)).toBeInTheDocument();
    expect(screen.queryByText("isi-halaman")).not.toBeInTheDocument();
  });

  it("mengarahkan pengguna tanpa sesi ke halaman masuk", () => {
    mockedUseAuth.mockReturnValue(authValue({ status: "unauthenticated" }));

    renderAt("/terlindungi", ["OWNER", "ADMIN", "CASHIER"]);

    expect(screen.getByText("halaman-masuk")).toBeInTheDocument();
    expect(screen.queryByText("isi-halaman")).not.toBeInTheDocument();
  });

  it("menampilkan layar pemuatan saat sesi diperiksa", () => {
    mockedUseAuth.mockReturnValue(authValue({ status: "checking" }));

    renderAt("/terlindungi", ["CASHIER"]);

    expect(screen.getByText("Memeriksa sesi...")).toBeInTheDocument();
    expect(screen.queryByText("isi-halaman")).not.toBeInTheDocument();
  });
});
