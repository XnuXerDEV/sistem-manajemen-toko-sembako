import { render, screen } from "@testing-library/react";
import { describe, expect, it } from "vitest";
import { EmptyState } from "./EmptyState";

describe("EmptyState", () => {
  it("forwards the next step when the list is empty", () => {
    render(
      <EmptyState
        title="Belum ada data"
        description="Tambahkan data untuk memulai."
        action={<button>Tambah</button>}
      />,
    );

    expect(screen.getByRole("heading", { name: "Belum ada data" })).toBeVisible();
    expect(screen.getByRole("button", { name: "Tambah" })).toBeVisible();
  });
});
