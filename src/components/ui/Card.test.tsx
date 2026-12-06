import { render, screen } from "@testing-library/react";
import { describe, expect, it } from "vitest";
import { Card } from "./Card";

describe("Card", () => {
  it("menyediakan permukaan semantik dengan konten", () => {
    render(<Card aria-label="Ringkasan">Isi</Card>);

    expect(screen.getByRole("region", { name: "Ringkasan" })).toHaveTextContent(
      "Isi",
    );
    expect(screen.getByRole("region")).toHaveClass("border-outline-variant");
  });
});
