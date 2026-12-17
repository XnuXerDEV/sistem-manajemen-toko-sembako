import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { StockCountsPage } from "./StockCountsPage";

const mocks = vi.hoisted(() => ({
  useAuth: vi.fn(),
  listStockCounts: vi.fn(),
  startStockCount: vi.fn(),
  newIdempotencyKey: vi.fn(),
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
      const state: { sig: string | null; key: string | null } = instance;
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

vi.mock("../auth/useAuth", () => ({ useAuth: mocks.useAuth }));
vi.mock("../services/stockService", () => ({
  StockServiceError: class StockServiceError extends Error {
    code?: string;
    details?: Record<string, unknown>;
    constructor(message: string, code?: string, details?: Record<string, unknown>) {
      super(message);
      this.name = "StockServiceError";
      this.code = code;
      this.details = details;
    }
  },
  listStockCounts: mocks.listStockCounts,
  startStockCount: mocks.startStockCount,
  newIdempotencyKey: mocks.newIdempotencyKey,
}));

const runningItem = {
  countId: "count-running",
  docNumber: "OPN-202612-009",
  locationCode: "WAREHOUSE",
  locationName: "Gudang",
  status: "IN_PROGRESS",
  startedAt: "2026-12-14T01:00:00Z",
  startedBy: "admin-1",
  startedByName: "Admin",
  decidedBy: null,
  decidedAt: null,
  cancelReason: null,
  note: null,
  itemCount: 4,
  differenceCount: 0,
  totalDifferenceValue: "0",
};

function listMock() {
  mocks.listStockCounts.mockImplementation((args?: { status?: string }) => {
    if (args?.status === "IN_PROGRESS") {
      return Promise.resolve({
        items: [runningItem],
        total: 1,
        counts: { all: 1, inProgress: 1, approved: 0, cancelled: 0 },
        limit: 1,
        offset: 0,
      });
    }
    return Promise.resolve({
      items: [runningItem],
      total: 1,
      counts: { all: 1, inProgress: 1, approved: 0, cancelled: 0 },
      limit: 50,
      offset: 0,
    });
  });
}

function page() {
  return (
    <MemoryRouter>
      <StockCountsPage />
    </MemoryRouter>
  );
}

beforeEach(() => {
  vi.clearAllMocks();
  let keyCounter = 0;
  mocks.newIdempotencyKey.mockImplementation(() => `key-${++keyCounter}`);
  mocks.useAuth.mockReturnValue({ user: { role: "ADMIN" } });
  listMock();
  mocks.startStockCount.mockResolvedValue({
    countId: "count-new",
    docNumber: "OPN-202612-010",
    locationCode: "WAREHOUSE",
    locationId: "loc-wh",
    status: "IN_PROGRESS",
    note: null,
    startedBy: "admin-1",
    itemCount: 2,
    items: [],
    idempotencyKey: "key-1",
  });
});

describe("StockCountsPage", () => {
  it("menampilkan counts dan baris opname berjalan", async () => {
    render(page());

    expect(await screen.findAllByText("OPN-202612-009")).not.toHaveLength(0);
    expect(screen.getByText(/Berjalan \(1\)/)).toBeInTheDocument();
    expect(screen.getAllByRole("link", { name: /Detail/i }).length).toBeGreaterThan(0);
  });

  it("ADMIN memulai opname dari modal dengan kunci yang dikirim", async () => {
    const user = userEvent.setup();
    render(page());
    await screen.findAllByText("OPN-202612-009");

    await user.click(screen.getByRole("button", { name: /Mulai Opname/i }));
    await user.selectOptions(screen.getByLabelText("Lokasi opname"), "STORE");
    await user.click(screen.getByRole("button", { name: "Mulai opname" }));

    await waitFor(() => expect(mocks.startStockCount).toHaveBeenCalledTimes(1));
    expect(mocks.startStockCount).toHaveBeenCalledWith({
      location: "STORE",
      note: null,
      idempotencyKey: "key-1",
    });
  });

  it("galat MD02 opname berjalan menampilkan tautan ke opname yang berjalan", async () => {
    const user = userEvent.setup();
    const { StockServiceError } = await import("../services/stockService");
    mocks.startStockCount.mockRejectedValue(
      new StockServiceError("Masih ada opname berjalan di lokasi ini.", "MD02"),
    );
    render(page());
    await screen.findAllByText("OPN-202612-009");

    await user.click(screen.getByRole("button", { name: /Mulai Opname/i }));
    await user.click(screen.getByRole("button", { name: "Mulai opname" }));

    const link = await screen.findByRole("link", { name: /sedang berjalan/i });
    expect(link).toHaveAttribute("href", "/stok/opname/count-running");
    expect(screen.getByText(/Masih ada opname berjalan/i)).toBeInTheDocument();
  });

  it("OWNER tanpa tombol Mulai Opname", async () => {
    mocks.useAuth.mockReturnValue({ user: { role: "OWNER" } });
    render(page());
    await screen.findAllByText("OPN-202612-009");

    expect(screen.queryByRole("button", { name: /Mulai Opname/i })).not.toBeInTheDocument();
  });
});
