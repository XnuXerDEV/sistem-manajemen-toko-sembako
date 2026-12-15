import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  approveStockCount,
  createStockTransfer,
  createStockTransferRequest,
  getStockCount,
  listStockSummary,
  newIdempotencyKey,
  previewStockTransfer,
  recordStockOpening,
  rejectStockTransferRequest,
  saveStockCount,
  setStockBatchStatus,
  startStockCount,
  StockServiceError,
} from "./stockService";

const mocks = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("../lib/supabase", () => ({ supabase: { rpc: mocks.rpc } }));

beforeEach(() => {
  vi.clearAllMocks();
});

describe("stockService 5a", () => {
  it("menormalkan kuantitas dan uang ringkasan stok", async () => {
    mocks.rpc.mockResolvedValue({
      data: {
        ok: true,
        data: {
          items: [
            {
              product_id: "p1",
              sku: "SKU-1",
              name: "Beras",
              base_unit_id: "u1",
              base_unit_code: "kg",
              base_unit_name: "Kilogram",
              min_stock: "5.000",
              warehouse_qty: 12.5,
              store_qty: "3.000",
              total_qty: "15.500",
              inventory_value: 213000,
              is_low: false,
              is_out: false,
              has_expiring: true,
              nearest_expiry: "2026-12-20",
              status: "EXPIRING",
            },
          ],
          total: 1,
          counts: { all: 1, low: 0, expiring: 1, out: 0 },
          limit: 50,
          offset: 0,
        },
      },
      error: null,
    });

    const page = await listStockSummary({ search: " beras ", filter: "EXPIRING", limit: 50, offset: 0 });

    expect(mocks.rpc).toHaveBeenCalledWith("stock_summary_list", {
      p_search: "beras",
      p_filter: "EXPIRING",
      p_limit: 50,
      p_offset: 0,
    });
    expect(page.items[0]).toMatchObject({
      productId: "p1",
      warehouseQty: "12.5",
      storeQty: "3",
      totalQty: "15.5",
      inventoryValue: "213000",
      hasExpiring: true,
    });
    expect(page.counts).toEqual({ all: 1, low: 0, expiring: 1, out: 0 });
  });

  it("mengirim item dan kunci idempotensi stok awal apa adanya", async () => {
    mocks.rpc.mockResolvedValue({
      data: {
        ok: true,
        data: {
          batch_count: 1,
          total_value: 1235,
          items: [
            {
              batch_id: "b1",
              batch_code: "B-0001",
              product_id: "p1",
              location_id: "loc-1",
              location_code: "WAREHOUSE",
              quantity: "1.235",
              unit_cost: 1000,
              value: 1235,
              received_at: "2026-12-14T01:00:00Z",
              expires_at: null,
            },
          ],
          idempotency_key: "key-1",
        },
      },
      error: null,
    });

    const result = await recordStockOpening({
      items: [
        {
          productId: "p1",
          locationCode: "WAREHOUSE",
          quantity: "1.235",
          unitCost: 1000,
        },
      ],
      idempotencyKey: "key-1",
    });

    expect(mocks.rpc).toHaveBeenCalledWith("stock_opening_record", {
      p_items: [
        {
          product_id: "p1",
          location_code: "WAREHOUSE",
          quantity: "1.235",
          unit_cost: "1000",
        },
      ],
      p_idempotency_key: "key-1",
    });
    expect(result).toMatchObject({ batchCount: 1, totalValue: "1235" });
    expect(result.items[0]?.batchCode).toBe("B-0001");
  });

  it("memetakan galat domain MD02/STK02 dengan kode dan detail", async () => {
    mocks.rpc.mockResolvedValue({
      data: {
        ok: false,
        code: "STK02",
        error: {
          code: "STK02",
          message: "Stok di Gudang tidak cukup. Tersedia 5 kg.",
          product_id: "p1",
          available: "5",
        },
        message: "Stok di Gudang tidak cukup. Tersedia 5 kg.",
      },
      error: null,
    });

    await expect(
      previewStockTransfer({
        direction: "WAREHOUSE_TO_STORE",
        items: [{ productId: "p1", quantity: 12 }],
      }),
    ).rejects.toMatchObject({
      name: "StockServiceError",
      code: "STK02",
      message: "Stok di Gudang tidak cukup. Tersedia 5 kg.",
    });
  });

  it("memetakan galat AUTH2 dari RPC", async () => {
    mocks.rpc.mockResolvedValue({
      data: {
        ok: false,
        code: "AUTH2",
        error: { code: "AUTH2", message: "Hanya ADMIN yang boleh." },
        message: "Hanya ADMIN yang boleh.",
      },
      error: null,
    });

    await expect(
      setStockBatchStatus({ batchId: "b1", status: "QUARANTINE", reason: "rusak fisik" }),
    ).rejects.toMatchObject({
      name: "StockServiceError",
      code: "AUTH2",
      message: "Anda tidak memiliki izin untuk tindakan ini.",
    });
    expect(mocks.rpc).toHaveBeenCalledWith("stock_batch_set_status", {
      p_batch_id: "b1",
      p_status: "QUARANTINE",
      p_reason: "rusak fisik",
    });
  });

  it("membuat kunci idempotensi UUID baru", () => {
    const a = newIdempotencyKey();
    const b = newIdempotencyKey();
    expect(a).toMatch(/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i);
    expect(a).not.toBe(b);
  });
});

describe("stockService 5b", () => {
  it("mengirim request_id dan kunci pada pembuatan pemindahan", async () => {
    mocks.rpc.mockResolvedValue({
      data: {
        ok: true,
        data: {
          transfer_id: "t1",
          doc_number: "TRF-202612-001",
          direction: "WAREHOUSE_TO_STORE",
          from_location_code: "WAREHOUSE",
          to_location_code: "STORE",
          request_id: "req-1",
          note: null,
          items: [
            {
              transfer_item_id: "ti1",
              product_id: "p1",
              quantity: "2.000",
              allocations: [
                {
                  batch_id: "b1",
                  batch_code: "B-0001",
                  quantity: "2.000",
                  unit_cost: 10000,
                  received_at: "2026-12-01T01:00:00Z",
                },
              ],
            },
          ],
          item_count: 1,
          idempotency_key: "key-t",
        },
      },
      error: null,
    });

    const result = await createStockTransfer({
      direction: "WAREHOUSE_TO_STORE",
      items: [{ productId: "p1", quantity: 2 }],
      requestId: "req-1",
      idempotencyKey: "key-t",
    });

    expect(mocks.rpc).toHaveBeenCalledWith("stock_transfer_create", {
      p_direction: "WAREHOUSE_TO_STORE",
      p_items: [{ product_id: "p1", quantity: "2" }],
      p_note: null,
      p_request_id: "req-1",
      p_idempotency_key: "key-t",
    });
    expect(result.docNumber).toBe("TRF-202612-001");
    expect(result.items[0]?.allocations[0]).toMatchObject({
      batchCode: "B-0001",
      quantity: "2",
      unitCost: "10000",
    });
  });

  it("membuat permintaan kasir dan menolak permintaan dengan parameter benar", async () => {
    mocks.rpc.mockResolvedValueOnce({
      data: {
        ok: true,
        data: {
          request_id: "req-1",
          request_number: "REQ-202612-001",
          status: "PENDING",
          note: null,
          items: [{ product_id: "p1", quantity: "1.000" }],
          item_count: 1,
          idempotency_key: "key-r",
        },
      },
      error: null,
    });
    await expect(
      createStockTransferRequest({
        items: [{ productId: "p1", quantity: 1 }],
        idempotencyKey: "key-r",
      }),
    ).resolves.toMatchObject({ requestNumber: "REQ-202612-001", status: "PENDING" });
    expect(mocks.rpc).toHaveBeenCalledWith("stock_transfer_request_create", {
      p_items: [{ product_id: "p1", quantity: "1" }],
      p_note: null,
      p_idempotency_key: "key-r",
    });

    mocks.rpc.mockResolvedValueOnce({
      data: {
        ok: true,
        data: {
          request_id: "req-1",
          request_number: "REQ-202612-001",
          status: "REJECTED",
          decision_reason: "stok kosong",
          decided_by: "admin-1",
          decided_at: "2026-12-14T02:00:00Z",
        },
      },
      error: null,
    });
    await expect(
      rejectStockTransferRequest({ requestId: "req-1", reason: " stok kosong " }),
    ).resolves.toMatchObject({ status: "REJECTED", decisionReason: "stok kosong" });
    expect(mocks.rpc).toHaveBeenLastCalledWith("stock_transfer_request_reject", {
      p_request_id: "req-1",
      p_reason: "stok kosong",
    });
  });

  it("memetakan galat validasi permintaan MD02", async () => {
    mocks.rpc.mockResolvedValue({
      data: {
        ok: false,
        code: "MD02",
        error: { code: "MD02", message: "Jumlah item harus 1-50." },
        message: "Jumlah item harus 1-50.",
      },
      error: null,
    });
    await expect(
      createStockTransferRequest({ items: [], idempotencyKey: "k" }),
    ).rejects.toMatchObject({ code: "MD02", message: "Jumlah item harus 1-50." });
    expect(StockServiceError).toBeDefined();
  });
});

describe("stockService 5c", () => {
  it("memulai, menyimpan, dan menyetujui opname dengan parameter benar", async () => {
    mocks.rpc.mockResolvedValueOnce({
      data: {
        ok: true,
        data: {
          count_id: "c1",
          doc_number: "OPN-202612-001",
          location_code: "WAREHOUSE",
          location_id: "loc-wh",
          status: "IN_PROGRESS",
          note: null,
          started_by: "admin-1",
          item_count: 1,
          items: [
            {
              item_id: "i1",
              batch_id: "b1",
              batch_code: "B-0001",
              product_id: "p1",
              product_name: "Beras",
              sku: "SKU-1",
              unit_code: "kg",
              unit_name: "Kilogram",
              batch_status: "AVAILABLE",
              system_qty: "10.000",
              physical_qty: null,
              reason: null,
              unit_cost: 10000,
              expires_at: "2027-01-01",
            },
          ],
          idempotency_key: "key-start",
        },
      },
      error: null,
    });
    const started = await startStockCount({
      location: "WAREHOUSE",
      idempotencyKey: "key-start",
    });
    expect(mocks.rpc).toHaveBeenCalledWith("stock_count_start", {
      p_location: "WAREHOUSE",
      p_note: null,
      p_idempotency_key: "key-start",
    });
    expect(started.docNumber).toBe("OPN-202612-001");
    expect(started.items[0]?.systemQty).toBe("10");

    mocks.rpc.mockResolvedValueOnce({
      data: {
        ok: true,
        data: {
          count_id: "c1",
          doc_number: "OPN-202612-001",
          status: "IN_PROGRESS",
          saved_count: 1,
          items: [
            { batch_id: "b1", system_qty: "10.000", physical_qty: "8.000", difference: "-2.000", reason: "kurang dua" },
          ],
        },
      },
      error: null,
    });
    const saved = await saveStockCount({
      countId: "c1",
      items: [{ batchId: "b1", physicalQty: 8, reason: "kurang dua" }],
    });
    expect(mocks.rpc).toHaveBeenLastCalledWith("stock_count_save", {
      p_count_id: "c1",
      p_items: [{ batch_id: "b1", physical_qty: "8", reason: "kurang dua" }],
    });
    expect(saved.items[0]?.difference).toBe("-2");

    mocks.rpc.mockResolvedValueOnce({
      data: {
        ok: true,
        data: {
          count_id: "c1",
          doc_number: "OPN-202612-001",
          location_id: "loc-wh",
          status: "APPROVED",
          decided_by: "admin-1",
          decided_at: "2026-12-14T03:00:00Z",
          items: [
            {
              item_id: "i1",
              batch_id: "b1",
              batch_code: "B-0001",
              product_id: "p1",
              system_qty: "10.000",
              physical_qty: "8.000",
              difference: "-2.000",
              movement_type: "ADJUSTMENT_OUT",
              unit_cost: 10000,
              value_difference: -20000,
              reason: "kurang dua",
            },
          ],
          item_count: 1,
          difference_count: 1,
          total_difference_value: -20000,
          idempotency_key: "key-approve",
        },
      },
      error: null,
    });
    const approved = await approveStockCount({
      countId: "c1",
      idempotencyKey: "key-approve",
    });
    expect(mocks.rpc).toHaveBeenLastCalledWith("stock_count_approve", {
      p_count_id: "c1",
      p_idempotency_key: "key-approve",
    });
    expect(approved.totalDifferenceValue).toBe("-20000");
    expect(approved.items[0]?.movementType).toBe("ADJUSTMENT_OUT");
  });

  it("memuat detail opname", async () => {
    mocks.rpc.mockResolvedValue({
      data: {
        ok: true,
        data: {
          count_id: "c1",
          doc_number: "OPN-202612-001",
          location_id: "loc-wh",
          location_code: "WAREHOUSE",
          location_name: "Gudang",
          status: "APPROVED",
          note: null,
          started_by: "admin-1",
          started_by_name: "Admin",
          started_at: "2026-12-14T01:00:00Z",
          decided_by: "admin-1",
          decided_by_name: "Admin",
          decided_at: "2026-12-14T03:00:00Z",
          cancel_reason: null,
          items: [],
          summary: { item_count: 0, filled_count: 0, difference_count: 0, total_difference_value: 0 },
        },
      },
      error: null,
    });
    await expect(getStockCount("c1")).resolves.toMatchObject({
      docNumber: "OPN-202612-001",
      summary: { itemCount: 0, totalDifferenceValue: "0" },
    });
    expect(mocks.rpc).toHaveBeenCalledWith("stock_count_get", { p_count_id: "c1" });
  });
});
