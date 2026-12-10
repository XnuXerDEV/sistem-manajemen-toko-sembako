import { render } from "@testing-library/react";
import { describe, expect, it } from "vitest";
import { Skeleton } from "./Skeleton";

describe("Skeleton", () => {
  it("menyembunyikan placeholder dari pembaca layar", () => {
    const { container } = render(<Skeleton lines={3} />);

    expect(container.firstChild).toHaveAttribute("aria-hidden", "true");
    expect(container.firstChild?.childNodes).toHaveLength(3);
  });
});
