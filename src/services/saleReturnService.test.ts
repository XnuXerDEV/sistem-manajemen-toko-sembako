import { beforeEach, describe, expect, it, vi } from "vitest";
import { RpcFormatError } from "./rpcService";
import {
  SaleReturnServiceError,
  describeSaleReturnError,
  saleReturnCreate,
  saleReturnGet,
  saleReturnList,
  saleReturnPreview,
  saleReturnableGet,
  saleVoid,
  saleVoidGet,
  saleVoidList,
  saleVoidPreview,
} from "./saleReturnService";

const mocks = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("../lib/supabase", () => ({ supabase: { rpc: mocks.rpc } }));

beforeEach(() => {
  vi.clearAllMocks();
});

function ok<T>(data: T) {
  return { data: { ok: true, data }, error: null };
}

function deny(
  code: string,
  message: string,
  extra: Record<string, unknown> = {},
) {
  return { data: { ok: false, error: { code, message, ...extra } }, error: null };
}

async function catchError(promise: Promise<unknown>): Promise<SaleReturnServiceError> {
  try {
    await promise;
  } catch (cause) {
    if (cause instanceof SaleReturnServiceError) return cause;
    throw cause;
  }
  throw new Error("Seharusnya gagal.");
}

const CASHIER = { cashierSessionId: "cs-1", epoch: 7 };

/* -------------------------------------------------------------------------- */
/* Fixture bentuk keluaran nyata migration                                    */
/* -------------------------------------------------------------------------- */

const RETURNABLE_DATA = {
  sale_id: "sale-1",
  sale_number: "SAL-202612-014",
  sold_at: "2026-12-16T02:22:00Z",
  status: "POSTED",
  return_deadline: "2026-12-21",
  eligible: true,
  reason_code: null,
  items: [
    {
      sale_item_id: "si-1",
      line_no: 1,
      product_id: "p-1",
      sku: "BRG-001",
      product_name: "Beras Pandan Wangi",
      unit_id: "u-kg",
      unit_name: "Kilogram",
      quantity: 1.5,
      returned_quantity: 0.5,
      returnable_quantity: 1,
      unit_price_effective: 11300.0,
      eligible: true,
      reason_code: null,
    },
  ],
};

const PREVIEW_DATA_MANAGER = {
  sale_id: "sale-1",
  sale_number: "SAL-202612-014",
  refund_method: "CASH",
  items: [
    {
      sale_item_id: "si-1",
      product_id: "p-1",
      sku: "BRG-001",
      product_name: "Beras Pandan Wangi",
      unit_id: "u-kg",
      unit_name: "Kilogram",
      quantity: 1,
      base_quantity: 1,
      condition: "SELLABLE",
      refund_amount: 16950,
    },
  ],
  refund_total: 16950,
  rounding_refunded: 0,
  credit_reduction: 0,
  payout_amount: 16950,
  receivable_remaining_before: 0,
  is_full_return: false,
  cash_session_open: true,
  cash_available_ok: true,
  approvals_required: [],
  can_submit: true,
};

const PREVIEW_SUBJECT = {
  op: "SALE_RETURN",
  sale_id: "sale-1",
  items_hash: "abc123",
  method: "CASH",
};

const PREVIEW_DATA_CASHIER = {
  ...PREVIEW_DATA_MANAGER,
  approvals_required: [
    {
      action: "RETURN",
      subject: PREVIEW_SUBJECT,
      amount: 16950,
    },
  ],
};

const CREATE_DATA_MANAGER = {
  return_id: "ret-1",
  return_number: "RET-202612-001",
  sale_id: "sale-1",
  sale_number: "SAL-202612-014",
  returned_at: "2026-12-16T03:00:00Z",
  reason: "Barang rusak",
  refund_method: "CASH",
  refund_total: 16950,
  credit_reduction: 0,
  payout_amount: 16950,
  rounding_refunded: 0,
  is_full_return: false,
  cash_session_id: "cs-1",
  items: [
    {
      sale_item_id: "si-1",
      product_id: "p-1",
      sku: "BRG-001",
      product_name: "Beras Pandan Wangi",
      unit_id: "u-kg",
      unit_name: "Kilogram",
      quantity: 1,
      base_quantity: 1,
      condition: "UNSELLABLE",
      refund_amount: 16950,
      loss_amount: 9300,
      allocations: [
        {
          sale_batch_allocation_id: "sba-1",
          original_batch_id: "b-1",
          batch_code: "B-0194",
          expires_at: "2027-01-01",
          quantity: 1,
          unit_cost: 9300,
        },
      ],
    },
  ],
  loss_amount: 9300,
};

const CREATE_DATA_CASHIER = {
  return_id: "ret-1",
  return_number: "RET-202612-001",
  sale_id: "sale-1",
  sale_number: "SAL-202612-014",
  returned_at: "2026-12-16T03:00:00Z",
  reason: "Barang rusak",
  refund_method: "CASH",
  refund_total: 16950,
  credit_reduction: 0,
  payout_amount: 16950,
  rounding_refunded: 0,
  is_full_return: false,
  cash_session_id: "cs-1",
  items: [
    {
      sale_item_id: "si-1",
      product_id: "p-1",
      quantity: 1,
      condition: "SELLABLE",
      refund_amount: 16950,
    },
  ],
};

const RETURN_GET_MANAGER = {
  return_id: "ret-1",
  return_number: "RET-202612-001",
  sale_id: "sale-1",
  sale_number: "SAL-202612-014",
  returned_at: "2026-12-16T03:00:00Z",
  returned_by: "u-cashier",
  returned_by_name: "Siti Rahma",
  customer_id: null,
  reason: "Barang rusak",
  refund_method: "CASH",
  refund_total: 16950,
  credit_reduction: 0,
  payout_amount: 16950,
  rounding_refunded: 0,
  is_full_return: false,
  items: [
    {
      sale_item_id: "si-1",
      product_id: "p-1",
      sku: "BRG-001",
      product_name: "Beras Pandan Wangi",
      quantity: 1,
      base_quantity: 1,
      condition: "UNSELLABLE",
      refund_amount: 16950,
      loss_amount: 9300,
      allocations: [
        {
          sale_batch_allocation_id: "sba-1",
          original_batch_id: "b-1",
          original_batch_code: "B-0194",
          new_batch_id: "b-2",
          new_batch_code: "B-0195",
          new_batch_status: "QUARANTINE",
          quantity: 1,
          unit_cost: 9300,
          expires_at: "2027-01-01",
        },
      ],
    },
  ],
  loss_amount: 9300,
};

const RETURN_GET_CASHIER = {
  return_id: "ret-1",
  return_number: "RET-202612-001",
  sale_id: "sale-1",
  sale_number: "SAL-202612-014",
  returned_at: "2026-12-16T03:00:00Z",
  returned_by: "u-cashier",
  returned_by_name: "Siti Rahma",
  customer_id: null,
  reason: "Barang rusak",
  refund_method: "TRANSFER",
  refund_total: 16950,
  credit_reduction: 0,
  payout_amount: 16950,
  rounding_refunded: 0,
  is_full_return: false,
  items: [
    {
      sale_item_id: "si-1",
      product_id: "p-1",
      product_name: "Beras Pandan Wangi",
      quantity: 1,
      condition: "SELLABLE",
      refund_amount: 16950,
    },
  ],
};

const RETURN_LIST_MANAGER = {
  items: [
    {
      return_id: "ret-1",
      return_number: "RET-202612-001",
      sale_id: "sale-1",
      sale_number: "SAL-202612-014",
      returned_at: "2026-12-16T03:00:00Z",
      returned_by: "u-cashier",
      returned_by_name: "Siti Rahma",
      refund_method: "CASH",
      refund_total: 16950,
      credit_reduction: 0,
      payout_amount: 16950,
      rounding_refunded: 0,
      reason: "Barang rusak",
      loss_amount: 9300,
    },
  ],
  total: 1,
  limit: 20,
  offset: 0,
};

const VOID_PREVIEW_DATA = {
  sale_id: "sale-1",
  sale_number: "SAL-202612-014",
  sold_at: "2026-12-16T02:22:00Z",
  status: "POSTED",
  total_final: 30500,
  cash_refund: 15500,
  non_cash_refund: { qris: 10000, transfer: 5000 },
  non_cash_refund_total: 15000,
  credit_cancelled: 0,
  cash_session_open: true,
  cash_available_ok: true,
  approvals_required: [],
  can_void: true,
  reason: null,
};

const VOID_RESULT = {
  void_id: "void-1",
  void_number: "VOID-202612-003",
  sale_id: "sale-1",
  sale_number: "SAL-202612-014",
  voided_at: "2026-12-16T03:10:00Z",
  voided_by: "u-admin",
  reason: "Salah input jumlah barang",
  total_final: 30500,
  cash_refund: 15500,
  non_cash_refund: 15000,
  non_cash_refund_qris: 10000,
  non_cash_refund_transfer: 5000,
  credit_cancelled: 0,
  cash_session_id: "cs-1",
  has_approval: false,
};

const VOID_DETAIL = {
  ...VOID_RESULT,
  sold_at: "2026-12-16T02:22:00Z",
  voided_by_name: "Budi Admin",
};

const VOID_LIST = {
  items: [
    {
      void_id: "void-1",
      void_number: "VOID-202612-003",
      sale_id: "sale-1",
      sale_number: "SAL-202612-014",
      voided_at: "2026-12-16T03:10:00Z",
      voided_by: "u-admin",
      voided_by_name: "Budi Admin",
      reason: "Salah input jumlah barang",
      total_final: 30500,
      cash_refund: 15500,
      non_cash_refund: 15000,
      credit_cancelled: 0,
      cash_session_id: "cs-1",
      has_approval: false,
      non_cash_refund_qris: 10000,
      non_cash_refund_transfer: 5000,
    },
  ],
  total: 1,
  limit: 20,
  offset: 0,
};

/* -------------------------------------------------------------------------- */
/* sale_returnable_get                                                        */
/* -------------------------------------------------------------------------- */

describe("sale_returnable_get", () => {
  it("memparse hasil dan mengirim argumen sesi kasir", async () => {
    mocks.rpc.mockResolvedValue(ok(RETURNABLE_DATA));
    const result = await saleReturnableGet("sale-1", CASHIER);
    expect(mocks.rpc).toHaveBeenCalledWith("sale_returnable_get", {
      p_sale_id: "sale-1",
      p_cashier_session_id: "cs-1",
      p_epoch: "7",
    });
    expect(result).toEqual({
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
          quantity: "1.5",
          returnedQuantity: "0.5",
          returnableQuantity: "1",
          unitPriceEffective: "11300",
          eligible: true,
          reasonCode: null,
        },
      ],
    });
  });

  it("manajer mengirim sesi null dan membaca reason_code", async () => {
    mocks.rpc.mockResolvedValue(
      ok({
        ...RETURNABLE_DATA,
        eligible: false,
        reason_code: "RET01",
        items: [
          {
            ...RETURNABLE_DATA.items[0],
            unit_price_effective: 10000.5,
            eligible: false,
            reason_code: "RET01",
          },
        ],
      }),
    );
    const result = await saleReturnableGet("sale-1");
    expect(mocks.rpc).toHaveBeenCalledWith("sale_returnable_get", {
      p_sale_id: "sale-1",
      p_cashier_session_id: null,
      p_epoch: null,
    });
    expect(result.reasonCode).toBe("RET01");
    expect(result.items[0].unitPriceEffective).toBe("10001");
    expect(result.items[0].reasonCode).toBe("RET01");
  });

  it("meneruskan pesan galat penjualan tidak ditemukan", async () => {
    mocks.rpc.mockResolvedValue(
      deny("MD03", "Penjualan tidak ditemukan.", { sale_id: "sale-1" }),
    );
    const error = await catchError(saleReturnableGet("sale-1"));
    expect(error.code).toBe("MD03");
    expect(error.message).toBe("Penjualan tidak ditemukan.");
    expect(error.details).toEqual({ sale_id: "sale-1" });
  });

  it("galat kunci wajib hilang jelas", async () => {
    const { sale_number: _omit, ...withoutNumber } = RETURNABLE_DATA;
    mocks.rpc.mockResolvedValue(ok(withoutNumber));
    await expect(saleReturnableGet("sale-1")).rejects.toThrow(RpcFormatError);
    await expect(saleReturnableGet("sale-1")).rejects.toThrow(
      "Format sale_number dari server tidak valid.",
    );
  });
});

/* -------------------------------------------------------------------------- */
/* sale_return_preview                                                        */
/* -------------------------------------------------------------------------- */

describe("sale_return_preview", () => {
  it("mengirim items apa adanya dan memparse persetujuan server", async () => {
    mocks.rpc.mockResolvedValue(ok(PREVIEW_DATA_CASHIER));
    const result = await saleReturnPreview({
      saleId: "sale-1",
      items: [{ saleItemId: "si-1", quantity: "1", condition: "SELLABLE" }],
      refundMethod: "CASH",
      cashierSession: CASHIER,
    });
    expect(mocks.rpc).toHaveBeenCalledWith("sale_return_preview", {
      p_sale_id: "sale-1",
      p_items: [{ sale_item_id: "si-1", quantity: "1", condition: "SELLABLE" }],
      p_refund_method: "CASH",
      p_cashier_session_id: "cs-1",
      p_epoch: "7",
    });
    expect(result.refundTotal).toBe("16950");
    expect(result.payoutAmount).toBe("16950");
    expect(result.approvalsRequired).toEqual([
      { action: "RETURN", subject: PREVIEW_SUBJECT, amount: "16950" },
    ]);
    expect(result.canSubmit).toBe(true);
    expect(result.items[0].refundAmount).toBe("16950");
  });

  it("manajer menerima approvals_required kosong tanpa argumen sesi", async () => {
    mocks.rpc.mockResolvedValue(ok(PREVIEW_DATA_MANAGER));
    const result = await saleReturnPreview({
      saleId: "sale-1",
      items: [{ saleItemId: "si-1", quantity: "1", condition: "UNSELLABLE" }],
      refundMethod: "TRANSFER",
    });
    expect(mocks.rpc).toHaveBeenCalledWith("sale_return_preview", {
      p_sale_id: "sale-1",
      p_items: [{ sale_item_id: "si-1", quantity: "1", condition: "UNSELLABLE" }],
      p_refund_method: "TRANSFER",
      p_cashier_session_id: null,
      p_epoch: null,
    });
    expect(result.approvalsRequired).toEqual([]);
    expect(result.refundMethod).toBe("CASH");
  });

  it("galat RET04 mempertahankan pesan server", async () => {
    mocks.rpc.mockResolvedValue(
      deny("RET04", "Kuantitas retur harus positif maksimal tiga desimal."),
    );
    const error = await catchError(
      saleReturnPreview({
        saleId: "sale-1",
        items: [{ saleItemId: "si-1", quantity: "0", condition: "SELLABLE" }],
        refundMethod: "CASH",
      }),
    );
    expect(error.code).toBe("RET04");
    expect(error.message).toBe(
      "Kuantitas retur harus positif maksimal tiga desimal.",
    );
  });

  it("galat kunci wajib hilang jelas", async () => {
    const { cash_available_ok: _omit, ...withoutKey } = PREVIEW_DATA_MANAGER;
    mocks.rpc.mockResolvedValue(ok(withoutKey));
    await expect(
      saleReturnPreview({
        saleId: "sale-1",
        items: [{ saleItemId: "si-1", quantity: "1", condition: "SELLABLE" }],
        refundMethod: "CASH",
      }),
    ).rejects.toThrow("Format cash_available_ok dari server tidak valid.");
  });
});

/* -------------------------------------------------------------------------- */
/* sale_return_create                                                         */
/* -------------------------------------------------------------------------- */

describe("sale_return_create", () => {
  it("manajer menerima baris lengkap dengan alokasi batch dan kerugian", async () => {
    mocks.rpc.mockResolvedValue(ok(CREATE_DATA_MANAGER));
    const result = await saleReturnCreate({
      saleId: "sale-1",
      items: [{ saleItemId: "si-1", quantity: "1", condition: "UNSELLABLE" }],
      refundMethod: "CASH",
      reason: "Barang rusak",
      approvalId: null,
      idempotencyKey: "idem-1",
    });
    expect(mocks.rpc).toHaveBeenCalledWith("sale_return_create", {
      p_sale_id: "sale-1",
      p_items: [{ sale_item_id: "si-1", quantity: "1", condition: "UNSELLABLE" }],
      p_refund_method: "CASH",
      p_reason: "Barang rusak",
      p_approval_id: null,
      p_idempotency_key: "idem-1",
      p_cashier_session_id: null,
      p_epoch: null,
    });
    expect(result.returnNumber).toBe("RET-202612-001");
    expect(result.lossAmount).toBe("9300");
    expect(result.cashSessionId).toBe("cs-1");
    expect(result.items).toEqual([
      {
        saleItemId: "si-1",
        productId: "p-1",
        quantity: "1",
        condition: "UNSELLABLE",
        refundAmount: "16950",
        sku: "BRG-001",
        productName: "Beras Pandan Wangi",
        unitId: "u-kg",
        unitName: "Kilogram",
        baseQuantity: "1",
        lossAmount: "9300",
        allocations: [
          {
            saleBatchAllocationId: "sba-1",
            originalBatchId: "b-1",
            batchCode: "B-0194",
            expiresAt: "2027-01-01",
            quantity: "1",
            unitCost: "9300",
          },
        ],
      },
    ]);
  });

  it("kasir menerima baris tanpa HPP/batch dan lossAmount null", async () => {
    mocks.rpc.mockResolvedValue(ok(CREATE_DATA_CASHIER));
    const result = await saleReturnCreate({
      saleId: "sale-1",
      items: [{ saleItemId: "si-1", quantity: "1", condition: "SELLABLE" }],
      refundMethod: "CASH",
      reason: "Barang rusak",
      approvalId: "apr-1",
      idempotencyKey: "idem-2",
      cashierSession: { cashierSessionId: "cs-1", epoch: "7" },
    });
    expect(mocks.rpc).toHaveBeenCalledWith("sale_return_create", {
      p_sale_id: "sale-1",
      p_items: [{ sale_item_id: "si-1", quantity: "1", condition: "SELLABLE" }],
      p_refund_method: "CASH",
      p_reason: "Barang rusak",
      p_approval_id: "apr-1",
      p_idempotency_key: "idem-2",
      p_cashier_session_id: "cs-1",
      p_epoch: "7",
    });
    expect(result.lossAmount).toBeNull();
    expect(result.items).toEqual([
      {
        saleItemId: "si-1",
        productId: "p-1",
        quantity: "1",
        condition: "SELLABLE",
        refundAmount: "16950",
      },
    ]);
  });

  it.each([
    ["APR01", "Persetujuan tidak ditemukan."],
    ["APR02", "Persetujuan sudah dipakai."],
    ["APR03", "Persetujuan sudah kedaluwarsa."],
    ["APR04", "Persetujuan tidak cocok dengan tindakan, objek, atau nominal."],
    ["CSH03", "Buka kas terlebih dahulu."],
    ["CSH02", "Saldo kas laci tidak cukup."],
    ["RET01", "Retur melewati batas 5 hari kalender sejak tanggal penjualan."],
    ["RET02", "Kuantitas retur melebihi sisa kuantitas baris penjualan."],
    [
      "IDE01",
      "Kunci idempotensi sudah dipakai untuk permintaan berbeda. Muat ulang halaman lalu coba lagi.",
    ],
    ["SES02", "Sesi kasir tidak lagi aktif. Silakan mulai sesi kasir kembali."],
    ["SES03", "Sesi kasir telah kedaluwarsa. Silakan mulai sesi kasir kembali."],
  ])("memetakan galat %s ke pesan Indonesia", async (code, message) => {
    mocks.rpc.mockResolvedValue(deny(code, "server raw"));
    const error = await catchError(
      saleReturnCreate({
        saleId: "sale-1",
        items: [{ saleItemId: "si-1", quantity: "1", condition: "SELLABLE" }],
        refundMethod: "CASH",
        reason: "Barang rusak",
        approvalId: "apr-1",
        idempotencyKey: "idem-3",
        cashierSession: CASHIER,
      }),
    );
    expect(error.code).toBe(code);
    expect(error.message).toBe(message);
  });

  it("RET03 penjualan tidak POSTED menjadi pesan sudah dibatalkan", async () => {
    mocks.rpc.mockResolvedValue(
      deny("RET03", "Penjualan tidak ditemukan atau tidak berstatus POSTED."),
    );
    const error = await catchError(
      saleReturnCreate({
        saleId: "sale-1",
        items: [{ saleItemId: "si-1", quantity: "1", condition: "SELLABLE" }],
        refundMethod: "CASH",
        reason: "Barang rusak",
        approvalId: null,
        idempotencyKey: "idem-4",
      }),
    );
    expect(error.message).toBe(
      "Penjualan sudah dibatalkan, tidak dapat diretur.",
    );
  });

  it("galat MD02 manajer dengan approval mempertahankan pesan server", async () => {
    mocks.rpc.mockResolvedValue(
      deny(
        "MD02",
        "Persetujuan tidak diperlukan untuk retur oleh pemilik atau admin.",
      ),
    );
    const error = await catchError(
      saleReturnCreate({
        saleId: "sale-1",
        items: [{ saleItemId: "si-1", quantity: "1", condition: "SELLABLE" }],
        refundMethod: "CASH",
        reason: "Barang rusak",
        approvalId: "apr-1",
        idempotencyKey: "idem-5",
      }),
    );
    expect(error.code).toBe("MD02");
    expect(error.message).toBe(
      "Persetujuan tidak diperlukan untuk retur oleh pemilik atau admin.",
    );
  });

  it("galat kunci wajib hilang jelas", async () => {
    const { payout_amount: _omit, ...withoutKey } = CREATE_DATA_CASHIER;
    mocks.rpc.mockResolvedValue(ok(withoutKey));
    await expect(
      saleReturnCreate({
        saleId: "sale-1",
        items: [{ saleItemId: "si-1", quantity: "1", condition: "SELLABLE" }],
        refundMethod: "CASH",
        reason: "Barang rusak",
        approvalId: null,
        idempotencyKey: "idem-6",
      }),
    ).rejects.toThrow("Format payout_amount dari server tidak valid.");
  });
});

/* -------------------------------------------------------------------------- */
/* sale_return_get & sale_return_list                                         */
/* -------------------------------------------------------------------------- */

describe("sale_return_get", () => {
  it("manajer memparse alokasi batch asal dan batch baru", async () => {
    mocks.rpc.mockResolvedValue(ok(RETURN_GET_MANAGER));
    const result = await saleReturnGet("ret-1", CASHIER);
    expect(mocks.rpc).toHaveBeenCalledWith("sale_return_get", {
      p_return_id: "ret-1",
      p_cashier_session_id: "cs-1",
      p_epoch: "7",
    });
    expect(result.returnedByName).toBe("Siti Rahma");
    expect(result.customerId).toBeNull();
    expect(result.lossAmount).toBe("9300");
    expect(result.items).toEqual([
      {
        saleItemId: "si-1",
        productId: "p-1",
        productName: "Beras Pandan Wangi",
        quantity: "1",
        condition: "UNSELLABLE",
        refundAmount: "16950",
        sku: "BRG-001",
        baseQuantity: "1",
        lossAmount: "9300",
        allocations: [
          {
            saleBatchAllocationId: "sba-1",
            originalBatchId: "b-1",
            originalBatchCode: "B-0194",
            newBatchId: "b-2",
            newBatchCode: "B-0195",
            newBatchStatus: "QUARANTINE",
            quantity: "1",
            unitCost: "9300",
            expiresAt: "2027-01-01",
          },
        ],
      },
    ]);
  });

  it("kasir tidak menerima kunci kerugian/batch", async () => {
    mocks.rpc.mockResolvedValue(ok(RETURN_GET_CASHIER));
    const result = await saleReturnGet("ret-1");
    expect(result.lossAmount).toBeNull();
    expect(result.items).toEqual([
      {
        saleItemId: "si-1",
        productId: "p-1",
        productName: "Beras Pandan Wangi",
        quantity: "1",
        condition: "SELLABLE",
        refundAmount: "16950",
      },
    ]);
    expect("allocations" in result.items[0]).toBe(false);
  });

  it("galat MD03 retur tidak ditemukan", async () => {
    mocks.rpc.mockResolvedValue(
      deny("MD03", "Retur penjualan tidak ditemukan.", { return_id: "ret-x" }),
    );
    const error = await catchError(saleReturnGet("ret-x"));
    expect(error.code).toBe("MD03");
    expect(error.message).toBe("Retur penjualan tidak ditemukan.");
  });

  it("galat kunci wajib hilang jelas", async () => {
    const { returned_by_name: _omit, ...withoutKey } = RETURN_GET_CASHIER;
    mocks.rpc.mockResolvedValue(ok(withoutKey));
    await expect(saleReturnGet("ret-1")).rejects.toThrow(
      "Format returned_by_name dari server tidak valid.",
    );
  });
});

describe("sale_return_list", () => {
  it("memparse halaman retur manajer dengan filter dan paginasi", async () => {
    mocks.rpc.mockResolvedValue(ok(RETURN_LIST_MANAGER));
    const page = await saleReturnList({
      saleId: "sale-1",
      from: "2026-12-01",
      to: "2026-12-31",
      limit: 20,
      offset: 0,
    });
    expect(mocks.rpc).toHaveBeenCalledWith("sale_return_list", {
      p_sale_id: "sale-1",
      p_from: "2026-12-01",
      p_to: "2026-12-31",
      p_limit: 20,
      p_offset: 0,
      p_cashier_session_id: null,
      p_epoch: null,
    });
    expect(page.total).toBe(1);
    expect(page.items[0].returnNumber).toBe("RET-202612-001");
    expect(page.items[0].lossAmount).toBe("9300");
    expect(page.items[0].refundTotal).toBe("16950");
  });

  it("kasir mengirim sesi dan menerima lossAmount null bila kunci absen", async () => {
    const cashierItem = {
      return_id: "ret-1",
      return_number: "RET-202612-001",
      sale_id: "sale-1",
      sale_number: "SAL-202612-014",
      returned_at: "2026-12-16T03:00:00Z",
      returned_by: "u-cashier",
      returned_by_name: "Siti Rahma",
      refund_method: "TRANSFER",
      refund_total: 16950,
      credit_reduction: 0,
      payout_amount: 16950,
      rounding_refunded: 0,
      reason: "Barang rusak",
    };
    mocks.rpc.mockResolvedValue(
      ok({ items: [cashierItem], total: 1, limit: 10, offset: 0 }),
    );
    const page = await saleReturnList({
      limit: 10,
      offset: 0,
      cashierSession: CASHIER,
    });
    expect(mocks.rpc).toHaveBeenCalledWith("sale_return_list", {
      p_sale_id: null,
      p_from: null,
      p_to: null,
      p_limit: 10,
      p_offset: 0,
      p_cashier_session_id: "cs-1",
      p_epoch: "7",
    });
    expect(page.items[0].lossAmount).toBeNull();
  });

  it("galat kunci wajib hilang jelas", async () => {
    mocks.rpc.mockResolvedValue(ok({ items: [], total: 0, limit: 20 }));
    await expect(saleReturnList()).rejects.toThrow(
      "Format offset dari server tidak valid.",
    );
  });
});

/* -------------------------------------------------------------------------- */
/* sale_void_preview                                                          */
/* -------------------------------------------------------------------------- */

describe("sale_void_preview", () => {
  it("memparse rincian pengembalian dan persetujuan kasir", async () => {
    const data = {
      ...VOID_PREVIEW_DATA,
      approvals_required: [
        {
          action: "VOID_CORRECTION",
          subject: { op: "SALE_VOID", sale_id: "sale-1" },
          amount: 30500,
        },
      ],
    };
    mocks.rpc.mockResolvedValue(ok(data));
    const result = await saleVoidPreview("sale-1", CASHIER);
    expect(mocks.rpc).toHaveBeenCalledWith("sale_void_preview", {
      p_sale_id: "sale-1",
      p_cashier_session_id: "cs-1",
      p_epoch: "7",
    });
    expect(result).toEqual({
      saleId: "sale-1",
      saleNumber: "SAL-202612-014",
      soldAt: "2026-12-16T02:22:00Z",
      status: "POSTED",
      totalFinal: "30500",
      cashRefund: "15500",
      nonCashRefund: { qris: "10000", transfer: "5000" },
      nonCashRefundTotal: "15000",
      creditCancelled: "0",
      cashSessionOpen: true,
      cashAvailableOk: true,
      approvalsRequired: [
        {
          action: "VOID_CORRECTION",
          subject: { op: "SALE_VOID", sale_id: "sale-1" },
          amount: "30500",
        },
      ],
      canVoid: true,
      reason: null,
    });
  });

  it("membaca reason CSH03/CSH02 dan can_void false", async () => {
    mocks.rpc.mockResolvedValue(
      ok({
        ...VOID_PREVIEW_DATA,
        cash_session_open: false,
        cash_available_ok: false,
        can_void: false,
        reason: "CSH03",
      }),
    );
    const result = await saleVoidPreview("sale-1");
    expect(result.canVoid).toBe(false);
    expect(result.reason).toBe("CSH03");
  });

  it.each([
    ["ALREADY_VOIDED", "Transaksi sudah dibatalkan."],
    ["HAS_RETURNS", "Transaksi sudah pernah diretur. Gunakan retur untuk sisanya."],
    [
      "RECEIVABLE_PAID",
      "Piutang transaksi ini sudah dibayar sebagian. Gunakan retur.",
    ],
    ["NOT_SAME_DAY", "Pembatalan hanya bisa di hari yang sama dengan penjualan."],
  ])("galat SAL02 %s menjadi penjelasan sesuai mockup", async (reason, message) => {
    mocks.rpc.mockResolvedValue(
      deny("SAL02", "Penjualan tidak dapat dibatalkan.", {
        sale_id: "sale-1",
        reason,
      }),
    );
    const error = await catchError(saleVoidPreview("sale-1"));
    expect(error.code).toBe("SAL02");
    expect(error.message).toBe(message);
    expect(error.details?.reason).toBe(reason);
  });

  it("galat kunci wajib hilang jelas", async () => {
    const { can_void: _omit, ...withoutKey } = VOID_PREVIEW_DATA;
    mocks.rpc.mockResolvedValue(ok(withoutKey));
    await expect(saleVoidPreview("sale-1")).rejects.toThrow(
      "Format can_void dari server tidak valid.",
    );
  });
});

/* -------------------------------------------------------------------------- */
/* sale_void                                                                  */
/* -------------------------------------------------------------------------- */

describe("sale_void", () => {
  it("memparse hasil pembatalan dan mengirim parameter lengkap", async () => {
    mocks.rpc.mockResolvedValue(ok(VOID_RESULT));
    const result = await saleVoid({
      saleId: "sale-1",
      reason: "Salah input jumlah barang",
      approvalId: "apr-9",
      idempotencyKey: "idem-void-1",
      cashierSession: CASHIER,
    });
    expect(mocks.rpc).toHaveBeenCalledWith("sale_void", {
      p_sale_id: "sale-1",
      p_reason: "Salah input jumlah barang",
      p_approval_id: "apr-9",
      p_idempotency_key: "idem-void-1",
      p_cashier_session_id: "cs-1",
      p_epoch: "7",
    });
    expect(result).toEqual({
      voidId: "void-1",
      voidNumber: "VOID-202612-003",
      saleId: "sale-1",
      saleNumber: "SAL-202612-014",
      voidedAt: "2026-12-16T03:10:00Z",
      voidedBy: "u-admin",
      reason: "Salah input jumlah barang",
      totalFinal: "30500",
      cashRefund: "15500",
      nonCashRefund: "15000",
      nonCashRefundQris: "10000",
      nonCashRefundTransfer: "5000",
      creditCancelled: "0",
      cashSessionId: "cs-1",
      hasApproval: false,
    });
  });

  it("cash_session_id null saat tunai Rp0", async () => {
    mocks.rpc.mockResolvedValue(
      ok({ ...VOID_RESULT, cash_refund: 0, cash_session_id: null }),
    );
    const result = await saleVoid({
      saleId: "sale-1",
      reason: "Salah input jumlah barang",
      approvalId: null,
      idempotencyKey: "idem-void-2",
    });
    expect(result.cashSessionId).toBeNull();
  });

  it("SAL02 dari create memakai details.reason", async () => {
    mocks.rpc.mockResolvedValue(
      deny("SAL02", "Penjualan tidak dapat dibatalkan.", {
        sale_id: "sale-1",
        reason: "HAS_RETURNS",
      }),
    );
    const error = await catchError(
      saleVoid({
        saleId: "sale-1",
        reason: "Salah input",
        approvalId: null,
        idempotencyKey: "idem-void-3",
      }),
    );
    expect(error.code).toBe("SAL02");
    expect(error.message).toBe(
      "Transaksi sudah pernah diretur. Gunakan retur untuk sisanya.",
    );
  });

  it.each([
    ["SAL04", "Alasan pembatalan wajib diisi minimal 3 karakter dan maksimal 500 karakter."],
    ["CSH02", "Saldo kas laci tidak cukup."],
    ["CSH03", "Buka kas terlebih dahulu."],
    ["APR01", "Persetujuan tidak ditemukan."],
    ["APR02", "Persetujuan sudah dipakai."],
    ["APR03", "Persetujuan sudah kedaluwarsa."],
    ["APR04", "Persetujuan tidak cocok dengan tindakan, objek, atau nominal."],
    ["SES02", "Sesi kasir tidak lagi aktif. Silakan mulai sesi kasir kembali."],
    ["SES03", "Sesi kasir telah kedaluwarsa. Silakan mulai sesi kasir kembali."],
    [
      "IDE01",
      "Kunci idempotensi sudah dipakai untuk permintaan berbeda. Muat ulang halaman lalu coba lagi.",
    ],
  ])("memetakan galat %s ke pesan Indonesia", async (code, message) => {
    mocks.rpc.mockResolvedValue(deny(code, "server raw"));
    const error = await catchError(
      saleVoid({
        saleId: "sale-1",
        reason: "Salah input",
        approvalId: "apr-1",
        idempotencyKey: "idem-void-4",
      }),
    );
    expect(error.code).toBe(code);
    expect(error.message).toBe(message);
  });

  it("galat AUTH2 dan MD02 mempertahankan pesan server", async () => {
    mocks.rpc.mockResolvedValueOnce(
      deny("AUTH2", "Kasir hanya boleh membatalkan penjualan miliknya sendiri."),
    );
    const auth = await catchError(
      saleVoid({
        saleId: "sale-1",
        reason: "Salah input",
        approvalId: "apr-1",
        idempotencyKey: "idem-void-5",
      }),
    );
    expect(auth.message).toBe(
      "Kasir hanya boleh membatalkan penjualan miliknya sendiri.",
    );
    mocks.rpc.mockResolvedValueOnce(
      deny(
        "MD02",
        "Persetujuan tidak diperlukan untuk pembatalan oleh pemilik atau admin.",
      ),
    );
    const md02 = await catchError(
      saleVoid({
        saleId: "sale-1",
        reason: "Salah input",
        approvalId: "apr-1",
        idempotencyKey: "idem-void-6",
      }),
    );
    expect(md02.message).toBe(
      "Persetujuan tidak diperlukan untuk pembatalan oleh pemilik atau admin.",
    );
  });

  it("galat kunci wajib hilang jelas", async () => {
    const { has_approval: _omit, ...withoutKey } = VOID_RESULT;
    mocks.rpc.mockResolvedValue(ok(withoutKey));
    await expect(
      saleVoid({
        saleId: "sale-1",
        reason: "Salah input",
        approvalId: null,
        idempotencyKey: "idem-void-7",
      }),
    ).rejects.toThrow("Format has_approval dari server tidak valid.");
  });
});

/* -------------------------------------------------------------------------- */
/* sale_void_get & sale_void_list                                             */
/* -------------------------------------------------------------------------- */

describe("sale_void_get & sale_void_list", () => {
  it("sale_void_get memparse detail pembatalan", async () => {
    mocks.rpc.mockResolvedValue(ok(VOID_DETAIL));
    const result = await saleVoidGet("void-1", CASHIER);
    expect(mocks.rpc).toHaveBeenCalledWith("sale_void_get", {
      p_void_id: "void-1",
      p_cashier_session_id: "cs-1",
      p_epoch: "7",
    });
    expect(result.voidedByName).toBe("Budi Admin");
    expect(result.soldAt).toBe("2026-12-16T02:22:00Z");
    expect(result.nonCashRefundQris).toBe("10000");
    expect(result.cashSessionId).toBe("cs-1");
    expect(result.hasApproval).toBe(false);
  });

  it("sale_void_get galat MD03 pembatalan tidak ditemukan", async () => {
    mocks.rpc.mockResolvedValue(
      deny("MD03", "Pembatalan penjualan tidak ditemukan.", { void_id: "void-x" }),
    );
    const error = await catchError(saleVoidGet("void-x"));
    expect(error.code).toBe("MD03");
    expect(error.message).toBe("Pembatalan penjualan tidak ditemukan.");
  });

  it("sale_void_get galat kunci wajib hilang jelas", async () => {
    const { void_number: _omit, ...withoutKey } = VOID_DETAIL;
    mocks.rpc.mockResolvedValue(ok(withoutKey));
    await expect(saleVoidGet("void-1")).rejects.toThrow(
      "Format void_number dari server tidak valid.",
    );
  });

  it("sale_void_list memparse halaman dan parameter filter", async () => {
    mocks.rpc.mockResolvedValue(ok(VOID_LIST));
    const page = await saleVoidList({
      saleId: "sale-1",
      from: "2026-12-01",
      to: "2026-12-31",
      limit: 20,
      offset: 0,
      cashierSession: CASHIER,
    });
    expect(mocks.rpc).toHaveBeenCalledWith("sale_void_list", {
      p_sale_id: "sale-1",
      p_from: "2026-12-01",
      p_to: "2026-12-31",
      p_limit: 20,
      p_offset: 0,
      p_cashier_session_id: "cs-1",
      p_epoch: "7",
    });
    expect(page).toEqual({
      items: [
        {
          voidId: "void-1",
          voidNumber: "VOID-202612-003",
          saleId: "sale-1",
          saleNumber: "SAL-202612-014",
          voidedAt: "2026-12-16T03:10:00Z",
          voidedBy: "u-admin",
          voidedByName: "Budi Admin",
          reason: "Salah input jumlah barang",
          totalFinal: "30500",
          cashRefund: "15500",
          nonCashRefund: "15000",
          nonCashRefundQris: "10000",
          nonCashRefundTransfer: "5000",
          creditCancelled: "0",
          cashSessionId: "cs-1",
          hasApproval: false,
        },
      ],
      total: 1,
      limit: 20,
      offset: 0,
    });
  });

  it("sale_void_list galat kunci wajib hilang jelas", async () => {
    mocks.rpc.mockResolvedValue(ok({ items: [], total: "x", limit: 20, offset: 0 }));
    await expect(saleVoidList()).rejects.toThrow(
      "Format total dari server tidak valid.",
    );
  });
});

/* -------------------------------------------------------------------------- */
/* Pemetaan galat umum                                                        */
/* -------------------------------------------------------------------------- */

describe("describeSaleReturnError", () => {
  it("mengembalikan null untuk kode tak dikenal tanpa pesan", () => {
    expect(describeSaleReturnError(undefined, "")).toBeNull();
  });

  it("SAL02 tanpa reason memakai pesan server", () => {
    expect(
      describeSaleReturnError("SAL02", "Penjualan tidak dapat dibatalkan."),
    ).toBe("Penjualan tidak dapat dibatalkan.");
  });

  it("RET03 kasir bukan pemilik mempertahankan pesan server", () => {
    expect(
      describeSaleReturnError(
        "RET03",
        "Kasir hanya boleh meretur penjualan miliknya sendiri.",
      ),
    ).toBe("Kasir hanya boleh meretur penjualan miliknya sendiri.");
  });
});
