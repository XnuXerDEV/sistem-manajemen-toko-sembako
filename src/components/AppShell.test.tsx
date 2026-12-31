import { render, screen } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { MemoryRouter, Outlet, Route, Routes } from "react-router-dom";
import { AppShell } from "./AppShell";
import { useAuth } from "../auth/useAuth";
import type { RoleCode } from "../auth/types";

vi.mock("../auth/useAuth", () => ({ useAuth: vi.fn() }));

const mockedUseAuth = vi.mocked(useAuth);

function renderShell(role: RoleCode) {
  mockedUseAuth.mockReturnValue({
    status: "authenticated",
    user: {
      id: "user-1",
      email: "user@example.test",
      fullName: "Pengguna Uji",
      role,
    },
    unauthenticatedReason: null,
    login: vi.fn(),
    logout: vi.fn(),
  });

  return render(
    <MemoryRouter>
      <Routes>
        <Route element={<AppShell />}>
          <Route index element={<Outlet />} />
        </Route>
      </Routes>
    </MemoryRouter>,
  );
}

beforeEach(() => {
  vi.clearAllMocks();
});

describe("AppShell", () => {
  it("membatasi menu kasir dan menyediakan navigasi bawah", () => {
    renderShell("CASHIER");

    expect(screen.getAllByRole("link", { name: "Kasir" })).toHaveLength(2);
    expect(screen.getByRole("navigation", { name: "Navigasi kasir" })).toBeVisible();
    expect(screen.queryByRole("link", { name: "Produk" })).not.toBeInTheDocument();
    expect(screen.queryByRole("link", { name: "Supplier" })).not.toBeInTheDocument();
    expect(screen.getAllByRole("link", { name: "Pelanggan" })).toHaveLength(2);
    expect(screen.getAllByRole("link", { name: "Kas" })).toHaveLength(2);
    expect(screen.getAllByRole("link", { name: "Piutang" })).toHaveLength(2);
    expect(screen.getAllByRole("link", { name: "Atur PIN" })).toHaveLength(2);
    expect(
      screen.queryByRole("link", { name: "Harga Khusus" }),
    ).not.toBeInTheDocument();
    expect(
      screen.queryByRole("link", { name: "Keuangan" }),
    ).not.toBeInTheDocument();
  });

  it("menyediakan menu master data hanya untuk ADMIN/OWNER", () => {
    renderShell("ADMIN");

    expect(screen.getByRole("link", { name: "Produk" })).toBeVisible();
    expect(screen.getByRole("link", { name: "Supplier" })).toBeVisible();
    expect(screen.getByRole("link", { name: "Pelanggan" })).toBeVisible();
    expect(screen.getByRole("link", { name: "Keuangan" })).toBeVisible();
    expect(
      screen.queryByRole("link", { name: "Harga Khusus" }),
    ).not.toBeInTheDocument();
  });

  it("menampilkan menu Keuangan untuk OWNER", () => {
    renderShell("OWNER");

    expect(screen.getByRole("link", { name: "Keuangan" })).toBeVisible();
  });
});
