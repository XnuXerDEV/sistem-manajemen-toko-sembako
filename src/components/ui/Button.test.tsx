import { fireEvent, render, screen } from "@testing-library/react";
import { describe, expect, it, vi } from "vitest";
import { Button } from "./Button";

describe("Button", () => {
  it("meneruskan aksi, varian, dan status disabled", () => {
    const onClick = vi.fn();
    render(
      <Button variant="danger" onClick={onClick} disabled>
        Hapus
      </Button>,
    );

    expect(screen.getByRole("button", { name: "Hapus" })).toBeDisabled();
    expect(screen.getByRole("button")).toHaveClass("bg-error");
    fireEvent.click(screen.getByRole("button"));
    expect(onClick).not.toHaveBeenCalled();
  });
});
