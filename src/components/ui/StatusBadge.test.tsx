import { render, screen } from "@testing-library/react";
import { describe, expect, it } from "vitest";
import { StatusBadge } from "./StatusBadge";

describe("StatusBadge", () => {
  it("menyampaikan label status dan jenisnya", () => {
    render(<StatusBadge kind="warning">Memeriksa</StatusBadge>);

    expect(screen.getByRole("status")).toHaveTextContent("Memeriksa");
    expect(screen.getByRole("status")).toHaveClass("bg-warning-container");
  });
});
