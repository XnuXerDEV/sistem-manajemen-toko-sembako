import { fireEvent, render, screen } from "@testing-library/react";
import { describe, expect, it, vi } from "vitest";
import { Chip } from "./Chip";

describe("Chip", () => {
  it("menandai filter aktif dan menghapus chip input", () => {
    const onRemove = vi.fn();
    render(
      <>
        <Chip selected>Aktif</Chip>
        <Chip variant="input" onRemove={onRemove} removeLabel="Hapus Beras">
          Beras
        </Chip>
      </>,
    );

    expect(screen.getByRole("button", { name: "Aktif" })).toHaveAttribute(
      "aria-pressed",
      "true",
    );
    fireEvent.click(screen.getByRole("button", { name: "Hapus Beras" }));
    expect(onRemove).toHaveBeenCalledOnce();
  });
});
