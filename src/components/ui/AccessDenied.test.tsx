import { render, screen } from "@testing-library/react";
import { describe, expect, it } from "vitest";
import { MemoryRouter } from "react-router-dom";
import { AccessDenied } from "./AccessDenied";

describe("AccessDenied", () => {
  it("menyampaikan penolakan akses dan tombol kembali", () => {
    render(
      <MemoryRouter>
        <AccessDenied />
      </MemoryRouter>,
    );

    expect(
      screen.getByRole("heading", {
        name: "Anda tidak memiliki akses ke data ini.",
      }),
    ).toBeVisible();
    expect(screen.getByRole("button", { name: "Kembali" })).toBeVisible();
  });
});
