import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  CategoryManagerDialog,
  UnitManagerDialog,
} from "./CatalogManagerDialogs";

const mocks = vi.hoisted(() => ({
  upsertCategory: vi.fn(),
  upsertUnit: vi.fn(),
}));

vi.mock("../services/productService", () => ({
  ProductServiceError: class ProductServiceError extends Error {},
  upsertCategory: mocks.upsertCategory,
  upsertUnit: mocks.upsertUnit,
}));

beforeEach(() => {
  vi.clearAllMocks();
  mocks.upsertCategory.mockResolvedValue({});
  mocks.upsertUnit.mockResolvedValue({});
});

describe("CatalogManagerDialogs", () => {
  it("meminta konfirmasi tanpa alasan sebelum menonaktifkan kategori", async () => {
    const user = userEvent.setup();
    render(
      <CategoryManagerDialog
        open
        categories={[
          { id: "category-1", parent_id: null, name: "Bahan pokok", is_active: true },
        ]}
        units={[]}
        canWrite
        onClose={vi.fn()}
        onSaved={vi.fn().mockResolvedValue(undefined)}
      />,
    );

    await user.click(screen.getByRole("button", { name: "Ubah" }));
    await user.click(screen.getByLabelText("Kategori aktif"));
    await user.click(screen.getByRole("button", { name: "Simpan kategori" }));

    expect(
      await screen.findByRole("heading", { name: "Nonaktifkan kategori?" }),
    ).toBeInTheDocument();
    expect(screen.queryByLabelText(/alasan/i)).not.toBeInTheDocument();
    await user.click(screen.getByRole("button", { name: "Ya, nonaktifkan" }));

    await waitFor(() => {
      expect(mocks.upsertCategory).toHaveBeenCalledWith({
        id: "category-1",
        name: "Bahan pokok",
        parentId: null,
        isActive: false,
      });
    });
  });

  it("meminta konfirmasi tanpa alasan sebelum menonaktifkan satuan", async () => {
    const user = userEvent.setup();
    render(
      <UnitManagerDialog
        open
        categories={[]}
        units={[
          {
            id: "unit-1",
            code: "KG",
            name: "Kilogram",
            allow_fraction: true,
            is_active: true,
          },
        ]}
        canWrite
        onClose={vi.fn()}
        onSaved={vi.fn().mockResolvedValue(undefined)}
      />,
    );

    await user.click(screen.getByRole("button", { name: "Ubah" }));
    await user.click(screen.getByLabelText("Satuan aktif"));
    await user.click(screen.getByRole("button", { name: "Simpan satuan" }));

    expect(
      await screen.findByRole("heading", { name: "Nonaktifkan satuan?" }),
    ).toBeInTheDocument();
    expect(screen.queryByLabelText(/alasan/i)).not.toBeInTheDocument();
    await user.click(screen.getByRole("button", { name: "Ya, nonaktifkan" }));

    await waitFor(() => {
      expect(mocks.upsertUnit).toHaveBeenCalledWith({
        id: "unit-1",
        code: "KG",
        name: "Kilogram",
        allowFraction: true,
        isActive: false,
      });
    });
  });
});
