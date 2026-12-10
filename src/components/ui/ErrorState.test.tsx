import { fireEvent, render, screen } from "@testing-library/react";
import { describe, expect, it, vi } from "vitest";
import { ErrorState } from "./ErrorState";

describe("ErrorState", () => {
  it("meminta data dimuat ulang secara eksplisit", () => {
    const onRetry = vi.fn();
    render(<ErrorState description="Periksa koneksi lalu coba lagi." onRetry={onRetry} />);

    fireEvent.click(screen.getByRole("button", { name: "Muat Ulang Data" }));
    expect(onRetry).toHaveBeenCalledOnce();
  });
});
