import { fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { MemoryRouter } from "react-router-dom";
import { AturPinPage } from "./AturPinPage";
import { ResetPinPage } from "./ResetPinPage";

const mocks = vi.hoisted(() => ({
  useAuth: vi.fn(),
  pinStatus: vi.fn(),
  pinSet: vi.fn(),
  pinResetForUser: vi.fn(),
  reauthenticateWithPassword: vi.fn(),
  order: vi.fn(),
  select: vi.fn(),
}));

vi.mock("../auth/useAuth", () => ({ useAuth: mocks.useAuth }));
vi.mock("../services/approvalService", () => ({
  ApprovalServiceError: class ApprovalServiceError extends Error {
    code?: string;
    details?: Record<string, unknown>;
    constructor(message: string, code?: string, details?: Record<string, unknown>) {
      super(message);
      this.code = code;
      this.details = details;
    }
  },
  pinStatus: mocks.pinStatus,
  pinSet: mocks.pinSet,
  pinResetForUser: mocks.pinResetForUser,
}));
vi.mock("../services/authService", () => ({
  reauthenticateWithPassword: mocks.reauthenticateWithPassword,
}));
vi.mock("../lib/supabase", () => ({
  supabase: {
    from: () => ({
      select: (...args: unknown[]) => {
        mocks.select(...args);
        return {
          order: (...orderArgs: unknown[]) => {
            mocks.order(...orderArgs);
            return mocks.order.mock.results.at(-1)?.value;
          },
        };
      },
    }),
  },
}));

beforeEach(() => {
  vi.clearAllMocks();
  mocks.useAuth.mockReturnValue({
    status: "authenticated",
    user: { id: "u-1", fullName: "Bu Sri", role: "OWNER" },
  });
  mocks.reauthenticateWithPassword.mockResolvedValue(undefined);
});

describe("AturPinPage", () => {
  it("PIN pertama: verifikasi password dulu lalu buat PIN dan muat ulang status", async () => {
    mocks.pinStatus
      .mockResolvedValueOnce({
        hasPin: false,
        locked: false,
        lockedSecondsRemaining: 0,
        pinUpdatedAt: null,
      })
      .mockResolvedValueOnce({
        hasPin: true,
        locked: false,
        lockedSecondsRemaining: 0,
        pinUpdatedAt: "2026-12-17T03:00:00Z",
      });
    mocks.pinSet.mockResolvedValue({ hasPin: true, pinUpdatedAt: "2026-12-17T03:00:00Z" });
    render(
      <MemoryRouter>
        <AturPinPage />
      </MemoryRouter>,
    );

    expect(await screen.findByText("Belum ada PIN")).toBeInTheDocument();
    // Langkah pertama adalah verifikasi password, bukan langsung PIN.
    expect(screen.getByLabelText("Password akun")).toBeInTheDocument();
    expect(screen.queryByLabelText("PIN baru")).not.toBeInTheDocument();

    fireEvent.change(screen.getByLabelText("Password akun"), {
      target: { value: "rahasia-akun" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Verifikasi Password" }));
    await waitFor(() =>
      expect(mocks.reauthenticateWithPassword).toHaveBeenCalledWith("rahasia-akun"),
    );

    fireEvent.change(await screen.findByLabelText("PIN baru"), {
      target: { value: "468135" },
    });
    fireEvent.change(screen.getByLabelText("Konfirmasi PIN baru"), {
      target: { value: "468135" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Buat PIN" }));

    await waitFor(() =>
      expect(mocks.pinSet).toHaveBeenCalledWith({
        newPin: "468135",
        currentPin: null,
      }),
    );
    expect(await screen.findByText("PIN berhasil disimpan.")).toBeInTheDocument();
    expect(await screen.findByText(/PIN aktif sejak/)).toBeInTheDocument();
    expect(screen.getByLabelText("PIN saat ini")).toBeInTheDocument();
  });

  it("ganti PIN: validasi klien trivial/cocok lalu pesan server", async () => {
    mocks.pinStatus.mockResolvedValue({
      hasPin: true,
      locked: false,
      lockedSecondsRemaining: 0,
      pinUpdatedAt: "2026-12-16T03:00:00Z",
    });
    const { ApprovalServiceError } = await import("../services/approvalService");
    mocks.pinSet.mockRejectedValueOnce(
      new ApprovalServiceError("PIN saat ini tidak benar.", "MD02", { attempts: 1 }),
    );
    render(
      <MemoryRouter>
        <AturPinPage />
      </MemoryRouter>,
    );

    await screen.findByLabelText("PIN saat ini");
    fireEvent.change(screen.getByLabelText("PIN saat ini"), { target: { value: "204681" } });
    fireEvent.change(screen.getByLabelText("PIN baru"), { target: { value: "123123" } });
    fireEvent.change(screen.getByLabelText("Konfirmasi PIN baru"), { target: { value: "123123" } });
    fireEvent.click(screen.getByRole("button", { name: "Ganti PIN" }));
    expect(await screen.findByText("PIN terlalu mudah ditebak.")).toBeInTheDocument();
    expect(mocks.pinSet).not.toHaveBeenCalled();

    fireEvent.change(screen.getByLabelText("PIN baru"), { target: { value: "468135" } });
    fireEvent.change(screen.getByLabelText("Konfirmasi PIN baru"), { target: { value: "468136" } });
    fireEvent.click(screen.getByRole("button", { name: "Ganti PIN" }));
    expect(await screen.findByText("Konfirmasi PIN tidak cocok.")).toBeInTheDocument();
    expect(mocks.pinSet).not.toHaveBeenCalled();

    fireEvent.change(screen.getByLabelText("PIN saat ini"), { target: { value: "204681" } });
    fireEvent.change(screen.getByLabelText("PIN baru"), { target: { value: "468135" } });
    fireEvent.change(screen.getByLabelText("Konfirmasi PIN baru"), { target: { value: "468135" } });
    fireEvent.click(screen.getByRole("button", { name: "Ganti PIN" }));
    await waitFor(() =>
      expect(mocks.pinSet).toHaveBeenCalledWith({
        newPin: "468135",
        currentPin: "204681",
      }),
    );
    expect(await screen.findByText("PIN saat ini tidak benar.")).toBeInTheDocument();
    // PIN dibersihkan dari input setelah dikirim.
    expect(screen.getByLabelText("PIN saat ini")).toHaveValue("");
    expect(screen.getByLabelText("PIN baru")).toHaveValue("");
  });

  it("AUTH3 dari server meminta verifikasi password lalu lanjut", async () => {
    mocks.pinStatus.mockResolvedValue({
      hasPin: true,
      locked: false,
      lockedSecondsRemaining: 0,
      pinUpdatedAt: "2026-12-16T03:00:00Z",
    });
    const { ApprovalServiceError } = await import("../services/approvalService");
    mocks.pinSet.mockRejectedValueOnce(
      new ApprovalServiceError(
        "Masukkan ulang password Anda sebelum membuat atau mengganti PIN.",
        "AUTH3",
        { required_max_age_seconds: 300 },
      ),
    );
    render(
      <MemoryRouter>
        <AturPinPage />
      </MemoryRouter>,
    );
    await screen.findByLabelText("PIN saat ini");
    fireEvent.change(screen.getByLabelText("PIN saat ini"), { target: { value: "204681" } });
    fireEvent.change(screen.getByLabelText("PIN baru"), { target: { value: "468135" } });
    fireEvent.change(screen.getByLabelText("Konfirmasi PIN baru"), { target: { value: "468135" } });
    fireEvent.click(screen.getByRole("button", { name: "Ganti PIN" }));

    expect(
      await screen.findByText(
        "Masukkan ulang password Anda sebelum membuat atau mengganti PIN.",
      ),
    ).toBeInTheDocument();
    expect(screen.getByLabelText("Password akun")).toBeInTheDocument();
  });

  it("menampilkan status terkunci dengan hitung mundur", async () => {
    mocks.pinStatus.mockResolvedValue({
      hasPin: true,
      locked: true,
      lockedSecondsRemaining: 45,
      pinUpdatedAt: "2026-12-16T03:00:00Z",
    });
    render(
      <MemoryRouter>
        <AturPinPage />
      </MemoryRouter>,
    );
    expect(
      await screen.findByText("Terkunci — coba lagi dalam 45 detik."),
    ).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Ganti PIN" })).toBeDisabled();
  });
});

const PROFILES = [
  { user_id: "u-1", full_name: "Bu Sri", role_code: "OWNER", is_active: true },
  { user_id: "u-2", full_name: "Pak Andi", role_code: "ADMIN", is_active: true },
  { user_id: "u-3", full_name: "Siti", role_code: "CASHIER", is_active: true },
  { user_id: "u-4", full_name: "Budi", role_code: "CASHIER", is_active: false },
];

describe("ResetPinPage", () => {
  it("OWNER dapat mereset selain diri sendiri dan alasan wajib minimal 3 karakter", async () => {
    mocks.order.mockResolvedValue({ data: PROFILES, error: null });
    mocks.pinResetForUser.mockResolvedValue({ userId: "u-2", hasPin: false });
    render(
      <MemoryRouter>
        <ResetPinPage />
      </MemoryRouter>,
    );

    expect(await screen.findByText("Pak Andi")).toBeInTheDocument();
    const resetButtons = screen.getAllByRole("button", { name: "Reset PIN" });
    expect(resetButtons).toHaveLength(3);
    expect(screen.getByText("Bu Sri (Anda)")).toBeInTheDocument();

    fireEvent.click(resetButtons[0]);
    const dialog = await screen.findByRole("dialog");
    const textarea = within(dialog).getByLabelText("Alasan reset");
    fireEvent.change(textarea, { target: { value: "no" } });
    fireEvent.click(within(dialog).getByRole("button", { name: "Reset PIN" }));
    expect(
      await within(dialog).findByText("Alasan reset PIN wajib diisi minimal 3 karakter."),
    ).toBeInTheDocument();
    expect(mocks.pinResetForUser).not.toHaveBeenCalled();

    fireEvent.change(textarea, { target: { value: "Lupa PIN" } });
    fireEvent.click(within(dialog).getByRole("button", { name: "Reset PIN" }));
    await waitFor(() =>
      expect(mocks.pinResetForUser).toHaveBeenCalledWith({
        userId: "u-2",
        reason: "Lupa PIN",
      }),
    );
    expect(
      await screen.findByText("Pengguna harus membuat PIN baru setelah login."),
    ).toBeInTheDocument();
  });

  it("ADMIN hanya melihat tombol reset untuk KASIR", async () => {
    mocks.order.mockResolvedValue({ data: PROFILES, error: null });
    mocks.useAuth.mockReturnValue({
      status: "authenticated",
      user: { id: "u-2", fullName: "Pak Andi", role: "ADMIN" },
    });
    render(
      <MemoryRouter>
        <ResetPinPage />
      </MemoryRouter>,
    );
    expect(await screen.findByText("Pak Andi (Anda)")).toBeInTheDocument();
    expect(screen.getAllByRole("button", { name: "Reset PIN" })).toHaveLength(2);
  });

  it("galat memuat daftar menampilkan pesan dan coba lagi", async () => {
    mocks.order
      .mockResolvedValueOnce({ data: null, error: { message: "Akses ditolak." } })
      .mockResolvedValueOnce({ data: PROFILES, error: null });
    render(
      <MemoryRouter>
        <ResetPinPage />
      </MemoryRouter>,
    );
    expect(await screen.findByText("Akses ditolak.")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Muat Ulang Data" }));
    expect(await screen.findByText("Pak Andi")).toBeInTheDocument();
  });
});
