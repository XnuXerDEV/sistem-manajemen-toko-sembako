import { fireEvent, render, screen, waitFor } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import {
  CashierSessionProvider,
  type ActiveCashierSession,
} from "../components/CashierSessionContext";
import { SaleReturnPage } from "./SaleReturnPage";
import type {
  SaleReturnCreateResult,
  SaleReturnPreviewResult,
  SaleReturnableResult,
} from "../services/saleReturnService";

const mocks = vi.hoisted(() => {
  class SaleReturnServiceError extends Error {
    code?: string;
    details?: Record<string, unknown>;
    constructor(
      message: string,
      code?: string,
      details?: Record<string, unknown>,
    ) {
      super(message);
      this.name = "SaleReturnServiceError";
      this.code = code;
      this.details = details;
    }
  }
  return {
    SaleReturnServiceError,
    useAuth: vi.fn(),
    saleReturnableGet: vi.fn(),
    saleReturnPreview: vi.fn(),
    saleReturnCreate: vi.fn(),
    approvalProps: [] as Array<{
      open: boolean;
      action: string;
      subject: unknown;
      amount: string;
    }>,
    approvalCounter: 0,
  };
});

const cashierMocks = vi.hoisted(() => ({
  validateCashierSession: vi.fn(),
  openCashierSession: vi.fn(),
  releaseCashierSession: vi.fn(),
  forceTakeoverSession: vi.fn(),
}));

vi.mock("../auth/useAuth", () => ({ useAuth: mocks.useAuth }));
vi.mock("../services/cashierService", () => cashierMocks);
vi.mock("../services/saleReturnService", () => ({
  SaleReturnServiceError: mocks.SaleReturnServiceError,
  saleReturnableGet: mocks.saleReturnableGet,
  saleReturnPreview: mocks.saleReturnPreview,
  saleReturnCreate: mocks.saleReturnCreate,
}));
vi.mock("../components/ApprovalModal", () => ({
  ApprovalModal: (props: {
    open: boolean;
    action: string;
    subject: unknown;
    amount: string;
    onApproved: (grant: {
      approvalId: string;
      action: string;
      expiresAt: string;
      approverName: string;
    }) => void;
    onCancel: () => void;
  }) => {
    mocks.approvalProps.push({
      open: props.open,
      action: props.action,
      subject: props.subject,
      amount: props.amount,
    });
    if (!props.open) return null;
    return (
      <div role="dialog" aria-label="Modal Persetujuan">
        <span data-testid="approval-action">{props.action}</span>
        <span data-testid="approval-amount">{props.amount}</span>
        <span data-testid="approval-subject">
          {JSON.stringify(props.subject)}
        </span>
        <button
          type="button"
          onClick={() => {
            mocks.approvalCounter += 1;
            props.onApproved({
              approvalId: `apr-${mocks.approvalCounter}`,
              action: props.action,
              expiresAt: new Date(Date.now() + 300000).toISOString(),
              approverName: "Admin Uji",
            });
          }}
        >
          Setujui Persetujuan
        </button>
        <button type="button" onClick={props.onCancel}>
          Batalkan Persetujuan
        </button>
      </div>
    );
  },
}));

const SESSION: ActiveCashierSession = { sessionId: "cs-1", epoch: 7 };
const SESSION_PARAMS = { cashierSessionId: "cs-1", epoch: 7 };

const RETURNABLE: SaleReturnableResult = {
  saleId: "sale-1",
  saleNumber: "SAL-202612-014",
  soldAt: "2026-12-16T02:22:00Z",
  status: "POSTED",
  returnDeadline: "2026-12-21",
  eligible: true,
  reasonCode: null,
  items: [
    {
      saleItemId: "si-1",
      lineNo: 1,
      productId: "p-1",
      sku: "BRG-001",
      productName: "Beras Pandan Wangi",
      unitId: "u-kg",
      unitName: "Kilogram",
      quantity: "3",
      returnedQuantity: "0",
      returnableQuantity: "3",
      unitPriceEffective: "15000",
      eligible: true,
      reasonCode: null,
    },
    {
      saleItemId: "si-2",
      lineNo: 2,
      productId: "p-2",
      sku: "BRG-002",
      productName: "Minyak Goreng",
      unitId: "u-pouch",
      unitName: "Pouch",
      quantity: "2",
      returnedQuantity: "0",
      returnableQuantity: "2",
      unitPriceEffective: "17000",
      eligible: true,
      reasonCode: null,
    },
  ],
};

const APPROVAL_SUBJECT = {
  op: "SALE_RETURN",
  sale_id: "sale-1",
  items_hash: "hash-1",
  method: "CASH",
};

const PREVIEW_MANAGER: SaleReturnPreviewResult = {
  saleId: "sale-1",
  saleNumber: "SAL-202612-014",
  refundMethod: "CASH",
  items: [
    {
      saleItemId: "si-1",
      productId: "p-1",
      sku: "BRG-001",
      productName: "Beras Pandan Wangi",
      unitId: "u-kg",
      unitName: "Kilogram",
      quantity: "1",
      baseQuantity: "1",
      condition: "SELLABLE",
      refundAmount: "15000",
    },
  ],
  refundTotal: "15000",
  roundingRefunded: "0",
  creditReduction: "0",
  payoutAmount: "15000",
  receivableRemainingBefore: "0",
  isFullReturn: false,
  cashSessionOpen: true,
  cashAvailableOk: true,
  approvalsRequired: [],
  canSubmit: true,
};

const PREVIEW_CASHIER: SaleReturnPreviewResult = {
  ...PREVIEW_MANAGER,
  approvalsRequired: [
    {
      action: "RETURN",
      subject: APPROVAL_SUBJECT,
      amount: "15000",
    },
  ],
};

const CREATE_MANAGER: SaleReturnCreateResult = {
  returnId: "ret-1",
  returnNumber: "RET-202612-003",
  saleId: "sale-1",
  saleNumber: "SAL-202612-014",
  returnedAt: "2026-12-19T04:15:00Z",
  reason: "Barang rusak",
  refundMethod: "CASH",
  refundTotal: "15000",
  creditReduction: "0",
  payoutAmount: "15000",
  roundingRefunded: "0",
  isFullReturn: false,
  cashSessionId: "cs-1",
  lossAmount: "8000",
  items: [
    {
      saleItemId: "si-1",
      productId: "p-1",
      quantity: "1",
      condition: "SELLABLE",
      refundAmount: "15000",
      sku: "BRG-001",
      productName: "Beras Pandan Wangi",
      unitId: "u-kg",
      unitName: "Kilogram",
      baseQuantity: "1",
      lossAmount: "8000",
      allocations: [],
    },
  ],
};

const CREATE_CASHIER: SaleReturnCreateResult = {
  ...CREATE_MANAGER,
  lossAmount: null,
  items: [
    {
      saleItemId: "si-1",
      productId: "p-1",
      quantity: "1",
      condition: "SELLABLE",
      refundAmount: "15000",
    },
  ],
};

function setRole(role: "OWNER" | "ADMIN" | "CASHIER") {
  mocks.useAuth.mockReturnValue({
    status: "authenticated",
    user: {
      id: "u-1",
      email: "u@example.test",
      fullName: "Pengguna",
      role,
    },
  });
}

function renderReturn(session: ActiveCashierSession | null = SESSION) {
  return render(
    <CashierSessionProvider initialSession={session}>
      <MemoryRouter initialEntries={["/penjualan/sale-1/retur"]}>
        <Routes>
          <Route path="/penjualan/:saleId/retur" element={<SaleReturnPage />} />
          <Route path="/penjualan/:saleId" element={<div>HALAMAN DETAIL</div>} />
          <Route path="/penjualan" element={<div>HALAMAN RIWAYAT</div>} />
          <Route path="/penjualan/retur/:returnId" element={<div>HALAMAN RETUR</div>} />
          <Route path="/kasir" element={<div>HALAMAN KASIR</div>} />
          <Route path="/kas" element={<div>HALAMAN KAS</div>} />
        </Routes>
      </MemoryRouter>
    </CashierSessionProvider>,
  );
}

async function fillReturnForm(options: {
  quantity?: string;
  reason?: string;
} = {}) {
  const qty = options.quantity ?? "1";
  const reason = options.reason ?? "Barang rusak";
  const qtyInput = await screen.findByLabelText("Jumlah retur Beras Pandan Wangi");
  fireEvent.change(qtyInput, { target: { value: qty } });
  const reasonInput = screen.getByLabelText("Alasan retur");
  fireEvent.change(reasonInput, { target: { value: reason } });
  await waitFor(() => expect(mocks.saleReturnPreview).toHaveBeenCalled());
}

beforeEach(() => {
  vi.resetAllMocks();
  mocks.approvalProps.length = 0;
  mocks.approvalCounter = 0;
  setRole("CASHIER");
  mocks.saleReturnableGet.mockResolvedValue(RETURNABLE);
  mocks.saleReturnPreview.mockResolvedValue(PREVIEW_MANAGER);
  mocks.saleReturnCreate.mockResolvedValue(CREATE_CASHIER);
});

describe("SaleReturnPage akses & pemuatan", () => {
  it("kasir tanpa sesi perangkat melihat permintaan sesi kasir", async () => {
    renderReturn(null);
    expect(await screen.findByText("Sesi kasir belum aktif")).toBeInTheDocument();
    expect(
      screen.getByRole("link", { name: "Ke Halaman Kasir" }),
    ).toHaveAttribute("href", "/kasir");
    expect(mocks.saleReturnableGet).not.toHaveBeenCalled();
  });

  it.each(["OWNER", "ADMIN"] as const)(
    "%s tanpa sesi perangkat memuat retur tanpa RPC sesi kasir perangkat",
    async (role) => {
      setRole(role);
      renderReturn(null);
      expect(
        await screen.findByRole("heading", { name: /Retur Barang/ }),
      ).toBeInTheDocument();
      expect(mocks.saleReturnableGet).toHaveBeenCalledWith("sale-1", null);
      expect(cashierMocks.validateCashierSession).not.toHaveBeenCalled();
      expect(cashierMocks.openCashierSession).not.toHaveBeenCalled();
      expect(cashierMocks.releaseCashierSession).not.toHaveBeenCalled();
      expect(cashierMocks.forceTakeoverSession).not.toHaveBeenCalled();
    },
  );

  it("menampilkan skeleton lalu data dan banner batas 5 hari", async () => {
    renderReturn();
    expect(
      document.querySelector('[aria-label="Memuat data retur"]'),
    ).toBeNull();
    expect(
      await screen.findByRole("heading", { name: /Retur Barang/ }),
    ).toBeInTheDocument();
    expect(
      screen.getByText(/Batas penjualan ini:/).textContent,
    ).toContain("21-12-2026");
    expect(mocks.saleReturnableGet).toHaveBeenCalledWith(
      "sale-1",
      SESSION_PARAMS,
    );
    expect(screen.getByText("1. Pilih Barang yang Diretur")).toBeInTheDocument();
    expect(screen.getByText("2. Alasan & Metode Pengembalian")).toBeInTheDocument();
  });

  it("menampilkan galat muat + Coba lagi, dan AUTH2 sebagai akses ditolak", async () => {
    const { SaleReturnServiceError } = await import(
      "../services/saleReturnService"
    );
    mocks.saleReturnableGet
      .mockRejectedValueOnce(
        new SaleReturnServiceError("Gagal memuat data retur.", "MD02"),
      )
      .mockResolvedValueOnce(RETURNABLE);
    const first = renderReturn();
    expect(
      await screen.findByText("Gagal memuat data retur."),
    ).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Coba lagi" }));
    expect(
      await screen.findByLabelText("Jumlah retur Beras Pandan Wangi"),
    ).toBeInTheDocument();
    first.unmount();

    mocks.saleReturnableGet.mockRejectedValue(
      new SaleReturnServiceError(
        "Kasir hanya boleh meretur penjualan miliknya sendiri.",
        "AUTH2",
      ),
    );
    renderReturn();
    expect(
      await screen.findByText("Anda tidak memiliki akses ke data ini."),
    ).toBeInTheDocument();
    expect(
      screen.getByText("Kasir hanya boleh meretur penjualan miliknya sendiri."),
    ).toBeInTheDocument();
  });

  it("menampilkan penjualan tidak eligible (RET01) tanpa formulir", async () => {
    mocks.saleReturnableGet.mockResolvedValue({
      ...RETURNABLE,
      eligible: false,
      reasonCode: "RET01",
    });
    renderReturn();
    expect(
      await screen.findByText(
        "Retur melewati batas 5 hari kalender sejak tanggal penjualan.",
      ),
    ).toBeInTheDocument();
    expect(
      screen.queryByRole("button", { name: "Minta Persetujuan" }),
    ).not.toBeInTheDocument();
    expect(screen.queryByLabelText("Jumlah retur Beras Pandan Wangi")).not.toBeInTheDocument();
  });
});

describe("SaleReturnPage kasir", () => {
  it("mengunci pilihan Tidak layak jual untuk kasir", async () => {
    renderReturn();
    expect(
      await screen.findByLabelText("Jumlah retur Beras Pandan Wangi"),
    ).toBeInTheDocument();
    const condition = screen.getByLabelText("Kondisi Beras Pandan Wangi");
    const unsellable = Array.from(condition.querySelectorAll("option")).find(
      (option) => option.value === "UNSELLABLE",
    );
    expect(unsellable).toBeDefined();
    expect(unsellable).toBeDisabled();
    expect(
      screen.getAllByText(
        "Hanya Admin/Pemilik yang dapat menerima barang tidak layak.",
      ).length,
    ).toBeGreaterThanOrEqual(1);
  });

  it("meminta persetujuan dengan approvals_required persis lalu menyimpan dengan approval_id", async () => {
    mocks.saleReturnPreview.mockResolvedValue(PREVIEW_CASHIER);
    renderReturn();
    await fillReturnForm();

    const submit = screen.getByRole("button", { name: "Minta Persetujuan" });
    await waitFor(() => expect(submit).not.toBeDisabled());
    fireEvent.click(submit);

    expect(await screen.findByRole("dialog", { name: "Modal Persetujuan" })).toBeInTheDocument();
    const approval = mocks.approvalProps[mocks.approvalProps.length - 1];
    expect(approval.open).toBe(true);
    expect(approval.action).toBe("RETURN");
    expect(approval.amount).toBe("15000");
    expect(approval.subject).toEqual(APPROVAL_SUBJECT);
    expect(JSON.stringify(approval.subject)).not.toContain("null");
    expect(screen.getByTestId("approval-subject").textContent).toBe(
      JSON.stringify(APPROVAL_SUBJECT),
    );

    fireEvent.click(screen.getByRole("button", { name: "Setujui Persetujuan" }));
    await waitFor(() => expect(mocks.saleReturnCreate).toHaveBeenCalledTimes(1));
    const input = mocks.saleReturnCreate.mock.calls[0][0];
    expect(input).toMatchObject({
      saleId: "sale-1",
      refundMethod: "CASH",
      reason: "Barang rusak",
      approvalId: "apr-1",
      cashierSession: SESSION_PARAMS,
    });
    expect(input.items).toEqual([
      { saleItemId: "si-1", quantity: "1", condition: "SELLABLE" },
    ]);
    expect(input.items[0]).not.toHaveProperty("condition", null);
    expect(Object.keys(input.items[0]).sort()).toEqual([
      "condition",
      "quantity",
      "saleItemId",
    ]);
    expect(typeof input.idempotencyKey).toBe("string");
    expect(input.idempotencyKey.length).toBeGreaterThan(0);

    expect(await screen.findByText("Retur Tersimpan")).toBeInTheDocument();
    expect(screen.getByText("RET-202612-003")).toBeInTheDocument();
    expect(screen.queryByText(/Kerugian/)).not.toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Lihat Detail Retur" })).toHaveAttribute(
      "href",
      "/penjualan/retur/ret-1",
    );
  });

  it("membuka ulang persetujuan saat APR03 dan memakai approval baru dengan kunci baru", async () => {
    const { SaleReturnServiceError } = await import(
      "../services/saleReturnService"
    );
    mocks.saleReturnPreview.mockResolvedValue(PREVIEW_CASHIER);
    mocks.saleReturnCreate
      .mockRejectedValueOnce(
        new SaleReturnServiceError("Persetujuan sudah kedaluwarsa.", "APR03"),
      )
      .mockResolvedValueOnce(CREATE_CASHIER);
    renderReturn();
    await fillReturnForm();
    const submit = screen.getByRole("button", { name: "Minta Persetujuan" });
    await waitFor(() => expect(submit).not.toBeDisabled());
    fireEvent.click(submit);
    fireEvent.click(await screen.findByRole("button", { name: "Setujui Persetujuan" }));

    expect(
      await screen.findByText("Persetujuan sudah kedaluwarsa."),
    ).toBeInTheDocument();
    expect(await screen.findByRole("dialog", { name: "Modal Persetujuan" })).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Setujui Persetujuan" }));
    await waitFor(() => expect(mocks.saleReturnCreate).toHaveBeenCalledTimes(2));
    expect(mocks.saleReturnCreate.mock.calls[0][0].approvalId).toBe("apr-1");
    expect(mocks.saleReturnCreate.mock.calls[1][0].approvalId).toBe("apr-2");
    expect(mocks.saleReturnCreate.mock.calls[0][0].idempotencyKey).not.toBe(
      mocks.saleReturnCreate.mock.calls[1][0].idempotencyKey,
    );
    expect(await screen.findByText("Retur Tersimpan")).toBeInTheDocument();
  });

  it("mengirim sesi kasir dan tanpa kunci JSON null pada pratinjau", async () => {
    mocks.saleReturnPreview.mockResolvedValue(PREVIEW_CASHIER);
    renderReturn();
    const input = await screen.findByLabelText("Jumlah retur Beras Pandan Wangi");
    fireEvent.change(input, { target: { value: "2" } });
    await waitFor(() => expect(mocks.saleReturnPreview).toHaveBeenCalled());
    const call = mocks.saleReturnPreview.mock.calls[0][0];
    expect(call.cashierSession).toEqual(SESSION_PARAMS);
    expect(call.items).toEqual([
      { saleItemId: "si-1", quantity: "2", condition: "SELLABLE" },
    ]);
    expect(JSON.stringify(call.items)).not.toContain("null");
  });
});

describe("SaleReturnPage admin/pemilik", () => {
  it("menyimpan langsung tanpa persetujuan dan menampilkan kerugian", async () => {
    setRole("ADMIN");
    mocks.saleReturnPreview.mockResolvedValue(PREVIEW_MANAGER);
    mocks.saleReturnCreate.mockResolvedValue(CREATE_MANAGER);
    renderReturn(null);
    await fillReturnForm();
    const submit = screen.getByRole("button", { name: "Simpan Retur" });
    await waitFor(() => expect(submit).not.toBeDisabled());
    expect(
      screen.queryByRole("button", { name: "Minta Persetujuan" }),
    ).not.toBeInTheDocument();
    fireEvent.click(submit);

    await waitFor(() => expect(mocks.saleReturnCreate).toHaveBeenCalledTimes(1));
    expect(mocks.approvalProps).toHaveLength(0);
    const input = mocks.saleReturnCreate.mock.calls[0][0];
    expect(input.approvalId).toBeNull();
    expect(input.cashierSession).toBeNull();
    expect(input.items).toEqual([
      { saleItemId: "si-1", quantity: "1", condition: "SELLABLE" },
    ]);
    expect(mocks.saleReturnPreview.mock.calls[0][0].cashierSession).toBeNull();
    expect(mocks.saleReturnPreview.mock.calls[0][0].items[0]).toEqual({
      saleItemId: "si-1",
      quantity: "1",
      condition: "SELLABLE",
    });

    expect(await screen.findByText("Retur Tersimpan")).toBeInTheDocument();
    expect(screen.getByText("Kerugian barang tidak layak")).toBeInTheDocument();
    expect(screen.getByText("Rp8.000")).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Kembali ke Detail Penjualan" })).toHaveAttribute(
      "href",
      "/penjualan/sale-1",
    );
  });

  it("dapat memilih Tidak layak jual dan mengirim kondisinya ke pratinjau", async () => {
    setRole("OWNER");
    mocks.saleReturnPreview.mockResolvedValue({
      ...PREVIEW_MANAGER,
      items: [
        {
          ...PREVIEW_MANAGER.items[0],
          condition: "UNSELLABLE",
        },
      ],
    });
    renderReturn(null);
    const input = await screen.findByLabelText("Jumlah retur Beras Pandan Wangi");
    fireEvent.change(input, { target: { value: "1" } });
    const condition = screen.getByLabelText("Kondisi Beras Pandan Wangi");
    const unsellable = Array.from(condition.querySelectorAll("option")).find(
      (option) => option.value === "UNSELLABLE",
    );
    expect(unsellable).not.toBeDisabled();
    fireEvent.change(condition, { target: { value: "UNSELLABLE" } });
    await waitFor(() => expect(mocks.saleReturnPreview).toHaveBeenCalled());
    await waitFor(() =>
      expect(mocks.saleReturnPreview).toHaveBeenLastCalledWith(
        expect.objectContaining({
          items: [
            {
              saleItemId: "si-1",
              quantity: "1",
              condition: "UNSELLABLE",
            },
          ],
        }),
      ),
    );
  });

  it("pratinjau otomatis memakai debounce, mempertahankan input & fokus, dan menahan pratinjau terakhir", async () => {
    setRole("ADMIN");
    const secondPreview: SaleReturnPreviewResult = {
      ...PREVIEW_MANAGER,
      items: [
        {
          ...PREVIEW_MANAGER.items[0],
          quantity: "2",
          baseQuantity: "2",
          refundAmount: "30000",
        },
      ],
      refundTotal: "30000",
      payoutAmount: "30000",
    };
    mocks.saleReturnPreview
      .mockResolvedValueOnce(PREVIEW_MANAGER)
      .mockResolvedValueOnce(secondPreview);
    renderReturn(null);
    const input = await screen.findByLabelText(
      "Jumlah retur Beras Pandan Wangi",
    );
    input.focus();
    fireEvent.change(input, { target: { value: "1" } });
    expect(mocks.saleReturnPreview).not.toHaveBeenCalled();
    expect(document.activeElement).toBe(input);
    expect(screen.getByLabelText("Jumlah retur Beras Pandan Wangi")).toBe(input);

    await waitFor(() => expect(mocks.saleReturnPreview).toHaveBeenCalledTimes(1));
    expect(screen.getByLabelText("Jumlah retur Beras Pandan Wangi")).toBe(input);
    expect(document.activeElement).toBe(input);
    expect(
      (await screen.findAllByText("Rp15.000")).length,
    ).toBeGreaterThanOrEqual(1);

    fireEvent.change(input, { target: { value: "2" } });
    expect(screen.getByLabelText("Jumlah retur Beras Pandan Wangi")).toBe(input);
    expect(document.activeElement).toBe(input);
    expect(mocks.saleReturnPreview).toHaveBeenCalledTimes(1);
    await waitFor(() =>
      expect(screen.getByText("Menghitung pratinjau...")).toBeInTheDocument(),
    );
    // Pratinjau valid terakhir tetap ditampilkan selama pratinjau baru dihitung.
    expect(screen.getAllByText("Rp15.000").length).toBeGreaterThanOrEqual(1);
    expect(screen.getByRole("button", { name: "Simpan Retur" })).toBeDisabled();
    expect(screen.getByLabelText("Jumlah retur Beras Pandan Wangi")).toBe(input);
    expect(document.activeElement).toBe(input);

    await waitFor(() =>
      expect(mocks.saleReturnPreview).toHaveBeenCalledTimes(2),
    );
    expect(
      (await screen.findAllByText("Rp30.000")).length,
    ).toBeGreaterThanOrEqual(1);
    await waitFor(() =>
      expect(screen.getByRole("button", { name: "Simpan Retur" })).not.toBeDisabled(),
    );
    expect(screen.getByLabelText("Jumlah retur Beras Pandan Wangi")).toBe(input);
    expect(document.activeElement).toBe(input);
  });

  it("menolak jumlah melebihi sisa dan tidak memanggil pratinjau", async () => {
    setRole("ADMIN");
    renderReturn(null);
    const input = await screen.findByLabelText("Jumlah retur Beras Pandan Wangi");
    fireEvent.change(input, { target: { value: "4" } });
    expect(
      await screen.findByText(
        "Kuantitas retur melebihi sisa yang dapat diretur (3 Kilogram).",
      ),
    ).toBeInTheDocument();
    expect(mocks.saleReturnPreview).not.toHaveBeenCalled();
    expect(screen.getByRole("button", { name: "Simpan Retur" })).toBeDisabled();
  });

  it("mewajibkan alasan minimal 3 karakter", async () => {
    setRole("ADMIN");
    renderReturn(null);
    const qty = await screen.findByLabelText("Jumlah retur Beras Pandan Wangi");
    fireEvent.change(qty, { target: { value: "1" } });
    await waitFor(() => expect(mocks.saleReturnPreview).toHaveBeenCalled());
    const submit = screen.getByRole("button", { name: "Simpan Retur" });
    await waitFor(() => expect(submit).not.toBeDisabled());
    fireEvent.change(screen.getByLabelText("Alasan retur"), {
      target: { value: "ab" },
    });
    fireEvent.blur(screen.getByLabelText("Alasan retur"));
    expect(
      await screen.findByText(
        "Alasan retur wajib diisi minimal 3 karakter dan maksimal 500 karakter.",
      ),
    ).toBeInTheDocument();
    fireEvent.click(submit);
    expect(mocks.saleReturnCreate).not.toHaveBeenCalled();
  });

  it("memakai kunci idempotensi sama untuk isi sama dan kunci baru untuk isi beda", async () => {
    setRole("ADMIN");
    mocks.saleReturnPreview.mockResolvedValue(PREVIEW_MANAGER);
    mocks.saleReturnCreate
      .mockRejectedValueOnce(new Error("Jaringan putus."))
      .mockRejectedValueOnce(new Error("Jaringan putus."))
      .mockResolvedValueOnce(CREATE_MANAGER);
    renderReturn(null);
    await fillReturnForm();
    const submit = screen.getByRole("button", { name: "Simpan Retur" });
    await waitFor(() => expect(submit).not.toBeDisabled());
    fireEvent.click(submit);
    expect(await screen.findByText("Jaringan putus.")).toBeInTheDocument();

    fireEvent.click(screen.getByRole("button", { name: "Coba lagi" }));
    await waitFor(() => expect(mocks.saleReturnCreate).toHaveBeenCalledTimes(2));
    expect(screen.getByText("Jaringan putus.")).toBeInTheDocument();

    fireEvent.change(screen.getByLabelText("Alasan retur"), {
      target: { value: "Alasan berbeda" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Simpan Retur" }));
    await waitFor(() => expect(mocks.saleReturnCreate).toHaveBeenCalledTimes(3));

    const [first, second, third] = mocks.saleReturnCreate.mock.calls.map(
      (call) => call[0],
    );
    expect(first.idempotencyKey).toBe(second.idempotencyKey);
    expect(first.idempotencyKey).not.toBe(third.idempotencyKey);
    expect(second.reason).toBe("Barang rusak");
    expect(third.reason).toBe("Alasan berbeda");
    expect(await screen.findByText("Retur Tersimpan")).toBeInTheDocument();
  });

  it("mengirim kunci baru setelah sukses untuk retur berikutnya", async () => {
    setRole("ADMIN");
    mocks.saleReturnCreate.mockResolvedValue(CREATE_MANAGER);
    renderReturn(null);
    await fillReturnForm();
    const submit = screen.getByRole("button", { name: "Simpan Retur" });
    await waitFor(() => expect(submit).not.toBeDisabled());
    fireEvent.click(submit);
    expect(await screen.findByText("Retur Tersimpan")).toBeInTheDocument();
    expect(mocks.saleReturnCreate).toHaveBeenCalledTimes(1);
    expect(mocks.saleReturnCreate.mock.calls[0][0].idempotencyKey).toBeTruthy();
  });
});

describe("SaleReturnPage galat & kas", () => {
  it.each([
    ["CSH03", "Buka kas terlebih dahulu."],
    ["CSH02", "Saldo kas laci tidak cukup."],
  ])("menampilkan pesan %s dari pratinjau dan menonaktifkan simpan", async (code, message) => {
    setRole("ADMIN");
    const { SaleReturnServiceError } = await import(
      "../services/saleReturnService"
    );
    mocks.saleReturnPreview.mockRejectedValue(
      new SaleReturnServiceError(message, code),
    );
    renderReturn(null);
    const input = await screen.findByLabelText("Jumlah retur Beras Pandan Wangi");
    fireEvent.change(input, { target: { value: "1" } });
    expect(await screen.findByText(message)).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Simpan Retur" })).toBeDisabled();
  });

  it("menampilkan tombol Buka Kas saat pratinjau tunai membutuhkan kas terbuka", async () => {
    setRole("ADMIN");
    mocks.saleReturnPreview.mockResolvedValue({
      ...PREVIEW_MANAGER,
      cashSessionOpen: false,
      canSubmit: false,
    });
    renderReturn(null);
    const input = await screen.findByLabelText("Jumlah retur Beras Pandan Wangi");
    fireEvent.change(input, { target: { value: "1" } });
    expect(
      await screen.findByText("Buka kas terlebih dahulu."),
    ).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Buka Kas" })).toHaveAttribute(
      "href",
      "/kas",
    );
    expect(screen.getByRole("button", { name: "Simpan Retur" })).toBeDisabled();
  });

  it("mempertahankan Buka Kas untuk CSH03 dan Coba lagi untuk galat pratinjau lain", async () => {
    setRole("ADMIN");
    const { SaleReturnServiceError } = await import(
      "../services/saleReturnService"
    );
    mocks.saleReturnPreview
      .mockRejectedValueOnce(
        new SaleReturnServiceError("Buka kas terlebih dahulu.", "CSH03"),
      )
      .mockRejectedValueOnce(
        new SaleReturnServiceError("Gagal memuat pratinjau retur."),
      )
      .mockResolvedValueOnce(PREVIEW_MANAGER);
    renderReturn(null);
    const input = await screen.findByLabelText("Jumlah retur Beras Pandan Wangi");
    fireEvent.change(input, { target: { value: "1" } });
    expect(
      await screen.findByRole("link", { name: "Buka Kas" }),
    ).toHaveAttribute("href", "/kas");
    fireEvent.change(input, { target: { value: "2" } });
    expect(
      await screen.findByText("Gagal memuat pratinjau retur."),
    ).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Coba lagi" }));
    expect(
      (await screen.findAllByText("Rp15.000")).length,
    ).toBeGreaterThanOrEqual(1);
  });

  it("menampilkan galat simpan: CSH03 dengan Buka Kas, CSH02 dengan Coba lagi, IDE01 tanpa Coba lagi", async () => {
    setRole("ADMIN");
    const { SaleReturnServiceError } = await import(
      "../services/saleReturnService"
    );
    mocks.saleReturnCreate.mockRejectedValueOnce(
      new SaleReturnServiceError("Buka kas terlebih dahulu.", "CSH03"),
    );
    const first = renderReturn(null);
    await fillReturnForm();
    const submit = screen.getByRole("button", { name: "Simpan Retur" });
    await waitFor(() => expect(submit).not.toBeDisabled());
    fireEvent.click(submit);
    expect(
      await screen.findByRole("link", { name: "Buka Kas" }),
    ).toHaveAttribute("href", "/kas");
    expect(
      screen.queryByRole("button", { name: "Coba lagi" }),
    ).not.toBeInTheDocument();
    first.unmount();

    mocks.saleReturnPreview.mockResolvedValue(PREVIEW_MANAGER);
    mocks.saleReturnCreate.mockReset();
    mocks.saleReturnCreate
      .mockRejectedValueOnce(
        new SaleReturnServiceError("Saldo kas laci tidak cukup.", "CSH02"),
      )
      .mockResolvedValueOnce(CREATE_MANAGER);
    const second = renderReturn(null);
    await fillReturnForm();
    const submit2 = screen.getByRole("button", { name: "Simpan Retur" });
    await waitFor(() => expect(submit2).not.toBeDisabled());
    fireEvent.click(submit2);
    expect(
      await screen.findByText("Saldo kas laci tidak cukup."),
    ).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Coba lagi" }));
    expect(await screen.findByText("Retur Tersimpan")).toBeInTheDocument();
    second.unmount();

    mocks.saleReturnCreate.mockReset();
    mocks.saleReturnCreate.mockRejectedValue(
      new SaleReturnServiceError(
        "Kunci idempotensi sudah dipakai untuk permintaan berbeda. Muat ulang halaman lalu coba lagi.",
        "IDE01",
      ),
    );
    renderReturn(null);
    await fillReturnForm();
    const submit3 = screen.getByRole("button", { name: "Simpan Retur" });
    await waitFor(() => expect(submit3).not.toBeDisabled());
    fireEvent.click(submit3);
    expect(
      await screen.findByText(
        "Kunci idempotensi sudah dipakai untuk permintaan berbeda. Muat ulang halaman lalu coba lagi.",
      ),
    ).toBeInTheDocument();
    expect(
      screen.queryByRole("button", { name: "Coba lagi" }),
    ).not.toBeInTheDocument();
  });

  it.each([
    ["RET01", "Retur melewati batas 5 hari kalender sejak tanggal penjualan."],
    ["RET02", "Kuantitas retur melebihi sisa kuantitas baris penjualan."],
    ["RET03", "Penjualan sudah dibatalkan, tidak dapat diretur."],
    ["RET04", "Data retur tidak valid."],
    ["MD02", "Data yang dikirim belum lengkap atau tidak valid."],
    ["MD03", "Data tidak ditemukan."],
    ["AUTH2", "Anda tidak memiliki izin untuk tindakan ini."],
  ])("menampilkan pesan galat %s saat menyimpan", async (code, message) => {
    setRole("ADMIN");
    const { SaleReturnServiceError } = await import(
      "../services/saleReturnService"
    );
    mocks.saleReturnCreate.mockRejectedValue(
      new SaleReturnServiceError(message, code),
    );
    mocks.saleReturnableGet.mockResolvedValue(RETURNABLE);
    renderReturn(null);
    await fillReturnForm();
    const submit = screen.getByRole("button", { name: "Simpan Retur" });
    await waitFor(() => expect(submit).not.toBeDisabled());
    fireEvent.click(submit);
    expect(await screen.findByText(message)).toBeInTheDocument();
  });

  it.each([
    ["APR01", "Persetujuan tidak ditemukan."],
    ["APR02", "Persetujuan sudah dipakai."],
    ["APR04", "Persetujuan tidak cocok dengan tindakan, objek, atau nominal."],
  ])("menampilkan pesan %s dan membuka ulang persetujuan kasir", async (code, message) => {
    const { SaleReturnServiceError } = await import(
      "../services/saleReturnService"
    );
    mocks.saleReturnPreview.mockResolvedValue(PREVIEW_CASHIER);
    mocks.saleReturnCreate
      .mockRejectedValueOnce(new SaleReturnServiceError(message, code))
      .mockResolvedValueOnce(CREATE_CASHIER);
    renderReturn();
    await fillReturnForm();
    const submit = screen.getByRole("button", { name: "Minta Persetujuan" });
    await waitFor(() => expect(submit).not.toBeDisabled());
    fireEvent.click(submit);
    fireEvent.click(await screen.findByRole("button", { name: "Setujui Persetujuan" }));
    expect(await screen.findByText(message)).toBeInTheDocument();
    expect(
      await screen.findByRole("dialog", { name: "Modal Persetujuan" }),
    ).toBeInTheDocument();
  });

  it("mengosongkan sesi dan mengarahkan ke /kasir saat SES02/SES03", async () => {
    setRole("ADMIN");
    const { SaleReturnServiceError } = await import(
      "../services/saleReturnService"
    );
    mocks.saleReturnPreview.mockRejectedValue(
      new SaleReturnServiceError(
        "Sesi kasir tidak lagi aktif. Silakan mulai sesi kasir kembali.",
        "SES02",
      ),
    );
    renderReturn(null);
    const input = await screen.findByLabelText("Jumlah retur Beras Pandan Wangi");
    fireEvent.change(input, { target: { value: "1" } });
    expect(await screen.findByText("HALAMAN KASIR")).toBeInTheDocument();
  });

  it("menampilkan pesan SES03 saat menyimpan dan mengarahkan ke /kasir", async () => {
    setRole("ADMIN");
    const { SaleReturnServiceError } = await import(
      "../services/saleReturnService"
    );
    mocks.saleReturnCreate.mockRejectedValue(
      new SaleReturnServiceError(
        "Sesi kasir telah kedaluwarsa. Silakan mulai sesi kasir kembali.",
        "SES03",
      ),
    );
    renderReturn(null);
    await fillReturnForm();
    const submit = screen.getByRole("button", { name: "Simpan Retur" });
    await waitFor(() => expect(submit).not.toBeDisabled());
    fireEvent.click(submit);
    expect(await screen.findByText("HALAMAN KASIR")).toBeInTheDocument();
  });
});
