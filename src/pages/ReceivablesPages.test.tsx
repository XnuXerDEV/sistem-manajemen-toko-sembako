import { fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import {
  CashierSessionProvider,
  useCashierSession,
} from "../components/CashierSessionContext";
import { ReceivablesPage } from "./ReceivablesPage";
import { ReceivableDetailPage } from "./ReceivableDetailPage";
import type {
  ReceivableCustomerDetail,
  ReceivablePaymentResult,
  ReceivableSummaryPage,
} from "../services/receivableService";
import { formatRupiah } from "../utils/formatters";

const mocks = vi.hoisted(() => ({
  useAuth: vi.fn(),
  receivableSummaryList: vi.fn(),
  receivableCustomerGet: vi.fn(),
  receivablePaymentRecord: vi.fn(),
  approvalApproverList: vi.fn(),
  approvalGrant: vi.fn(),
  getDeviceKey: vi.fn(() => "device-key-1"),
  newIdempotencyKey: vi.fn(),
}));

vi.mock("../auth/useAuth", () => ({ useAuth: mocks.useAuth }));
vi.mock("../services/receivableService", () => ({
  ReceivableServiceError: class ReceivableServiceError extends Error {
    code?: string;
    details?: Record<string, unknown>;
    constructor(message: string, code?: string, details?: Record<string, unknown>) {
      super(message);
      this.code = code;
      this.details = details;
    }
  },
  receivableSummaryList: mocks.receivableSummaryList,
  receivableCustomerGet: mocks.receivableCustomerGet,
  receivablePaymentRecord: mocks.receivablePaymentRecord,
}));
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
  approvalApproverList: mocks.approvalApproverList,
  approvalGrant: mocks.approvalGrant,
}));
vi.mock("../services/cashierService", () => ({
  getDeviceKey: mocks.getDeviceKey,
}));
vi.mock("../utils/idempotency", () => {
  let instance: { sig: string | null; key: string | null } | null = null;
  return {
  newIdempotencyKey: mocks.newIdempotencyKey,
  payloadSignature: (payload: unknown) => JSON.stringify(payload),
  createPayloadBoundKey: (createKey = mocks.newIdempotencyKey) => {
    let signature: string | null = null;
    let key: string | null = null;
    return {
      get: (payload: unknown) => {
        const next = JSON.stringify(payload);
        if (key === null || signature !== next) {
          signature = next;
          key = createKey();
        }
        return key;
      },
      reset: () => {
        signature = null;
        key = null;
      },
    };
  },
  usePayloadIdempotencyKey: () => {
    if (!instance) {
      instance = { sig: null, key: null };
    }
    const state = instance;
    return {
      get: (payload: unknown) => {
        const next = JSON.stringify(payload);
        if (state.key === null || state.sig !== next) {
          state.sig = next;
          state.key = mocks.newIdempotencyKey();
        }
        return state.key;
      },
      reset: () => {
        state.sig = null;
        state.key = null;
      },
    };
  },
  };
});

const SUMMARY: ReceivableSummaryPage = {
  items: [
    {
      customerId: "c-1",
      customerName: "Warung Sari",
      customerPhone: "0812-1111-2222",
      outstanding: "25000",
      openReceivableCount: 2,
      oldestOpenDate: "2026-12-01",
    },
    {
      customerId: "c-2",
      customerName: "Toko Maju",
      customerPhone: null,
      outstanding: "50000",
      openReceivableCount: 1,
      oldestOpenDate: "2026-11-20",
    },
  ],
  total: 25,
  totalOutstanding: "1250000",
  totalOpenReceivableCount: 7,
  limit: 20,
  offset: 0,
};

const DETAIL: ReceivableCustomerDetail = {
  customerId: "c-1",
  customerName: "Warung Sari",
  customerPhone: "0812-1111-2222",
  customerCategory: "GROSIR",
  customerIsActive: true,
  outstanding: "25000",
  openReceivableCount: 2,
  receivables: [
    {
      receivableId: "r-3",
      saleId: "sale-0",
      saleNumber: "SAL-000",
      soldAt: "2026-11-25T03:00:00Z",
      createdAt: "2026-11-25T03:00:00Z",
      originalAmount: "10000",
      paidTotal: "10000",
      remaining: "0",
      status: "PAID",
    },
    {
      receivableId: "r-1",
      saleId: "sale-1",
      saleNumber: "SAL-001",
      soldAt: "2026-12-01T03:00:00Z",
      createdAt: "2026-12-01T03:00:00Z",
      originalAmount: "20000",
      paidTotal: "5000",
      remaining: "15000",
      status: "OPEN",
    },
    {
      receivableId: "r-2",
      saleId: "sale-2",
      saleNumber: "SAL-002",
      soldAt: "2026-12-05T03:00:00Z",
      createdAt: "2026-12-05T03:00:00Z",
      originalAmount: "10000",
      paidTotal: "0",
      remaining: "10000",
      status: "OPEN",
    },
  ],
  payments: [
    {
      paymentId: "pay-1",
      paymentGroupId: "grp-1",
      paymentNumber: "RCP-001",
      receivableId: "r-1",
      saleNumber: "SAL-001",
      amount: "5000",
      method: "CASH",
      paidAt: "2026-12-10T03:00:00Z",
      note: "Cicilan pertama",
      receivedByName: "Siti",
    },
  ],
};

const PAYMENT_RESULT: ReceivablePaymentResult = {
  paymentGroupId: "grp-2",
  paymentNumber: "RCP-002",
  customerId: "c-1",
  amount: "15000",
  method: "TRANSFER",
  paidAt: "2026-12-17T03:00:00Z",
  note: null,
  allocations: [
    {
      paymentId: "pay-2",
      receivableId: "r-1",
      saleId: "sale-1",
      amount: "15000",
      paidTotal: "20000",
      remaining: "0",
      status: "PAID",
    },
  ],
  receivableCount: 1,
  totalOutstandingBefore: "25000",
  remainingTotalAfter: "10000",
  idempotencyKey: "idem-1",
};

function SessionProbe() {
  const { active } = useCashierSession();
  return (
    <div>
      Halaman Kasir · Sesi lokal: {active ? "ADA" : "KOSONG"}
    </div>
  );
}

function renderList(
  role: "OWNER" | "ADMIN" | "CASHIER" = "OWNER",
  session: { sessionId: string; epoch: number } | null = null,
) {
  mocks.useAuth.mockReturnValue({
    status: "authenticated",
    user: { id: "u-1", email: "u@example.test", fullName: "Pengguna", role },
  });
  return render(
    <MemoryRouter initialEntries={["/piutang"]}>
      <CashierSessionProvider initialSession={session}>
        <Routes>
          <Route path="/piutang" element={<ReceivablesPage />} />
          <Route path="/kasir" element={<SessionProbe />} />
        </Routes>
      </CashierSessionProvider>
    </MemoryRouter>,
  );
}

function renderDetail(
  role: "OWNER" | "ADMIN" | "CASHIER" = "OWNER",
  session: { sessionId: string; epoch: number } | null = null,
) {
  mocks.useAuth.mockReturnValue({
    status: "authenticated",
    user: { id: "u-1", email: "u@example.test", fullName: "Pengguna", role },
  });
  return render(
    <MemoryRouter initialEntries={["/piutang/c-1"]}>
      <CashierSessionProvider initialSession={session}>
        <Routes>
          <Route path="/piutang/:customerId" element={<ReceivableDetailPage />} />
          <Route path="/kasir" element={<SessionProbe />} />
        </Routes>
      </CashierSessionProvider>
    </MemoryRouter>,
  );
}

function enterPin(pin: string) {
  for (const digit of pin) {
    fireEvent.click(screen.getByRole("button", { name: `Angka ${digit}` }));
  }
}

beforeEach(() => {
  vi.clearAllMocks();
  let counter = 0;
  mocks.newIdempotencyKey.mockImplementation(() => {
    counter += 1;
    return `idem-${counter}`;
  });
  mocks.receivableSummaryList.mockResolvedValue(SUMMARY);
  mocks.receivableCustomerGet.mockResolvedValue(DETAIL);
  mocks.receivablePaymentRecord.mockResolvedValue(PAYMENT_RESULT);
  mocks.approvalApproverList.mockResolvedValue([
    { userId: "o-1", fullName: "Bu Sri", role: "OWNER" },
  ]);
  mocks.approvalGrant.mockResolvedValue({
    approvalId: "apr-1",
    action: "RECEIVABLE_PAYMENT",
    expiresAt: new Date(Date.now() + 120000).toISOString(),
    approverName: "Bu Sri",
  });
});

describe("ReceivablesPage", () => {
  it("menampilkan kartu total, baris pelanggan, dan tombol Terima Pembayaran", async () => {
    renderList("OWNER");
    expect(await screen.findByText("Warung Sari")).toBeInTheDocument();
    expect(screen.getByText(formatRupiah("1250000"))).toBeInTheDocument();
    expect(screen.getByText("7 piutang terbuka")).toBeInTheDocument();
    expect(screen.getByText("0812-1111-2222")).toBeInTheDocument();
    expect(screen.getByText("Tanpa nomor telepon")).toBeInTheDocument();
    expect(screen.getByText(/2 piutang terbuka/)).toBeInTheDocument();
    expect(screen.getByText(/01-12-2026/)).toBeInTheDocument();
    expect(screen.getByText(formatRupiah("25000"))).toBeInTheDocument();
    const paymentLinks = screen.getAllByRole("link", { name: "Terima Pembayaran" });
    expect(paymentLinks).toHaveLength(2);
    expect(paymentLinks[0]).toHaveAttribute("href", "/piutang/c-1");
    expect(mocks.receivableSummaryList).toHaveBeenCalledWith({
      search: null,
      onlyOutstanding: true,
      limit: 20,
      offset: 0,
    });
  });

  it("mencari dengan debounce 300 ms, filter Semua, dan paginasi", async () => {
    renderList("OWNER");
    await screen.findByText("Warung Sari");

    fireEvent.change(screen.getByRole("searchbox", { name: "Cari pelanggan" }), {
      target: { value: "sari" },
    });
    await waitFor(
      () =>
        expect(mocks.receivableSummaryList).toHaveBeenCalledWith({
          search: "sari",
          onlyOutstanding: true,
          limit: 20,
          offset: 0,
        }),
      { timeout: 1500 },
    );

    fireEvent.click(screen.getByRole("button", { name: "Semua" }));
    await waitFor(() =>
      expect(mocks.receivableSummaryList).toHaveBeenLastCalledWith({
        search: "sari",
        onlyOutstanding: false,
        limit: 20,
        offset: 0,
      }),
    );

    fireEvent.click(screen.getByRole("button", { name: "Berikutnya" }));
    await waitFor(() =>
      expect(mocks.receivableSummaryList).toHaveBeenLastCalledWith({
        search: "sari",
        onlyOutstanding: false,
        limit: 20,
        offset: 20,
      }),
    );
    expect(screen.getByRole("button", { name: "Sebelumnya" })).not.toBeDisabled();
  });

  it("menampilkan keadaan kosong", async () => {
    mocks.receivableSummaryList.mockResolvedValueOnce({
      ...SUMMARY,
      items: [],
      total: 0,
      totalOutstanding: "0",
      totalOpenReceivableCount: 0,
    });
    renderList("OWNER");
    expect(
      await screen.findByText("Belum ada piutang. Semua pelanggan sudah lunas."),
    ).toBeInTheDocument();
  });

  it("menampilkan galat dan bisa coba lagi", async () => {
    const { ReceivableServiceError } = await import("../services/receivableService");
    mocks.receivableSummaryList
      .mockRejectedValueOnce(new ReceivableServiceError("Jaringan putus."))
      .mockResolvedValueOnce(SUMMARY);
    renderList("OWNER");
    expect(await screen.findByText("Jaringan putus.")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Muat Ulang Data" }));
    expect(await screen.findByText("Warung Sari")).toBeInTheDocument();
  });

  it("kasir tanpa sesi aktif diarahkan ke halaman Kasir", async () => {
    renderList("CASHIER", null);
    expect(
      await screen.findByText("Mulai sesi kasir di halaman Kasir terlebih dahulu."),
    ).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Ke Halaman Kasir" })).toHaveAttribute(
      "href",
      "/kasir",
    );
    expect(mocks.receivableSummaryList).not.toHaveBeenCalled();
  });

  it("kasir dengan sesi aktif dapat memuat daftar", async () => {
    renderList("CASHIER", { sessionId: "cs-1", epoch: 1 });
    expect(await screen.findByText("Warung Sari")).toBeInTheDocument();
  });
});

describe("ReceivableDetailPage", () => {
  it("menampilkan saldo, daftar piutang dengan lencana, dan riwayat pembayaran", async () => {
    renderDetail("OWNER");
    expect(await screen.findByRole("heading", { name: "Warung Sari" })).toBeInTheDocument();
    expect(screen.getAllByText("Rp25.000").length).toBeGreaterThan(0);
    expect(screen.getByText("SAL-001")).toBeInTheDocument();
    expect(screen.getByText("SAL-002")).toBeInTheDocument();
    expect(screen.getByText("SAL-000")).toBeInTheDocument();
    expect(screen.getByText("Lunas")).toBeInTheDocument();
    expect(screen.getAllByText("Terbuka").length).toBe(2);
    expect(screen.getByText("RCP-001")).toBeInTheDocument();
    expect(screen.getByText(/Cicilan pertama/)).toBeInTheDocument();
    expect(screen.getByText(/Siti/)).toBeInTheDocument();
    expect(screen.getByText("Pembayaran piutang bukan penjualan baru.")).toBeInTheDocument();
  });

  it("menampilkan pratinjau alokasi tertua-dulu berlabel perkiraan dan tombol Lunasi", async () => {
    renderDetail("OWNER");
    await screen.findByRole("heading", { name: "Warung Sari" });
    const amountInput = screen.getByLabelText("Jumlah pembayaran (Rp)");
    fireEvent.change(amountInput, { target: { value: "20000" } });
    const preview = screen.getByText("Perkiraan alokasi (perkiraan; hasil resmi dari sistem)");
    expect(preview).toBeInTheDocument();
    const previewBox = within(preview.parentElement as HTMLElement);
    expect(previewBox.getByText(/SAL-001 — Lunas/)).toBeInTheDocument();
    expect(previewBox.getByText(/SAL-002 — Sebagian/)).toBeInTheDocument();
    expect(previewBox.queryByText(/SAL-000/)).not.toBeInTheDocument();
    expect(previewBox.getByText(formatRupiah("15000"))).toBeInTheDocument();
    expect(previewBox.getByText(formatRupiah("5000"))).toBeInTheDocument();

    fireEvent.click(screen.getByRole("button", { name: "Lunasi Rp25.000" }));
    expect(amountInput).toHaveValue("25000");
  });

  it("validasi klien: jumlah harus > 0, tidak melebihi saldo, dan catatan maksimal 500", async () => {
    renderDetail("OWNER");
    await screen.findByRole("heading", { name: "Warung Sari" });
    const amountInput = screen.getByLabelText("Jumlah pembayaran (Rp)");
    const submit = screen.getByRole("button", { name: "Simpan Pembayaran" });

    fireEvent.change(amountInput, { target: { value: "0" } });
    fireEvent.click(submit);
    expect(
      await screen.findByText("Jumlah pembayaran harus bilangan bulat Rupiah lebih dari 0."),
    ).toBeInTheDocument();

    fireEvent.change(amountInput, { target: { value: "30000" } });
    fireEvent.click(submit);
    expect(
      await screen.findByText("Pembayaran melebihi saldo piutang pelanggan."),
    ).toBeInTheDocument();

    fireEvent.change(amountInput, { target: { value: "10000" } });
    fireEvent.change(screen.getByLabelText("Catatan (opsional)"), {
      target: { value: "x".repeat(501) },
    });
    expect(
      screen.getByText("Catatan maksimal 500 karakter."),
    ).toBeInTheDocument();
    fireEvent.click(submit);
    expect(
      screen.getAllByText("Catatan maksimal 500 karakter.").length,
    ).toBeGreaterThan(0);
    expect(mocks.receivablePaymentRecord).not.toHaveBeenCalled();
  });

  it("OWNER/ADMIN menyimpan pembayaran transfer langsung dengan approval null", async () => {
    renderDetail("ADMIN");
    await screen.findByRole("heading", { name: "Warung Sari" });
    fireEvent.change(screen.getByLabelText("Jumlah pembayaran (Rp)"), {
      target: { value: "15000" },
    });
    fireEvent.change(screen.getByLabelText("Metode pembayaran"), {
      target: { value: "TRANSFER" },
    });
    fireEvent.change(screen.getByLabelText("Catatan (opsional)"), {
      target: { value: "Via BCA" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Simpan Pembayaran" }));

    await waitFor(() =>
      expect(mocks.receivablePaymentRecord).toHaveBeenCalledWith({
        customerId: "c-1",
        amount: "15000",
        method: "TRANSFER",
        approvalId: null,
        note: "Via BCA",
        idempotencyKey: "idem-1",
        cashierSession: null,
      }),
    );
    expect(mocks.approvalGrant).not.toHaveBeenCalled();
    expect(await screen.findByText(/RCP-002/)).toBeInTheDocument();
    expect(screen.getByText(/Sisa Rp10.000/)).toBeInTheDocument();
    expect(screen.getByText(/Saldo tersisa: Rp10\.000/)).toBeInTheDocument();
    await waitFor(() => expect(mocks.receivableCustomerGet).toHaveBeenCalledTimes(2));
  });

  it("kasir tunai meminta persetujuan RECEIVABLE_PAYMENT dengan subjek persis dan sesi kasir", async () => {
    renderDetail("CASHIER", { sessionId: "cs-1", epoch: 2 });
    await screen.findByRole("heading", { name: "Warung Sari" });
    fireEvent.change(screen.getByLabelText("Jumlah pembayaran (Rp)"), {
      target: { value: "10000" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Minta Persetujuan" }));

    const dialog = await screen.findByRole("dialog", {
      name: "Persetujuan Pembayaran Piutang",
    });
    expect(mocks.approvalGrant).not.toHaveBeenCalled();
    expect(mocks.receivablePaymentRecord).not.toHaveBeenCalled();
    enterPin("468135");
    fireEvent.click(within(dialog).getByRole("button", { name: "Berikan Persetujuan" }));

    await waitFor(() =>
      expect(mocks.approvalGrant).toHaveBeenCalledWith({
        approverUserId: "o-1",
        pin: "468135",
        action: "RECEIVABLE_PAYMENT",
        subject: {
          op: "RECEIVABLE_PAYMENT",
          customer_id: "c-1",
          method: "CASH",
        },
        amount: "10000",
        deviceKey: "device-key-1",
      }),
    );
    await waitFor(() =>
      expect(mocks.receivablePaymentRecord).toHaveBeenCalledWith(
        expect.objectContaining({
          customerId: "c-1",
          amount: "10000",
          method: "CASH",
          approvalId: "apr-1",
          cashierSession: { cashierSessionId: "cs-1", epoch: 2 },
        }),
      ),
    );
    expect(document.body.textContent).not.toContain("468135");
  });

  it("CSH03 menampilkan Buka kas terlebih dahulu dengan tautan /kas dan memakai ulang approval", async () => {
    const { ReceivableServiceError } = await import("../services/receivableService");
    mocks.receivablePaymentRecord
      .mockRejectedValueOnce(
        new ReceivableServiceError("Buka kas terlebih dahulu.", "CSH03"),
      )
      .mockResolvedValueOnce({
        ...PAYMENT_RESULT,
        amount: "10000",
        method: "CASH",
      });
    renderDetail("CASHIER", { sessionId: "cs-1", epoch: 2 });
    await screen.findByRole("heading", { name: "Warung Sari" });
    const amountInput = screen.getByLabelText("Jumlah pembayaran (Rp)");
    fireEvent.change(amountInput, { target: { value: "10000" } });
    fireEvent.click(screen.getByRole("button", { name: "Minta Persetujuan" }));
    let dialog = await screen.findByRole("dialog", {
      name: "Persetujuan Pembayaran Piutang",
    });
    enterPin("468135");
    fireEvent.click(within(dialog).getByRole("button", { name: "Berikan Persetujuan" }));

    expect(await screen.findByText("Buka kas terlebih dahulu.")).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Buka halaman Kas" })).toHaveAttribute(
      "href",
      "/kas",
    );
    expect(mocks.receivablePaymentRecord).toHaveBeenCalledTimes(1);

    fireEvent.click(screen.getByRole("button", { name: "Minta Persetujuan" }));
    await waitFor(() => expect(mocks.receivablePaymentRecord).toHaveBeenCalledTimes(2));
    expect(mocks.approvalGrant).toHaveBeenCalledTimes(1);
    expect(mocks.receivablePaymentRecord.mock.calls[1][0].approvalId).toBe("apr-1");
    expect(mocks.receivablePaymentRecord.mock.calls[0][0].idempotencyKey).toBe(
      mocks.receivablePaymentRecord.mock.calls[1][0].idempotencyKey,
    );
    // Tidak membuka dialog persetujuan baru saat approval masih berlaku.
    expect(
      screen.queryByRole("dialog", { name: "Persetujuan Pembayaran Piutang" }),
    ).not.toBeInTheDocument();
    void dialog;
  });

  it("menampilkan RCV01 dan RCV02 dengan jelas beserta saldo saat ini", async () => {
    const { ReceivableServiceError } = await import("../services/receivableService");
    renderDetail("OWNER");
    await screen.findByRole("heading", { name: "Warung Sari" });
    const amountInput = screen.getByLabelText("Jumlah pembayaran (Rp)");
    fireEvent.change(amountInput, { target: { value: "10000" } });

    mocks.receivablePaymentRecord.mockRejectedValueOnce(
      new ReceivableServiceError(
        "Tidak ada piutang terbuka untuk pelanggan ini.",
        "RCV01",
        { total_outstanding: "0" },
      ),
    );
    fireEvent.click(screen.getByRole("button", { name: "Simpan Pembayaran" }));
    expect(
      await screen.findByText("Tidak ada piutang terbuka untuk pelanggan ini."),
    ).toBeInTheDocument();

    mocks.receivablePaymentRecord.mockRejectedValueOnce(
      new ReceivableServiceError(
        "Pembayaran melebihi saldo piutang pelanggan.",
        "RCV02",
        { customer_id: "c-1", amount: "10000", total_outstanding: "7000" },
      ),
    );
    fireEvent.click(screen.getByRole("button", { name: "Simpan Pembayaran" }));
    expect(
      await screen.findByText(
        `Pembayaran melebihi saldo piutang pelanggan. Saldo piutang saat ini ${formatRupiah("7000")}.`,
      ),
    ).toBeInTheDocument();
  });

  it("APR03 saat dipakai meminta persetujuan ulang", async () => {
    const { ReceivableServiceError } = await import("../services/receivableService");
    mocks.receivablePaymentRecord
      .mockRejectedValueOnce(new ReceivableServiceError("Kedaluwarsa.", "APR03"))
      .mockResolvedValueOnce(PAYMENT_RESULT);
    mocks.approvalGrant
      .mockResolvedValueOnce({
        approvalId: "apr-1",
        action: "RECEIVABLE_PAYMENT",
        expiresAt: new Date(Date.now() + 120000).toISOString(),
        approverName: "Bu Sri",
      })
      .mockResolvedValueOnce({
        approvalId: "apr-2",
        action: "RECEIVABLE_PAYMENT",
        expiresAt: new Date(Date.now() + 120000).toISOString(),
        approverName: "Bu Sri",
      });
    renderDetail("CASHIER", { sessionId: "cs-1", epoch: 2 });
    await screen.findByRole("heading", { name: "Warung Sari" });
    fireEvent.change(screen.getByLabelText("Jumlah pembayaran (Rp)"), {
      target: { value: "15000" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Minta Persetujuan" }));
    let dialog = await screen.findByRole("dialog", {
      name: "Persetujuan Pembayaran Piutang",
    });
    enterPin("468135");
    fireEvent.click(within(dialog).getByRole("button", { name: "Berikan Persetujuan" }));
    await waitFor(() => expect(mocks.receivablePaymentRecord).toHaveBeenCalledTimes(1));

    dialog = await screen.findByRole("dialog", {
      name: "Persetujuan Pembayaran Piutang",
    });
    enterPin("468135");
    fireEvent.click(within(dialog).getByRole("button", { name: "Berikan Persetujuan" }));
    await waitFor(() => expect(mocks.approvalGrant).toHaveBeenCalledTimes(2));
    await waitFor(() => expect(mocks.receivablePaymentRecord).toHaveBeenCalledTimes(2));
    expect(mocks.receivablePaymentRecord.mock.calls[1][0].approvalId).toBe("apr-2");
    expect(await screen.findByText(/Pembayaran berhasil disimpan/)).toBeInTheDocument();
  });

  it("kasir tanpa sesi aktif tidak dapat membuka detail piutang", async () => {
    renderDetail("CASHIER", null);
    expect(
      await screen.findByText("Mulai sesi kasir di halaman Kasir terlebih dahulu."),
    ).toBeInTheDocument();
    expect(mocks.receivableCustomerGet).not.toHaveBeenCalled();
  });

  it("SES02/SES03 saat bayar mengosongkan sesi kasir lokal dan mengarahkan ke /kasir", async () => {
    const { ReceivableServiceError } = await import("../services/receivableService");
    mocks.receivablePaymentRecord.mockRejectedValueOnce(
      new ReceivableServiceError("Sesi kasir telah kedaluwarsa.", "SES03"),
    );
    renderDetail("CASHIER", { sessionId: "cs-1", epoch: 2 });
    await screen.findByRole("heading", { name: "Warung Sari" });
    fireEvent.change(screen.getByLabelText("Jumlah pembayaran (Rp)"), {
      target: { value: "10000" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Minta Persetujuan" }));
    const dialog = await screen.findByRole("dialog", {
      name: "Persetujuan Pembayaran Piutang",
    });
    enterPin("468135");
    fireEvent.click(within(dialog).getByRole("button", { name: "Berikan Persetujuan" }));

    expect(await screen.findByText(/Sesi lokal: KOSONG/)).toBeInTheDocument();
    expect(
      screen.queryByRole("heading", { name: "Warung Sari" }),
    ).not.toBeInTheDocument();
  });

  it("galat memuat detail menampilkan pesan dan coba lagi", async () => {
    const { ReceivableServiceError } = await import("../services/receivableService");
    mocks.receivableCustomerGet
      .mockRejectedValueOnce(new ReceivableServiceError("Server sibuk."))
      .mockResolvedValueOnce(DETAIL);
    renderDetail("OWNER");
    expect(await screen.findByText("Server sibuk.")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Muat Ulang Data" }));
    expect(await screen.findByRole("heading", { name: "Warung Sari" })).toBeInTheDocument();
  });
});
