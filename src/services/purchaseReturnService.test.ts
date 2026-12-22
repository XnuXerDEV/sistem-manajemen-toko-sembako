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
  describePurchaseReturnError,
  purchaseReturnableGet,
  purchaseReturnCreate,
  purchaseReturnGet,
  purchaseReturnList,
  purchaseReturnPreview,
  type PurchaseReturnItemInput,
} from "./purchaseReturnService";

const OK = (data: unknown) => ({ data: { ok: true, data }, error: null });
const FAIL = (code: string, message: string, details?: Record<string, unknown>) => ({
  data: { ok: false, error: { code, message, ...(details ?? {}) } },
  error: null,
});

beforeEach(() => {
  vi.clearAllMocks();
});

describe("purchaseReturnService", () => {
  describe("purchaseReturnableGet", () => {
    it("susun data dapat diretur dari purchase_get + return list/get", async () => {
      mocks.getPurchase.mockResolvedValue({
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
      } as any);
      mocks.rpc.mockResolvedValueOnce(
        OK({ items: [], total: 0, limit: 50, offset: 0 }),
      );

      const result = await purchaseReturnableGet("pur-1");

      expect(mocks.getPurchase).toHaveBeenCalledWith("pur-1");
      expect(mocks.rpc).toHaveBeenCalledWith("purchase_return_list", {
        p_purchase_id: "pur-1",
        p_from: null,
        p_to: null,
        p_limit: 50,
        p_offset: 0,
      });
      expect(result.purchaseId).toBe("pur-1");
      expect(result.docNumber).toBe("PUR-202612-008");
      expect(result.supplierName).toBe("PT Sumber Pangan Jaya");
      expect(result.items).toHaveLength(1);
      expect(result.items[0].quantityBeli).toBe("10");
      expect(result.items[0].quantityReturned).toBe("0");
      expect(result.items[0].quantityReturnable).toBe("10");
    });

    it("hitung quantityReturnable setelah ada retur sebelumnya", async () => {
      mocks.getPurchase.mockResolvedValue({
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
      } as any);
      mocks.rpc
        .mockResolvedValueOnce(
          OK({
            items: [
              {
                return_id: "ret-1",
                return_number: "PRT-001",
                purchase_id: "pur-1",
                doc_number: "PUR-202612-008",
                returned_at: "2026-12-20T08:00:00Z",
                returned_by: "u-admin",
                reason: "Barang rusak",
                total_value: 100000,
                payable_reduction: 100000,
                refund_received: 0,
              },
            ],
            total: 1,
            limit: 50,
            offset: 0,
          }),
        )
        .mockResolvedValueOnce(
          OK({
            return_id: "ret-1",
            return_number: "PRT-202612-001",
            purchase_id: "pur-1",
            doc_number: "PUR-202612-008",
            returned_at: "2026-12-20T08:00:00Z",
            returned_by: "u-admin",
            reason: "Barang rusak",
            total_value: 590000,
            payable_reduction: 400000,
            refund_received: 190000,
            is_full_return: false,
            items: [
              {
                purchase_return_item_id: "pri-1",
                purchase_item_id: "pi-1",
                product_id: "p-1",
                batch_id: "b-1",
                quantity: "2",
                base_quantity: "2",
                value: "590000",
              },
            ],
            allocations: [],
          }),
        );

      const result = await purchaseReturnableGet("pur-1");

      expect(mocks.rpc).toHaveBeenCalledWith("purchase_return_get", {
        p_return_id: "ret-1",
      });
      expect(result.items[0].quantityReturned).toBe("2");
      expect(result.items[0].quantityReturnable).toBe("8");
    });
  });

  describe("purchaseReturnPreview", () => {
    const items: PurchaseReturnItemInput[] = [
      { purchaseItemId: "pi-1", quantity: "2" },
    ];

    it("mengirim payload tanpa kunci null & parse hasil pratinjau", async () => {
      mocks.rpc.mockResolvedValue(
        OK({
          purchase_id: "pur-1",
          doc_number: "PUR-202612-008",
          total_value: 590000,
          payable_reduction: 400000,
          refund_received: 190000,
          is_full_return: false,
          sisa_utang_sebelum: 1000000,
          items: [
            {
              purchase_item_id: "pi-1",
              product_id: "p-1",
              product_name: "Beras Pandan Wangi",
              sku: "BRG-001",
              unit_id: "u-kg",
              unit_code: "kg",
              unit_name: "Kilogram",
              quantity_beli: 10,
              quantity_returnable: 10,
              quantity_retur: 2,
              base_quantity_retur: 2,
              value_retur: 590000,
              line_net: 295000,
              value_sisa: 400000,
              quantity_sisa: 8,
              stok_tersedia: 3,
              batch_id: "b-1",
              batch_code: "B-0194",
            },
          ],
        }),
      );

      const result = await purchaseReturnPreview("pur-1", items);

      expect(mocks.rpc).toHaveBeenCalledWith("purchase_return_preview", {
        p_purchase_id: "pur-1",
        p_items: [{ purchase_item_id: "pi-1", quantity: "2" }],
      });
      expect(result.totalValue).toBe("590000");
      expect(result.payableReduction).toBe("400000");
      expect(result.refundReceived).toBe("190000");
      expect(result.isFullReturn).toBe(false);
      expect(result.items[0].stokTersedia).toBe("3");
      expect(result.items[0].quantityRetur).toBe("2");
    });

    it("termasuk item tanpa retur (quantity_retur 0) tetap di-parse", async () => {
      mocks.rpc.mockResolvedValue(
        OK({
          purchase_id: "pur-1",
          doc_number: "PUR-202612-008",
          total_value: 0,
          payable_reduction: 0,
          refund_received: 0,
          is_full_return: false,
          sisa_utang_sebelum: 1000000,
          items: [],
        }),
      );

      const result = await purchaseReturnPreview("pur-1", []);
      expect(result.items).toEqual([]);
      expect(result.totalValue).toBe("0");
    });
  });

  describe("purchaseReturnCreate", () => {
    it("mengirim idempotency_key & reason tanpa null bersarang, parse hasil", async () => {
      const items: PurchaseReturnItemInput[] = [
        { purchaseItemId: "pi-1", quantity: "2" },
      ];
      mocks.rpc.mockResolvedValue(
        OK({
          return_id: "ret-1",
          return_number: "PRT-202612-002",
          purchase_id: "pur-1",
          doc_number: "PUR-202612-008",
          returned_at: "2026-12-20T08:00:00Z",
          returned_by: "u-admin",
          reason: "Barang rusak",
          total_value: 590000,
          payable_reduction: 400000,
          refund_received: 190000,
          is_full_return: false,
          idempotency_key: "idk-1",
        }),
      );

      const result = await purchaseReturnCreate({
        purchaseId: "pur-1",
        items,
        reason: "Barang rusak",
        idempotencyKey: "idk-1",
      });

      expect(mocks.rpc).toHaveBeenCalledWith("purchase_return_create", {
        p_purchase_id: "pur-1",
        p_items: [{ purchase_item_id: "pi-1", quantity: "2" }],
        p_reason: "Barang rusak",
        p_idempotency_key: "idk-1",
      });
      expect(result.returnNumber).toBe("PRT-202612-002");
      expect(result.totalValue).toBe("590000");
      expect(result.payableReduction).toBe("400000");
      expect(result.refundReceived).toBe("190000");
      expect(result.idempotencyKey).toBe("idk-1");
    });

    it("tidak mengirim kunci optional sebagai null di dalam objek", async () => {
      mocks.rpc.mockResolvedValue(
        OK({
          return_id: "ret-1",
          return_number: "PRT-202612-002",
          purchase_id: "pur-1",
          doc_number: "PUR-202612-008",
          returned_at: "2026-12-20T08:00:00Z",
          returned_by: "u-admin",
          reason: "Barang rusak",
          total_value: 100000,
          payable_reduction: 100000,
          refund_received: 0,
          is_full_return: true,
          idempotency_key: null,
        }),
      );

      await purchaseReturnCreate({
        purchaseId: "pur-1",
        items: [{ purchaseItemId: "pi-1", quantity: "1" }],
        reason: "Barang rusak",
        idempotencyKey: "idk-1",
      });
      const sent = mocks.rpc.mock.calls[0][1];
      expect(sent.p_idempotency_key).toBe("idk-1");
      expect(sent.p_reason).toBe("Barang rusak");
    });
  });

  describe("purchaseReturnGet", () => {
    it("parse detail lengkap termasuk item & alokasi", async () => {
      mocks.rpc.mockResolvedValue(
        OK({
          return_id: "ret-1",
          return_number: "PRT-202612-002",
          purchase_id: "pur-1",
          doc_number: "PUR-202612-008",
          returned_at: "2026-12-20T08:00:00Z",
          returned_by: "u-admin",
          reason: "Barang rusak",
          total_value: 590000,
          payable_reduction: 400000,
          refund_received: 190000,
          is_full_return: false,
          items: [
            {
              purchase_return_item_id: "pri-1",
              purchase_item_id: "pi-1",
              product_id: "p-1",
              batch_id: "b-1",
              quantity: 2,
              base_quantity: 2,
              value: 590000,
            },
          ],
          allocations: [
            {
              purchase_return_allocation_id: "pra-1",
              purchase_return_item_id: "pri-1",
              location_id: "loc-1",
              quantity: 2,
              stock_movement_id: "mov-1",
            },
          ],
        }),
      );

      const result = await purchaseReturnGet("ret-1");

      expect(mocks.rpc).toHaveBeenCalledWith("purchase_return_get", {
        p_return_id: "ret-1",
      });
      expect(result.returnNumber).toBe("PRT-202612-002");
      expect(result.items).toHaveLength(1);
      expect(result.items[0].quantity).toBe("2");
      expect(result.items[0].value).toBe("590000");
      expect(result.allocations).toHaveLength(1);
      expect(result.allocations[0].quantity).toBe("2");
      expect(result.allocations[0].stockMovementId).toBe("mov-1");
    });

    it("stockMovementId boleh null", async () => {
      mocks.rpc.mockResolvedValue(
        OK({
          return_id: "ret-1",
          return_number: "PRT-202612-002",
          purchase_id: "pur-1",
          doc_number: "PUR-202612-008",
          returned_at: "2026-12-20T08:00:00Z",
          returned_by: "u-admin",
          reason: "Barang rusak",
          total_value: 100000,
          payable_reduction: 100000,
          refund_received: 0,
          is_full_return: true,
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
      expect(result.allocations[0].stockMovementId).toBeNull();
    });
  });

  describe("purchaseReturnList", () => {
    it("parse daftar retur dengan pagination", async () => {
      mocks.rpc.mockResolvedValue(
        OK({
          items: [
            {
              return_id: "ret-1",
              return_number: "PRT-202612-002",
              purchase_id: "pur-1",
              doc_number: "PUR-202612-008",
              returned_at: "2026-12-20T08:00:00Z",
              returned_by: "u-admin",
              reason: "Barang rusak",
              total_value: 590000,
              payable_reduction: 400000,
              refund_received: 190000,
            },
          ],
          total: 1,
          limit: 50,
          offset: 0,
        }),
      );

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
      expect(result.items[0].returnNumber).toBe("PRT-202612-002");
      expect(result.items[0].refundReceived).toBe("190000");
    });
  });

  describe("describePurchaseReturnError", () => {
    it("PRT03 menyertakan available", () => {
      expect(
        describePurchaseReturnError("PRT03", "Stok batch tidak mencukupi.", {
          available: "3 kg",
        }),
      ).toBe("Stok batch tidak mencukupi. Tersedia 3 kg.");
    });

    it("PRT02 menyertakan quantity_requested & quantity_returnable", () => {
      expect(
        describePurchaseReturnError("PRT02", "Kuantitas melebihi sisa.", {
          quantity_requested: "10",
          quantity_returnable: "8",
        }),
      ).toBe("Kuantitas melebihi sisa. Diminta 10, sisa bisa diretur 8.");
    });

    it("PRT01/PRT04/AUTH2/IDE01/MD02/MD03 pesan default", () => {
      expect(describePurchaseReturnError("PRT01", "")).toBe(
        "Pembelian atau baris pembelian tidak valid.",
      );
      expect(describePurchaseReturnError("PRT04", "")).toBe(
        "Alasan, kuantitas, atau input tidak valid.",
      );
      expect(describePurchaseReturnError("AUTH2", "")).toBe(
        "Anda tidak memiliki izin untuk tindakan ini.",
      );
      expect(describePurchaseReturnError("IDE01", "")).toBe(
        "Kunci idempotensi sudah dipakai untuk permintaan berbeda. Muat ulang halaman lalu coba lagi.",
      );
      expect(describePurchaseReturnError("MD02", "Pembelian sudah lunas.")).toBe(
        "Pembelian sudah lunas.",
      );
      expect(describePurchaseReturnError("MD03", "")).toBe(
        "Data tidak ditemukan.",
      );
    });

    it("kode tidak dikenal kembali rawMessage", () => {
      expect(describePurchaseReturnError("UNKNOWN", "pesan server")).toBe(
        "pesan server",
      );
    });
  });

  describe("service error throwing", () => {
    it("lempar PurchaseReturnServiceError dengan code & details", async () => {
      mocks.rpc.mockResolvedValue(
        FAIL("PRT02", "Kuantitas retur melebihi sisa yang dapat diretur.", {
          quantity_requested: "10",
          quantity_returnable: "8",
        }),
      );

      await expect(
        purchaseReturnPreview("pur-1", [
          { purchaseItemId: "pi-1", quantity: "10" },
        ]),
      ).rejects.toMatchObject({
        name: "PurchaseReturnServiceError",
        code: "PRT02",
        message:
          "Kuantitas retur melebihi sisa yang dapat diretur. Diminta 10, sisa bisa diretur 8.",
      });
    });

    it("AUTH2 dilempar untuk kasir", async () => {
      mocks.rpc.mockResolvedValue(FAIL("AUTH2", "Kasir tidak diizinkan."));
      await expect(purchaseReturnGet("ret-1")).rejects.toMatchObject({
        name: "PurchaseReturnServiceError",
        code: "AUTH2",
        message: "Kasir tidak diizinkan.",
      });
    });
  });
});
