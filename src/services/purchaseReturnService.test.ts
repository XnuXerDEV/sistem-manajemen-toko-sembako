import { beforeEach, describe, expect, it, vi } from "vitest";

const mocks = vi.hoisted(() => ({
  rpc: vi.fn(),
  getPurchase: vi.fn(),
}));

vi.mock("../lib/supabase", () => ({ supabase: { rpc: mocks.rpc } }));
vi.mock("./purchaseService", () => ({
  getPurchase: mocks.getPurchase,
}));

import {
  PurchaseReturnServiceError,
  describePurchaseReturnError,
  purchaseReturnGet,
  purchaseReturnList,
  purchaseReturnPreview,
  purchaseReturnableGet,
  purchaseReturnCreate,
  type PurchaseReturnItemInput,
} from "./purchaseReturnService";

/** Respons RPC sukses `{ok:true,data}` dari PostgREST/Supabase. */
const OK = (data: unknown) => ({ data: { ok: true, data }, error: null });
/** Respons RPC sukses dengan body JSON mentah persis seperti dikirim server. */
const OK_RAW = (jsonText: string) => ({
  data: { ok: true, data: JSON.parse(jsonText) as unknown },
  error: null,
});
const FAIL = (
  code: string,
  message: string,
  details?: Record<string, unknown>,
) => ({
  data: { ok: false, error: { code, message, ...(details ?? {}) } },
  error: null,
});

const PURCHASE_DETAIL = {
  purchaseId: "pur-1",
  docNumber: "PUR-202612-008",
  supplierName: "PT Sumber Pangan Jaya",
  items: [
    {
      purchaseItemId: "pi-1",
      productId: "p-1",
      productName: "Beras Pandan Wangi",
      sku: "BRG-001",
      unitId: "u-kg",
      unitCode: "kg",
      unitName: "Kilogram",
      quantity: "10",
      baseQuantity: "10",
      unitPrice: "295000",
      batchId: "b-1",
      batchCode: "B-0194",
    },
  ],
};

/**
 * Fixture keluaran ASLI `purchase_return_preview` (lihat
 * `fn_purchase_return_calculate` di 20261226100000_supplier_returns.sql):
 * tanpa product_name/sku/satuan/batch_code, ejaan `allocasi`, angka
 * kuantitas JSON number `10.000`, uang integer, is_full_return boolean.
 */
const RAW_PREVIEW = `{
  "purchase_id": "pur-1",
  "doc_number": "PUR-202612-008",
  "total_value": 590000,
  "payable_reduction": 400000,
  "refund_received": 190000,
  "is_full_return": false,
  "sisa_utang_sebelum": 1000000,
  "items": [
    {
      "purchase_item_id": "pi-1",
      "product_id": "p-1",
      "unit_id": "u-kg",
      "batch_id": "b-1",
      "quantity_beli": 10.000,
      "quantity_retur": 2.000,
      "base_quantity_retur": 2.000,
      "quantity_sisa": 8.000,
      "value_retur": 590000,
      "line_net": 2950000,
      "value_sisa": 2360000,
      "stok_tersedia": 3.000,
      "allocasi": []
    }
  ]
}`;

/**
 * Fixture keluaran ASLI `purchase_return_create`: `is_full_return` berupa
 * TEKS hasil `v_data ->> 'is_full_return'`.
 */
const RAW_CREATE = `{
  "return_id": "ret-1",
  "return_number": "PRT-202612-002",
  "purchase_id": "pur-1",
  "doc_number": "PUR-202612-008",
  "returned_at": "2026-12-20T08:00:00Z",
  "returned_by": "u-admin",
  "reason": "Barang rusak",
  "total_value": 590000,
  "payable_reduction": 400000,
  "refund_received": 190000,
  "is_full_return": "false",
  "idempotency_key": "idk-1"
}`;

/** Fixture keluaran ASLI `purchase_return_get`: nama tidak dikirim server. */
const RAW_GET = `{
  "return_id": "ret-1",
  "return_number": "PRT-202612-002",
  "purchase_id": "pur-1",
  "doc_number": "PUR-202612-008",
  "returned_at": "2026-12-20T08:00:00Z",
  "returned_by": "u-admin",
  "reason": "Barang rusak",
  "total_value": 590000,
  "payable_reduction": 400000,
  "refund_received": 190000,
  "is_full_return": false,
  "items": [
    {
      "purchase_return_item_id": "pri-1",
      "purchase_item_id": "pi-1",
      "product_id": "p-1",
      "batch_id": "b-1",
      "quantity": 2.000,
      "base_quantity": 2.000,
      "value": 590000
    }
  ],
  "allocations": [
    {
      "purchase_return_allocation_id": "pra-1",
      "purchase_return_item_id": "pri-1",
      "location_id": "loc-1",
      "quantity": 2.000,
      "stock_movement_id": "mov-1"
    }
  ]
}`;

/** Fixture keluaran ASLI `purchase_return_list`: tanpa item/nama/allocations. */
const RAW_LIST = `{
  "items": [
    {
      "return_id": "ret-1",
      "return_number": "PRT-202612-002",
      "purchase_id": "pur-1",
      "doc_number": "PUR-202612-008",
      "returned_at": "2026-12-20T08:00:00Z",
      "returned_by": "u-admin",
      "reason": "Barang rusak",
      "total_value": 590000,
      "payable_reduction": 400000,
      "refund_received": 190000
    }
  ],
  "total": 1,
  "limit": 50,
  "offset": 0
}`;

beforeEach(() => {
  vi.clearAllMocks();
  mocks.getPurchase.mockResolvedValue(PURCHASE_DETAIL);
});

describe("purchaseReturnService — kontrak keluaran server asli", () => {
  describe("purchaseReturnPreview", () => {
    const items: PurchaseReturnItemInput[] = [
      { purchaseItemId: "pi-1", quantity: "2.000" },
    ];

    it("parse keluaran asli (10.000, allocasi, tanpa nama) lalu gabungkan nama dari purchase_get", async () => {
      mocks.rpc.mockResolvedValue(OK_RAW(RAW_PREVIEW));

      const result = await purchaseReturnPreview("pur-1", items);

      expect(mocks.rpc).toHaveBeenCalledWith("purchase_return_preview", {
        p_purchase_id: "pur-1",
        p_items: [{ purchase_item_id: "pi-1", quantity: "2" }],
      });
      expect(mocks.getPurchase).toHaveBeenCalledWith("pur-1");
      expect(result).toMatchObject({
        purchaseId: "pur-1",
        docNumber: "PUR-202612-008",
        totalValue: "590000",
        payableReduction: "400000",
        refundReceived: "190000",
        isFullReturn: false,
        sisaUtangSebelum: "1000000",
      });
      expect(result.items).toHaveLength(1);
      expect(result.items[0]).toMatchObject({
        purchaseItemId: "pi-1",
        productId: "p-1",
        unitId: "u-kg",
        batchId: "b-1",
        productName: "Beras Pandan Wangi",
        sku: "BRG-001",
        unitCode: "kg",
        unitName: "Kilogram",
        batchCode: "B-0194",
        quantityBeli: "10",
        quantityReturned: "2",
        quantityReturnable: "8",
        quantityRetur: "2",
        baseQuantityRetur: "2",
        quantitySisa: "8",
        valueRetur: "590000",
        lineNet: "2950000",
        valueSisa: "2360000",
        stokTersedia: "3",
      });
    });

    it("menerima is_full_return teks dari server lewat pembantu yang sama", async () => {
      mocks.rpc.mockResolvedValue(
        OK({ ...JSON.parse(RAW_PREVIEW), is_full_return: "true" }),
      );
      const result = await purchaseReturnPreview("pur-1", items);
      expect(result.isFullReturn).toBe(true);
    });

    it("galat bisnis {ok:false} menampilkan kode + pesan server apa adanya", async () => {
      mocks.rpc.mockResolvedValue(
        FAIL("PRT02", "Kuantitas retur melebihi sisa yang dapat diretur.", {
          quantity_requested: 10,
          quantity_returnable: 8,
        }),
      );

      await expect(
        purchaseReturnPreview("pur-1", [
          { purchaseItemId: "pi-1", quantity: "10" },
        ]),
      ).rejects.toMatchObject({
        name: "PurchaseReturnServiceError",
        kind: "business",
        code: "PRT02",
        message: "PRT02: Kuantitas retur melebihi sisa yang dapat diretur.",
        details: { quantity_requested: 10, quantity_returnable: 8 },
      });
      expect(mocks.getPurchase).not.toHaveBeenCalled();
    });

    it("galat PRT03 menampilkan kode + pesan server", async () => {
      mocks.rpc.mockResolvedValue(
        FAIL("PRT03", "Stok batch tidak mencukupi untuk kuantitas retur.", {
          available: 3,
        }),
      );
      await expect(
        purchaseReturnPreview("pur-1", items),
      ).rejects.toMatchObject({
        code: "PRT03",
        kind: "business",
        message: "PRT03: Stok batch tidak mencukupi untuk kuantitas retur.",
      });
    });
  });

  describe("purchaseReturnCreate", () => {
    it("parse is_full_return TEKS \"false\" dari server", async () => {
      mocks.rpc.mockResolvedValue(OK_RAW(RAW_CREATE));

      const result = await purchaseReturnCreate({
        purchaseId: "pur-1",
        items: [{ purchaseItemId: "pi-1", quantity: "2" }],
        reason: "Barang rusak",
        idempotencyKey: "idk-1",
      });

      expect(mocks.rpc).toHaveBeenCalledWith("purchase_return_create", {
        p_purchase_id: "pur-1",
        p_items: [{ purchase_item_id: "pi-1", quantity: "2" }],
        p_reason: "Barang rusak",
        p_idempotency_key: "idk-1",
      });
      expect(result).toMatchObject({
        returnId: "ret-1",
        returnNumber: "PRT-202612-002",
        isFullReturn: false,
        totalValue: "590000",
        payableReduction: "400000",
        refundReceived: "190000",
        idempotencyKey: "idk-1",
      });
    });

    it("parse is_full_return TEKS \"true\" dan idempotency_key null", async () => {
      mocks.rpc.mockResolvedValue(
        OK({
          ...JSON.parse(RAW_CREATE),
          is_full_return: "true",
          idempotency_key: null,
        }),
      );
      const result = await purchaseReturnCreate({
        purchaseId: "pur-1",
        items: [{ purchaseItemId: "pi-1", quantity: "10" }],
        reason: "Barang rusak",
        idempotencyKey: "idk-1",
      });
      expect(result.isFullReturn).toBe(true);
      expect(result.idempotencyKey).toBeNull();
    });

    it("galat PRT04 menampilkan kode + pesan server", async () => {
      mocks.rpc.mockResolvedValue(
        FAIL(
          "PRT04",
          "Alasan retur wajib diisi minimal 3 karakter dan maksimal 500 karakter.",
        ),
      );
      await expect(
        purchaseReturnCreate({
          purchaseId: "pur-1",
          items: [{ purchaseItemId: "pi-1", quantity: "2" }],
          reason: "x",
          idempotencyKey: "idk-1",
        }),
      ).rejects.toMatchObject({
        code: "PRT04",
        kind: "business",
        message:
          "PRT04: Alasan retur wajib diisi minimal 3 karakter dan maksimal 500 karakter.",
      });
    });
  });

  describe("purchaseReturnGet", () => {
    it("parse keluaran asli (is_full_return boolean) lalu gabungkan nama dari purchase_get lewat purchase_item_id", async () => {
      mocks.rpc.mockResolvedValue(OK_RAW(RAW_GET));

      const result = await purchaseReturnGet("ret-1");

      expect(mocks.rpc).toHaveBeenCalledWith("purchase_return_get", {
        p_return_id: "ret-1",
      });
      expect(mocks.getPurchase).toHaveBeenCalledWith("pur-1");
      expect(result).toMatchObject({
        returnId: "ret-1",
        returnNumber: "PRT-202612-002",
        isFullReturn: false,
        totalValue: "590000",
      });
      expect(result.items[0]).toMatchObject({
        purchaseReturnItemId: "pri-1",
        purchaseItemId: "pi-1",
        productId: "p-1",
        productName: "Beras Pandan Wangi",
        sku: "BRG-001",
        unitId: "u-kg",
        unitCode: "kg",
        unitName: "Kilogram",
        batchId: "b-1",
        batchCode: "B-0194",
        quantity: "2",
        baseQuantity: "2",
        value: "590000",
      });
      expect(result.allocations).toEqual([
        {
          purchaseReturnAllocationId: "pra-1",
          purchaseReturnItemId: "pri-1",
          locationId: "loc-1",
          quantity: "2",
          stockMovementId: "mov-1",
        },
      ]);
    });

    it("menerima is_full_return teks dan stock_movement_id null", async () => {
      mocks.rpc.mockResolvedValue(
        OK({
          ...JSON.parse(RAW_GET),
          is_full_return: "true",
          items: [],
          allocations: [
            {
              purchase_return_allocation_id: "pra-1",
              purchase_return_item_id: "pri-1",
              location_id: "loc-1",
              quantity: 1,
              stock_movement_id: null,
            },
          ],
        }),
      );
      const result = await purchaseReturnGet("ret-1");
      expect(result.isFullReturn).toBe(true);
      expect(result.allocations[0].stockMovementId).toBeNull();
    });

    it("galat MD03 menampilkan kode + pesan server", async () => {
      mocks.rpc.mockResolvedValue(FAIL("MD03", "Retur supplier tidak ditemukan."));
      await expect(purchaseReturnGet("ret-x")).rejects.toMatchObject({
        code: "MD03",
        kind: "business",
        message: "MD03: Retur supplier tidak ditemukan.",
      });
    });
  });

  describe("purchaseReturnList", () => {
    it("parse keluaran asli daftar retur dengan pagination", async () => {
      mocks.rpc.mockResolvedValue(OK_RAW(RAW_LIST));

      const result = await purchaseReturnList({
        purchaseId: "pur-1",
        dateFrom: "2026-12-01",
        dateTo: "2026-12-31",
        limit: 20,
        offset: 0,
      });

      expect(mocks.rpc).toHaveBeenCalledWith("purchase_return_list", {
        p_purchase_id: "pur-1",
        p_from: "2026-12-01",
        p_to: "2026-12-31",
        p_limit: 20,
        p_offset: 0,
      });
      expect(result.total).toBe(1);
      expect(result.limit).toBe(50);
      expect(result.offset).toBe(0);
      expect(result.items[0]).toMatchObject({
        returnId: "ret-1",
        returnNumber: "PRT-202612-002",
        purchaseId: "pur-1",
        docNumber: "PUR-202612-008",
        totalValue: "590000",
        payableReduction: "400000",
        refundReceived: "190000",
      });
      expect(mocks.getPurchase).not.toHaveBeenCalled();
    });

    it("galat AUTH2 mempertahankan kode + pesan server", async () => {
      mocks.rpc.mockResolvedValue(
        FAIL("AUTH2", "Hanya OWNER atau ADMIN yang boleh membaca data persediaan ini."),
      );
      await expect(purchaseReturnList()).rejects.toMatchObject({
        code: "AUTH2",
        kind: "business",
        message:
          "AUTH2: Hanya OWNER atau ADMIN yang boleh membaca data persediaan ini.",
      });
    });
  });

  describe("purchaseReturnableGet", () => {
    it("susun data dapat diretur dari purchase_get + return list/get nyata", async () => {
      mocks.rpc
        .mockResolvedValueOnce(OK_RAW(RAW_LIST))
        .mockResolvedValueOnce(OK_RAW(RAW_GET));

      const result = await purchaseReturnableGet("pur-1");

      expect(mocks.getPurchase).toHaveBeenCalledTimes(1);
      expect(mocks.getPurchase).toHaveBeenCalledWith("pur-1");
      expect(mocks.rpc).toHaveBeenNthCalledWith(1, "purchase_return_list", {
        p_purchase_id: "pur-1",
        p_from: null,
        p_to: null,
        p_limit: 50,
        p_offset: 0,
      });
      expect(mocks.rpc).toHaveBeenNthCalledWith(2, "purchase_return_get", {
        p_return_id: "ret-1",
      });
      expect(result.purchaseId).toBe("pur-1");
      expect(result.docNumber).toBe("PUR-202612-008");
      expect(result.supplierName).toBe("PT Sumber Pangan Jaya");
      expect(result.items[0]).toMatchObject({
        purchaseItemId: "pi-1",
        productName: "Beras Pandan Wangi",
        sku: "BRG-001",
        unitCode: "kg",
        unitName: "Kilogram",
        batchCode: "B-0194",
        quantityBeli: "10",
        quantityReturned: "2",
        quantityReturnable: "8",
      });
    });

    it("tanpa retur sebelumnya, sisa dapat diretur = quantity beli", async () => {
      mocks.rpc.mockResolvedValueOnce(
        OK({ items: [], total: 0, limit: 50, offset: 0 }),
      );

      const result = await purchaseReturnableGet("pur-1");
      expect(result.items[0].quantityReturned).toBe("0");
      expect(result.items[0].quantityReturnable).toBe("10");
    });
  });

  describe("galat jaringan, server, dan format dibedakan dari galat bisnis", () => {
    it("penolakan jaringan -> kind network dengan pesan teknis jelas", async () => {
      mocks.rpc.mockRejectedValue(new TypeError("Failed to fetch"));

      await expect(purchaseReturnList()).rejects.toMatchObject({
        name: "PurchaseReturnServiceError",
        kind: "network",
        code: undefined,
      });
      await expect(purchaseReturnList()).rejects.toThrow(
        /Tidak dapat terhubung ke server \(purchase_return_list\): Failed to fetch/,
      );
    });

    it("galat PostgREST -> kind server dengan kode + pesan server", async () => {
      mocks.rpc.mockResolvedValue({
        data: null,
        error: { code: "PGRST202", message: "Could not find the function" },
      });
      await expect(purchaseReturnList()).rejects.toMatchObject({
        name: "PurchaseReturnServiceError",
        kind: "server",
        code: "PGRST202",
        message: "Galat server (purchase_return_list): PGRST202: Could not find the function",
      });
    });

    it("format respons tidak valid -> kind parse dengan field yang jelas", async () => {
      mocks.rpc.mockResolvedValue(
        OK({
          ...JSON.parse(RAW_PREVIEW),
          items: [
            {
              ...JSON.parse(RAW_PREVIEW).items[0],
              quantity_beli: "sepuluh",
            },
          ],
        }),
      );

      await expect(
        purchaseReturnPreview("pur-1", [
          { purchaseItemId: "pi-1", quantity: "2" },
        ]),
      ).rejects.toMatchObject({
        name: "PurchaseReturnServiceError",
        kind: "parse",
      });
      await expect(
        purchaseReturnPreview("pur-1", [
          { purchaseItemId: "pi-1", quantity: "2" },
        ]),
      ).rejects.toThrow(
        /Respons server tidak valid \(purchase_return_preview\): Format quantity_beli dari server tidak valid\./,
      );
    });

    it("respons tanpa properti ok -> kind parse", async () => {
      mocks.rpc.mockResolvedValue({ data: { hello: "world" }, error: null });
      await expect(purchaseReturnList()).rejects.toMatchObject({
        name: "PurchaseReturnServiceError",
        kind: "parse",
      });
    });

    it("PurchaseReturnServiceError lama tetap memiliki code & details", async () => {
      mocks.rpc.mockResolvedValue(
        FAIL("AUTH2", "Hanya ADMIN yang boleh mengubah persediaan."),
      );
      await expect(purchaseReturnGet("ret-1")).rejects.toMatchObject({
        name: "PurchaseReturnServiceError",
        code: "AUTH2",
        details: {},
        message: "AUTH2: Hanya ADMIN yang boleh mengubah persediaan.",
      });
    });
  });

  describe("describePurchaseReturnError", () => {
    it("menampilkan kode + pesan server apa adanya", () => {
      expect(
        describePurchaseReturnError(
          "PRT03",
          "Stok batch tidak mencukupi untuk kuantitas retur.",
          { available: 3 },
        ),
      ).toBe("PRT03: Stok batch tidak mencukupi untuk kuantitas retur.");
      expect(
        describePurchaseReturnError("PRT02", "Kuantitas retur melebihi sisa yang dapat diretur.", {
          quantity_requested: "10",
          quantity_returnable: "8",
        }),
      ).toBe("PRT02: Kuantitas retur melebihi sisa yang dapat diretur.");
    });

    it("memakai pesan cadangan berkode hanya bila pesan server kosong", () => {
      expect(describePurchaseReturnError("PRT01", "")).toBe(
        "PRT01: Pembelian atau baris pembelian tidak valid.",
      );
      expect(describePurchaseReturnError("PRT04", "")).toBe(
        "PRT04: Alasan, kuantitas, atau input tidak valid.",
      );
      expect(describePurchaseReturnError("IDE01", "")).toBe(
        "IDE01: Kunci idempotensi sudah dipakai untuk permintaan berbeda. Muat ulang halaman lalu coba lagi.",
      );
    });

    it("pesan tanpa kode dikembalikan apa adanya", () => {
      expect(describePurchaseReturnError("UNKNOWN", "pesan server")).toBe(
        "UNKNOWN: pesan server",
      );
      expect(describePurchaseReturnError(undefined, "pesan server")).toBe(
        "pesan server",
      );
      expect(describePurchaseReturnError(undefined, "")).toBeNull();
    });
  });

  it("PurchaseReturnServiceError memiliki kind bisnis secara bawaan", () => {
    const error = new PurchaseReturnServiceError("PRT01: x", "PRT01");
    expect(error.kind).toBe("business");
  });
});
