import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { CashierSessionError, forceTakeoverSession } from "../services/cashierService";
import { ensureOnline } from "../services/statusService";
import { reauthenticateWithPassword } from "../services/authService";
import { AdminPage } from "./AdminPage";

vi.mock("../services/cashierService", () => ({
  forceTakeoverSession: vi.fn(),
  CashierSessionError: class CashierSessionError extends Error {
    info: { kind: string; message: string };
    constructor(info: { kind: string; message: string }) {
      super(info.message);
      this.info = info;
    }
  },
}));

vi.mock("../services/statusService", () => ({
  ensureOnline: vi.fn(),
}));

vi.mock("../services/authService", () => ({
  reauthenticateWithPassword: vi.fn(),
}));

const mockedTakeover = vi.mocked(forceTakeoverSession);
const mockedEnsureOnline = vi.mocked(ensureOnline);
const mockedReauthenticate = vi.mocked(reauthenticateWithPassword);

const session = {
  session_id: "session-new",
  epoch: 2,
  status: "ACTIVE",
  started_at: "2026-12-05T00:00:00Z",
  expires_at: "2026-12-06T00:00:00Z",
};

beforeEach(() => {
  vi.clearAllMocks();
  mockedEnsureOnline.mockResolvedValue(true);
  mockedReauthenticate.mockResolvedValue(undefined);
  mockedTakeover.mockResolvedValue(session);
});

async function openAndFillForm(user: ReturnType<typeof userEvent.setup>) {
  await user.click(screen.getByRole("button", { name: "Mulai Force Takeover" }));
  await user.type(
    screen.getByPlaceholderText(
      "Contoh: Kasir pulang tanpa logout / perangkat kasir mengalami crash",
    ),
    "Kasir tidak melepas sesi",
  );
  await user.type(screen.getByLabelText("Password Anda"), "password-uji");
}

describe("AdminPage Force Takeover", () => {
  it("jika re-auth gagal, tidak memanggil RPC dan password dikosongkan", async () => {
    const user = userEvent.setup();
    mockedReauthenticate.mockRejectedValue(new Error("Password salah."));
    render(<AdminPage />);
    await openAndFillForm(user);

    await user.click(
      screen.getByRole("button", { name: "Konfirmasi & Ambil Alih" }),
    );

    expect(await screen.findByText("Password salah.")).toBeInTheDocument();
    expect(mockedTakeover).not.toHaveBeenCalled();
    expect(
      screen.getByLabelText("Password Anda"),
    ).toHaveValue("");
    expect(mockedEnsureOnline.mock.invocationCallOrder[0]).toBeLessThan(
      mockedReauthenticate.mock.invocationCallOrder[0],
    );
  });

  it("cek online, re-auth, lalu memanggil RPC dengan alasan dan membersihkan password", async () => {
    const user = userEvent.setup();
    render(<AdminPage />);
    await openAndFillForm(user);

    await user.click(
      screen.getByRole("button", { name: "Konfirmasi & Ambil Alih" }),
    );

    await waitFor(() => {
      expect(mockedTakeover).toHaveBeenCalledWith("Kasir tidak melepas sesi");
    });
    expect(mockedEnsureOnline.mock.invocationCallOrder[0]).toBeLessThan(
      mockedReauthenticate.mock.invocationCallOrder[0],
    );
    expect(mockedReauthenticate.mock.invocationCallOrder[0]).toBeLessThan(
      mockedTakeover.mock.invocationCallOrder[0],
    );

    await user.click(screen.getByRole("button", { name: "Mulai Force Takeover" }));
    expect(screen.getByLabelText("Password Anda")).toHaveValue("");
  });

  it("menampilkan pesan AUTH3 dan meminta password kembali", async () => {
    const user = userEvent.setup();
    mockedTakeover.mockRejectedValue(
      new CashierSessionError({
        kind: "reauth-required",
        message: "Masukkan ulang password Anda sebelum melakukan Force Takeover.",
      }),
    );
    render(<AdminPage />);
    await openAndFillForm(user);

    await user.click(
      screen.getByRole("button", { name: "Konfirmasi & Ambil Alih" }),
    );

    expect(
      await screen.findByText(
        "Masukkan ulang password Anda sebelum melakukan Force Takeover.",
      ),
    ).toBeInTheDocument();
    expect(screen.getByLabelText("Password Anda")).toHaveValue("");
    expect(screen.getByPlaceholderText(/Kasir pulang tanpa logout/)).toHaveValue(
      "Kasir tidak melepas sesi",
    );
  });

  it("jika ensureOnline false, tidak melakukan re-auth atau RPC", async () => {
    const user = userEvent.setup();
    mockedEnsureOnline.mockResolvedValue(false);
    render(<AdminPage />);
    await openAndFillForm(user);

    await user.click(
      screen.getByRole("button", { name: "Konfirmasi & Ambil Alih" }),
    );

    expect(
      await screen.findByText(
        "Tidak terhubung ke server. Periksa internet lalu coba lagi.",
      ),
    ).toBeInTheDocument();
    expect(mockedReauthenticate).not.toHaveBeenCalled();
    expect(mockedTakeover).not.toHaveBeenCalled();
    expect(screen.getByLabelText("Password Anda")).toHaveValue("");
  });
});
