import { fireEvent, render, screen } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { LoginPage } from "./LoginPage";
import { useAuth } from "../auth/useAuth";

vi.mock("../auth/useAuth", () => ({
  useAuth: vi.fn(),
}));

const mockedUseAuth = vi.mocked(useAuth);

beforeEach(() => {
  vi.clearAllMocks();
  mockedUseAuth.mockReturnValue({
    status: "unauthenticated",
    user: null,
    unauthenticatedReason: null,
    login: vi.fn().mockResolvedValue(undefined),
    logout: vi.fn().mockResolvedValue(undefined),
  });
});

describe("LoginPage", () => {
  it("mode PIN tidak memanggil login dan tidak menulis storage", () => {
    const setItem = vi.spyOn(Storage.prototype, "setItem");
    const login = vi.fn();
    mockedUseAuth.mockReturnValue({
      status: "unauthenticated",
      user: null,
      unauthenticatedReason: null,
      login,
      logout: vi.fn(),
    });

    render(<LoginPage />);
    fireEvent.click(screen.getByRole("button", { name: "PIN" }));
    fireEvent.click(screen.getByRole("button", { name: "Masuk" }));

    expect(login).not.toHaveBeenCalled();
    expect(setItem).not.toHaveBeenCalled();
    expect(
      screen.getByText("Login PIN sedang dalam pengembangan (menunggu Edge Function)."),
    ).toBeInTheDocument();
  });

  it("login email dan password memanggil loginWithPassword melalui context login", async () => {
    const login = vi.fn().mockResolvedValue(undefined);
    mockedUseAuth.mockReturnValue({
      status: "unauthenticated",
      user: null,
      unauthenticatedReason: null,
      login,
      logout: vi.fn(),
    });

    render(<LoginPage />);
    fireEvent.change(screen.getByLabelText("Email"), {
      target: { value: "kasir@example.test" },
    });
    fireEvent.change(screen.getByLabelText("Password"), {
      target: { value: "rahasia" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Masuk" }));

    expect(login).toHaveBeenCalledWith("kasir@example.test", "rahasia");
  });

  it("menampilkan pesan error dalam Bahasa Indonesia", async () => {
    mockedUseAuth.mockReturnValue({
      status: "unauthenticated",
      user: null,
      unauthenticatedReason: null,
      login: vi.fn().mockRejectedValue(new Error("network")),
      logout: vi.fn(),
    });

    render(<LoginPage />);
    fireEvent.change(screen.getByLabelText("Email"), {
      target: { value: "kasir@example.test" },
    });
    fireEvent.change(screen.getByLabelText("Password"), {
      target: { value: "rahasia" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Masuk" }));

    expect(
      await screen.findByText("Terjadi kesalahan sistem saat mencoba masuk."),
    ).toBeInTheDocument();
  });
});
