import { fireEvent, render, screen } from "@testing-library/react";
import { describe, expect, it, vi } from "vitest";
import { SearchBar } from "./SearchBar";

describe("SearchBar", () => {
  it("mengirim perubahan nilai dengan label aksesibel", () => {
    const onChange = vi.fn();
    render(
      <SearchBar
        label="Cari produk"
        value=""
        onChange={onChange}
        placeholder="Nama atau SKU"
      />,
    );

    fireEvent.change(screen.getByRole("searchbox", { name: "Cari produk" }), {
      target: { value: "beras" },
    });
    expect(onChange).toHaveBeenCalledWith("beras");
  });
});
