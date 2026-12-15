import { describe, expect, it } from "vitest";
import { displayDateToIso, isoToDisplayDate, maskDateInput } from "./dates";

describe("isoToDisplayDate", () => {
  it("mengubah ISO menjadi DD-MM-YYYY", () => {
    expect(isoToDisplayDate("2026-12-15")).toBe("15-12-2026");
    expect(isoToDisplayDate("2026-01-05")).toBe("05-01-2026");
  });

  it("kosong atau tidak valid menjadi string kosong", () => {
    expect(isoToDisplayDate("")).toBe("");
    expect(isoToDisplayDate(null)).toBe("");
    expect(isoToDisplayDate(undefined)).toBe("");
    expect(isoToDisplayDate("2026-02-31")).toBe("");
    expect(isoToDisplayDate("15-12-2026")).toBe("");
    expect(isoToDisplayDate("bukan-tanggal")).toBe("");
  });
});

describe("displayDateToIso", () => {
  it("menerima format tampil dan digit polos", () => {
    expect(displayDateToIso("15-12-2026")).toBe("2026-12-15");
    expect(displayDateToIso("15122026")).toBe("2026-12-15");
    expect(displayDateToIso("5-1-2026")).toBe("2026-01-05");
  });

  it("menormalkan paste ISO dan slash", () => {
    expect(displayDateToIso("2026-12-15")).toBe("2026-12-15");
    expect(displayDateToIso("15/12/2026")).toBe("2026-12-15");
  });

  it("menolak tanggal kalender tidak nyata", () => {
    expect(displayDateToIso("31-02-2026")).toBeNull();
    expect(displayDateToIso("15-13-2026")).toBeNull();
    expect(displayDateToIso("00-12-2026")).toBeNull();
    expect(displayDateToIso("15-00-2026")).toBeNull();
  });

  it("kabisat: 29-02 valid hanya di tahun kabisat", () => {
    expect(displayDateToIso("29-02-2024")).toBe("2024-02-29");
    expect(displayDateToIso("29-02-2026")).toBeNull();
    expect(displayDateToIso("29-02-2100")).toBeNull();
  });

  it("menolak kosong, huruf, sebagian, dan tahun di luar rentang", () => {
    expect(displayDateToIso("")).toBeNull();
    expect(displayDateToIso(null)).toBeNull();
    expect(displayDateToIso("ab-cd-efgh")).toBeNull();
    expect(displayDateToIso("15-12-26")).toBeNull();
    expect(displayDateToIso("15-12-1899")).toBeNull();
    expect(displayDateToIso("15-12-2101")).toBeNull();
    expect(displayDateToIso("15-12-2100")).toBe("2100-12-15");
  });
});

describe("maskDateInput", () => {
  it("menyisipkan '-' bertahap saat mengetik", () => {
    expect(maskDateInput("")).toBe("");
    expect(maskDateInput("1")).toBe("1");
    expect(maskDateInput("15")).toBe("15");
    expect(maskDateInput("151")).toBe("15-1");
    expect(maskDateInput("1512")).toBe("15-12");
    expect(maskDateInput("15122")).toBe("15-12-2");
    expect(maskDateInput("15122026")).toBe("15-12-2026");
  });

  it("memotong digit berlebih dan membuang huruf", () => {
    expect(maskDateInput("151220261234")).toBe("15-12-2026");
    expect(maskDateInput("ab15cd12ef2026")).toBe("15-12-2026");
    expect(maskDateInput("15-12-2026XYZ999")).toBe("15-12-2026");
  });

  it("menormalkan paste ISO dan slash", () => {
    expect(maskDateInput("2026-12-15")).toBe("15-12-2026");
    expect(maskDateInput("15/12/2026")).toBe("15-12-2026");
  });

  it("hasil mask selalu maksimal 10 karakter", () => {
    expect(maskDateInput("15122026").length).toBeLessThanOrEqual(10);
    expect(maskDateInput("999999999999").length).toBeLessThanOrEqual(10);
  });
});
