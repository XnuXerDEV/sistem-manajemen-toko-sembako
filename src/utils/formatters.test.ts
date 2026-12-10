import { describe, expect, it } from "vitest";
import {
  formatDateTimeWIB,
  formatQuantity,
  formatRupiah,
} from "./formatters";

describe("formatRupiah", () => {
  it("memformat string BIGINT tanpa kehilangan digit", () => {
    expect(formatRupiah("9007199254740993")).toBe("Rp9.007.199.254.740.993");
    expect(formatRupiah(12500)).toBe("Rp12.500");
  });

  it("menolak nilai uang pecahan atau number yang tidak aman", () => {
    expect(() => formatRupiah("1.5")).toThrow(TypeError);
    expect(() => formatRupiah(Number.MAX_SAFE_INTEGER + 1)).toThrow(RangeError);
  });
});

describe("formatQuantity", () => {
  it("memakai koma desimal dan titik ribuan", () => {
    expect(formatQuantity("12500.5000", "kg")).toBe("12.500,5 kg");
    expect(formatQuantity(0.5, "kg")).toBe("0,5 kg");
  });
});

describe("formatDateTimeWIB", () => {
  it("memformat tanggal dan waktu dalam zona Asia/Jakarta", () => {
    expect(formatDateTimeWIB("2026-12-06T06:30:00Z")).toBe(
      "06-12-2026, 13:30 WIB",
    );
    expect(() => formatDateTimeWIB("bukan tanggal")).toThrow(RangeError);
  });
});
