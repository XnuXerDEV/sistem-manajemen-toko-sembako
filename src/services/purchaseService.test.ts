import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  createPurchase,
  getPurchase,
  listPurchases,
  listSupplierPayableSummary,
  previewPurchase,
  PurchaseServiceError,
  recordSupplierPayment,
} from "./purchaseService";

const mocks = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("../lib/supabase", () => ({ supabase: { rpc: mocks.rpc } }));

beforeEach(() => {
  vi.clearAllMocks();
});

describe("purchaseService 6a", () => {
  it("preview memetakan hitungan baris dan perubahan modal", async () => {
    mocks.rpc.mockResolvedValue({
      data: {
        ok: true,
        data: {
          items: [
            {
              index: 1,
              product_id: "p1",
              product_name: "Beras",
              sku: "SKU-1",
              unit_id: "u-karung",
              unit_code: "karung",
              unit_name: "Karung",
              quantity: "2.000",
              factor_to_base: "25.00000000",
              base_quantity: "50.000",
              unit_price: 240000,
              line_total: 480000,
              discount_allocated: 8024,
              line_net: 471976,
              unit_cost: 9440,
              rounding_diff: -24,
              expires_at: null,
              current_reference_cost: 9000,
              cost_change_percent: "4.89",
            },
          ],
          subtotal: 480000,
          discount: 8024,
          total: 471976,
        },
      },
      error: null,
    });

    const result = await previewPurchase({
      items: [{ productId: "p1", unitId: "u-karung", quantity: 2, unitPrice: 240000 }],
      discount: 8024,
    });

    expect(mocks.rpc).toHaveBeenCalledWith("purchase_preview", {
      p_items: [
        { product_id: "p1", unit_id: "u-karung", quantity: "2", unit_price: "240000" },
      ],
      p_discount: "8024",
    });
    expect(result.items[0]).toMatchObject({
      baseQuantity: "50",
      factorToBase: "25",
      unitCost: "9440",
      roundingDiff: "-24",
      currentReferenceCost: "9000",
      costChangePercent: "4.89",
    });
    expect(result.total).toBe("471976");
  });

  it("create mengirim suppler, pembayaran, dan kunci idempotensi", async () => {
    mocks.rpc.mockResolvedValue({
      data: {
        ok: true,
        data: {
          purchase_id: "pur-1",
          doc_number: "PUR-202612-001",
          purchase_date: "2026-12-15",
          supplier_id: "sup-1",
          supplier_name: null,
          supplier_invoice: "INV-1",
          location_code: "WAREHOUSE",
          location_id: "loc-wh",
          subtotal: 480000,
          discount: 8024,
          total: 471976,
          paid_total: 471976,
          remaining: 0,
          payment_status: "PAID",
          note: null,
          items: [
            {
              product_id: "p1",
              product_name: "Beras",
              sku: "SKU-1",
              unit_id: "u-karung",
              unit_code: "karung",
              quantity: "2.000",
              factor_to_base: "25.00000000",
              base_quantity: "50.000",
              unit_price: 240000,
              line_total: 480000,
              discount_allocated: 8024,
              line_net: 471976,
              unit_cost: 9440,
              rounding_diff: -24,
              batch_id: "b1",
              batch_code: "B-9001",
              expires_at: null,
            },
          ],
          idempotency_key: "key-1",
        },
      },
      error: null,
    });

    const result = await createPurchase({
      supplierId: "sup-1",
      supplierInvoice: "INV-1",
      location: "WAREHOUSE",
      items: [{ productId: "p1", unitId: "u-karung", quantity: 2, unitPrice: 240000 }],
      discount: 8024,
      paidAmount: 471976,
      paymentMethod: "CASH",
      idempotencyKey: "key-1",
    });

    expect(mocks.rpc).toHaveBeenCalledWith("purchase_create", {
      p_supplier_id: "sup-1",
      p_supplier_name: null,
      p_supplier_invoice: "INV-1",
      p_location: "WAREHOUSE",
      p_purchase_date: null,
      p_items: [
        { product_id: "p1", unit_id: "u-karung", quantity: "2", unit_price: "240000" },
      ],
      p_discount: "8024",
      p_paid_amount: "471976",
      p_payment_method: "CASH",
      p_note: null,
      p_idempotency_key: "key-1",
    });
    expect(result.docNumber).toBe("PUR-202612-001");
    expect(result.items[0]?.batchCode).toBe("B-9001");
  });

  it("galat MD02, MD03, AUTH2, dan IDE01 dipetakan dengan kode dan detail", async () => {
    const cases: [string, string][] = [
      ["MD02", "Diskon harus lebih kecil dari subtotal."],
      ["MD03", "Produk tidak ditemukan."],
      ["AUTH2", "Anda tidak memiliki izin untuk tindakan ini."],
      ["IDE01", "Kunci idempotensi dipakai dengan payload berbeda."],
    ];
    for (const [code, serverMessage] of cases) {
      mocks.rpc.mockResolvedValue({
        data: {
          ok: false,
          code,
          error: { code, message: serverMessage, product_id: "p1" },
          message: serverMessage,
        },
        error: null,
      });
      await expect(
        createPurchase({
          supplierName: "Sementara",
          location: "WAREHOUSE",
          items: [{ productId: "p1", unitId: "u1", quantity: 1, unitPrice: 1000 }],
          paidAmount: 1000,
          paymentMethod: "CASH",
          idempotencyKey: "k",
        }),
      ).rejects.toMatchObject({
        name: "PurchaseServiceError",
        code,
        details: { product_id: "p1" },
      });
      expect(PurchaseServiceError).toBeDefined();
    }
  });

  it("daftar pembelian memetakan counts dan status sementara", async () => {
    mocks.rpc.mockResolvedValue({
      data: {
        ok: true,
        data: {
          items: [
            {
              purchase_id: "pur-1",
              doc_number: "PUR-202612-001",
              purchase_date: "2026-12-15",
              supplier_id: null,
              supplier_name: "Toko Sumber",
              supplier_is_temporary: true,
              supplier_invoice: null,
              location_code: "STORE",
              location_name: "Toko",
              location_id: "loc-st",
              subtotal: 10000,
              discount: 0,
              total: 10000,
              paid_total: 4000,
              returned_total: 0,
              remaining: 6000,
              payment_status: "PARTIAL",
              return_status: "NONE",
              note: null,
              created_at: "2026-12-15T01:00:00Z",
              created_by: "admin-1",
              created_by_name: "Admin",
              item_count: 1,
            },
          ],
          total: 5,
          counts: { all: 5, unpaid: 2, partial: 1, paid: 2 },
          limit: 50,
          offset: 0,
        },
      },
      error: null,
    });

    const page = await listPurchases({ search: "PUR", paymentStatus: "PARTIAL" });
    expect(mocks.rpc).toHaveBeenCalledWith("purchase_list", {
      p_search: "PUR",
      p_supplier_id: null,
      p_payment_status: "PARTIAL",
      p_date_from: null,
      p_date_to: null,
      p_limit: 50,
      p_offset: 0,
    });
    expect(page.items[0]?.supplierIsTemporary).toBe(true);
    expect(page.counts).toEqual({ all: 5, unpaid: 2, partial: 1, paid: 2 });
  });

  it("detail pembelian memetakan item dan pembayaran", async () => {
    mocks.rpc.mockResolvedValue({
      data: {
        ok: true,
        data: {
          purchase_id: "pur-1",
          doc_number: "PUR-202612-001",
          purchase_date: "2026-12-15",
          supplier_id: "sup-1",
          supplier_name: "Supplier A",
          supplier_is_temporary: false,
          supplier_invoice: "INV-1",
          location_id: "loc-wh",
          location_code: "WAREHOUSE",
          location_name: "Gudang",
          subtotal: 480000,
          discount: 8024,
          total: 471976,
          paid_total: 100000,
          returned_total: 0,
          remaining: 371976,
          payment_status: "PARTIAL",
          return_status: "NONE",
          note: null,
          created_at: "2026-12-15T01:00:00Z",
          created_by: "admin-1",
          created_by_name: "Admin",
          item_count: 1,
          items: [],
          payments: [
            {
              payment_id: "pay-1",
              amount: 100000,
              method: "CASH",
              paid_at: "2026-12-15T01:00:00Z",
              note: null,
              created_by: "admin-1",
              created_by_name: "Admin",
            },
          ],
        },
      },
      error: null,
    });

    const detail = await getPurchase("pur-1");
    expect(detail.payments[0]).toMatchObject({ amount: "100000", method: "CASH" });
    expect(mocks.rpc).toHaveBeenCalledWith("purchase_get", { p_purchase_id: "pur-1" });
  });
});

describe("purchaseService 6b", () => {
  it("mencatat pembayaran satu pembelian dengan kunci terkirim", async () => {
    mocks.rpc.mockResolvedValue({
      data: {
        ok: true,
        data: {
          payment_id: "pay-1",
          purchase_id: "pur-1",
          doc_number: "PUR-202612-001",
          amount: 5000,
          method: "CASH",
          paid_at: "2026-12-15T02:00:00Z",
          note: null,
          paid_total: 5000,
          remaining: 15000,
          payment_status: "PARTIAL",
          idempotency_key: "key-pay",
        },
      },
      error: null,
    });

    await expect(
      recordSupplierPayment({
        purchaseId: "pur-1",
        amount: 5000,
        method: "CASH",
        idempotencyKey: "key-pay",
      }),
    ).resolves.toMatchObject({ paymentStatus: "PARTIAL", remaining: "15000" });
    expect(mocks.rpc).toHaveBeenCalledWith("supplier_payment_record", {
      p_purchase_id: "pur-1",
      p_amount: "5000",
      p_method: "CASH",
      p_note: null,
      p_idempotency_key: "key-pay",
    });
  });

  it("ringkasan utang memetakan totals", async () => {
    mocks.rpc.mockResolvedValue({
      data: {
        ok: true,
        data: {
          items: [
            {
              supplier_id: "sup-1",
              supplier_name: "Supplier A",
              open_purchase_count: 2,
              purchase_count: 4,
              total_purchase_amount: 54000,
              total_paid: 44000,
              total_outstanding: 10000,
              oldest_open_date: "2026-12-10",
            },
          ],
          total: 1,
          totals: { total_outstanding: 10000, open_purchase_count: 2 },
          limit: 50,
          offset: 0,
        },
      },
      error: null,
    });

    const page = await listSupplierPayableSummary({ status: "OPEN" });
    expect(page.totals.totalOutstanding).toBe("10000");
    expect(page.items[0]?.oldestOpenDate).toBe("2026-12-10");
  });
});
