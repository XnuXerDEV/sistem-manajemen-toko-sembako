import { describe, expect, it } from "vitest";
import { md5 } from "./md5";
import { isTrivialPin, validatePinFormat } from "./pinValidation";

describe("md5", () => {
  it("menghasilkan vektor uji standar", () => {
    expect(md5("")).toBe("d41d8cd98f00b204e9800998ecf8427e");
    expect(md5("abc")).toBe("900150983cd24fb0d6963f7d28e17f72");
    expect(md5("message digest")).toBe("f96b697d7cb7938d525a2f31aaf161d0");
    expect(md5("The quick brown fox jumps over the lazy dog")).toBe(
      "9e107d9d372bb6826bd81d3542a419d6",
    );
  });
});

describe("pinValidation", () => {
  it("menolak format salah dan PIN mudah ditebak", () => {
    expect(validatePinFormat("12345")).toBe("PIN harus tepat 6 digit angka.");
    expect(validatePinFormat("abcdef")).toBe("PIN harus tepat 6 digit angka.");
    expect(validatePinFormat("111111")).toBe("PIN terlalu mudah ditebak.");
    expect(validatePinFormat("123123")).toBe("PIN terlalu mudah ditebak.");
    expect(validatePinFormat("234567")).toBe("PIN terlalu mudah ditebak.");
    expect(validatePinFormat("987654")).toBe("PIN terlalu mudah ditebak.");
    expect(isTrivialPin("222333")).toBe(true);
    expect(validatePinFormat("468135")).toBeNull();
  });
});
