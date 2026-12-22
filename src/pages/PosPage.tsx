import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { Link } from "react-router-dom";
import { ArrowLeft, Search } from "lucide-react";
import { ApprovalModal } from "../components/ApprovalModal";
import { useAuth } from "../auth/useAuth";
import { CashierNav } from "../components/CashierNav";
import { useCashierSession } from "../components/CashierSessionContext";
import { useCashierSessionGuard } from "../components/useCashierSessionGuard";
import { Button } from "../components/ui/Button";
import { Card } from "../components/ui/Card";
import { EmptyState } from "../components/ui/EmptyState";
import { SelectField, TextField } from "../components/ui/FormFields";
import { Modal } from "../components/ui/Modal";
import { Skeleton } from "../components/ui/Skeleton";
import { StatusBadge } from "../components/ui/StatusBadge";
import type { ApprovalAction, ApprovalGrant } from "../services/approvalService";
import {
  cashSessionCurrent,
  type CashSessionCurrent,
} from "../services/cashService";
import { listCustomers, type Customer } from "../services/customerService";
import {
  getProduct,
  getProductConversions,
  getProductLookups,
  type Unit,
} from "../services/productService";
import {
  receivableCustomerGet,
} from "../services/receivableService";
import {
  saleCreate,
  salePreview,
  SaleServiceError,
  type SaleApprovalRequired,
  type SaleCreateResult,
  type SalePreviewResult,
} from "../services/saleService";
import {
  listStockSummary,
  type StockSummaryFilter,
  type StockSummaryItem,
} from "../services/stockService";
import { formatDateTimeWIB, formatQuantity, formatRupiah } from "../utils/formatters";
import {
  payloadSignature,
  usePayloadIdempotencyKey,
} from "../utils/idempotency";

const STOCK_DEBOUNCE_MS = 300;
const PREVIEW_DEBOUNCE_MS = 400;
const STORE_REQUEST_PATH = "/stok/permintaan";

interface UnitOption {
  id: string;
  code: string;
  name: string;
}

interface CartLine {
  key: number;
  productId: string;
  productName: string;
  sku: string;
  unitId: string;
  unitCode: string;
  unitName: string;
  unitOptions: UnitOption[];
  quantity: string;
  useWholesale: boolean;
  discountAmount: string;
  discountOpen: boolean;
}

type PaymentMode = "CASH" | "QRIS" | "TRANSFER" | "MIXED" | "CREDIT";

interface PaymentInputs {
  cashReceived: string;
  qris: string;
  transfer: string;
  credit: string;
}

interface PaymentPayload {
  cashReceived: string;
  qris: string;
  transfer: string;
  credit: string;
}

interface SubmitIssue {
  productId: string;
  code: string;
  message: string;
}

interface CachedApproval {
  grant: ApprovalGrant;
  signature: string;
}

interface ReceivableBanner {
  kind: "info" | "error";
  text: string;
  customerId?: string;
}

const EMPTY_PAYMENT: PaymentInputs = {
  cashReceived: "",
  qris: "",
  transfer: "",
  credit: "",
};

const PAYMENT_MODES: Array<{ value: PaymentMode; label: string }> = [
  { value: "CASH", label: "Tunai" },
  { value: "QRIS", label: "QRIS" },
  { value: "TRANSFER", label: "Transfer" },
  { value: "MIXED", label: "Campuran" },
  { value: "CREDIT", label: "Kredit" },
];

function errorMessage(error: unknown, fallback: string): string {
  if (error instanceof Error && error.message.trim() !== "") {
    return error.message;
  }
  return fallback;
}

function isPositiveInteger(value: string | null | undefined): boolean {
  if (!value || !/^-?\d+$/.test(value.trim())) return false;
  try {
    return BigInt(value.trim()) > 0n;
  } catch {
    return false;
  }
}

function formatSignedRupiah(value: string): string {
  if (isPositiveInteger(value)) return `+${formatRupiah(value)}`;
  return formatRupiah(value);
}

/** Teks kuantitas (koma desimal) -> string kanonis titik untuk RPC. */
function quantityToApi(text: string): string | null {
  const normalized = text.trim().replace(",", ".");
  if (!/^\d{1,15}(?:\.\d{1,3})?$/.test(normalized)) return null;
  const [wholeRaw, fractionRaw = ""] = normalized.split(".");
  const whole = wholeRaw.replace(/^0+(?=\d)/, "");
  const fraction = fractionRaw.replace(/0+$/, "");
  if (whole === "0" && fraction === "") return null;
  return fraction ? `${whole}.${fraction}` : whole;
}

function moneyInput(raw: string): string {
  return raw.replace(/\D/g, "").slice(0, 18);
}

function paymentValue(value: string): string {
  return value.trim() === "" ? "0" : value.trim();
}

function sourceLabel(source: string | null): string {
  if (source === "NORMAL") return "Normal";
  if (source === "WHOLESALE") return "Grosir";
  if (source === "CUSTOMER") return "Harga Pelanggan";
  return "—";
}

function methodLabelFromSaved(saved: SaleCreateResult): string {
  const parts: string[] = [];
  if (isPositiveInteger(saved.qrisAmount)) parts.push("QRIS");
  if (isPositiveInteger(saved.transferAmount)) parts.push("Transfer");
  if (isPositiveInteger(saved.creditAmount)) parts.push("Kredit");
  if (
    isPositiveInteger(saved.cashDue) ||
    (isPositiveInteger(saved.cashReceived) && parts.length === 0)
  ) {
    parts.push("Tunai");
  }
  if (parts.length === 0) return "—";
  if (parts.length === 1) return parts[0];
  return `Campuran (${parts.join(" + ")})`;
}

function approvalSignatureFor(request: SaleApprovalRequired): string {
  return payloadSignature({
    action: request.action,
    subject: request.subject,
    amount: request.amount,
  });
}

function cachedApprovalValid(
  cached: CachedApproval | undefined,
  signature: string,
): cached is CachedApproval {
  if (!cached) return false;
  if (cached.signature !== signature) return false;
  const expires = Date.parse(cached.grant.expiresAt);
  return Number.isNaN(expires) ? true : expires > Date.now();
}

function buildUnitOption(
  unitId: string,
  unitsById: Map<string, Unit>,
): UnitOption {
  const unit = unitsById.get(unitId);
  return {
    id: unitId,
    code: unit?.code ?? unitId,
    name: unit?.name ?? "",
  };
}

export function PosPage() {
  const { user } = useAuth();
  const { active: cashierSession } = useCashierSession();
  const isOwnerOrAdmin = user?.role === "OWNER" || user?.role === "ADMIN";
  const guardSessionError = useCashierSessionGuard();
  // OWNER/ADMIN tidak pernah diarahkan ulang oleh penjaga sesi kasir perangkat.
  const handleSessionError = useCallback(
    (cause: unknown) => {
      if (isOwnerOrAdmin) return false;
      return guardSessionError(cause);
    },
    [isOwnerOrAdmin, guardSessionError],
  );
  const cashierSessionId = cashierSession?.sessionId ?? null;
  const cashierEpoch = cashierSession?.epoch ?? null;
  // OWNER/ADMIN tidak memerlukan sesi kasir perangkat; kasir tetap wajib.
  const cashierParams = useMemo(
    () =>
      isOwnerOrAdmin
        ? null
        : cashierSessionId !== null && cashierEpoch !== null
          ? { cashierSessionId, epoch: cashierEpoch }
          : null,
    [isOwnerOrAdmin, cashierSessionId, cashierEpoch],
  );
  const effectiveCashierSessionId = cashierParams?.cashierSessionId ?? null;
  const effectiveCashierEpoch = cashierParams?.epoch ?? null;

  const [sessionNotice, setSessionNotice] = useState<string | null>(null);
  const [cashSession, setCashSession] = useState<CashSessionCurrent | null>(
    null,
  );
  const [sessionLoading, setSessionLoading] = useState(true);
  const [sessionLoadError, setSessionLoadError] = useState<string | null>(null);
  const [cashReloadTick, setCashReloadTick] = useState(0);

  const [lookupLoading, setLookupLoading] = useState(true);
  const [units, setUnits] = useState<Unit[]>([]);
  const [lookupError, setLookupError] = useState<string | null>(null);
  const [lookupReloadTick, setLookupReloadTick] = useState(0);

  const [products, setProducts] = useState<StockSummaryItem[]>([]);
  const [productsLoading, setProductsLoading] = useState(false);
  const [productsError, setProductsError] = useState<string | null>(null);
  const [productSearch, setProductSearch] = useState("");
  const [productFilter, setProductFilter] = useState<StockSummaryFilter>("ALL");
  const [stockReloadTick, setStockReloadTick] = useState(0);
  const [addPending, setAddPending] = useState<string | null>(null);
  const [addNotice, setAddNotice] = useState<string | null>(null);
  const [unitNotice, setUnitNotice] = useState<string | null>(null);

  const [customers, setCustomers] = useState<Customer[]>([]);
  const [customersLoading, setCustomersLoading] = useState(true);
  const [customersError, setCustomersError] = useState<string | null>(null);
  const [customersReloadTick, setCustomersReloadTick] = useState(0);
  const [selectedCustomer, setSelectedCustomer] = useState<string | null>(null);
  const [receivableBanner, setReceivableBanner] =
    useState<ReceivableBanner | null>(null);
  const [receivableReloadTick, setReceivableReloadTick] = useState(0);

  const [lines, setLines] = useState<CartLine[]>([]);
  const [mode, setMode] = useState<PaymentMode>("CASH");
  const [paymentInputs, setPaymentInputs] =
    useState<PaymentInputs>(EMPTY_PAYMENT);

  const [previewState, setPreviewState] = useState<{
    signature: string;
    result: SalePreviewResult;
  } | null>(null);
  const [lastPreview, setLastPreview] = useState<SalePreviewResult | null>(
    null,
  );
  const [previewLoading, setPreviewLoading] = useState(false);
  const [previewError, setPreviewError] = useState<string | null>(null);
  const [previewReloadTick, setPreviewReloadTick] = useState(0);

  const [confirmOpen, setConfirmOpen] = useState(false);
  const [approvalOpen, setApprovalOpen] = useState(false);
  const [pendingApproval, setPendingApproval] =
    useState<SaleApprovalRequired | null>(null);
  const [submitting, setSubmitting] = useState(false);
  const [submitError, setSubmitError] = useState<string | null>(null);
  const [submitErrorCode, setSubmitErrorCode] = useState<string | null>(null);
  const [submitRetryable, setSubmitRetryable] = useState(false);
  const [submitIssues, setSubmitIssues] = useState<SubmitIssue[]>([]);
  const [success, setSuccess] = useState<SaleCreateResult | null>(null);

  const idempotencyKey = usePayloadIdempotencyKey();
  const lineKeyRef = useRef(0);
  const previewSeqRef = useRef(0);
  const submittingRef = useRef(false);
  const approvalIdsRef = useRef<Record<string, string>>({});
  const approvalCacheRef = useRef<Map<string, CachedApproval>>(new Map());

  const unitsById = useMemo(
    () => new Map(units.map((unit) => [unit.id, unit])),
    [units],
  );

  // Sesi kasir perangkat + sesi kas OPEN.
  useEffect(() => {
    let active = true;
    setSessionLoading(true);
    setSessionLoadError(null);
    void cashSessionCurrent()
      .then((current) => {
        if (active) setCashSession(current);
      })
      .catch((cause: unknown) => {
        if (!active) return;
        setCashSession(null);
        if (handleSessionError(cause)) return;
        setSessionLoadError(
          errorMessage(cause, "Gagal memuat sesi kas. Coba lagi."),
        );
      })
      .finally(() => {
        if (active) setSessionLoading(false);
      });
    return () => {
      active = false;
    };
  }, [cashReloadTick, handleSessionError]);

  // Daftar satuan untuk label & konversi.
  useEffect(() => {
    let active = true;
    setLookupLoading(true);
    setLookupError(null);
    void getProductLookups()
      .then((lookups) => {
        if (active) setUnits(lookups.units);
      })
      .catch((cause: unknown) => {
        if (!active) return;
        setUnits([]);
        setLookupError(errorMessage(cause, "Gagal memuat daftar satuan."));
      })
      .finally(() => {
        if (active) setLookupLoading(false);
      });
    return () => {
      active = false;
    };
  }, [lookupReloadTick]);

  // Pencarian produk (stok Toko) debounce 300 ms.
  useEffect(() => {
    let active = true;
    setProductsLoading(true);
    setProductsError(null);
    const timer = window.setTimeout(() => {
      void listStockSummary({
        search: productSearch.trim() || undefined,
        filter: productFilter,
        limit: 50,
        offset: 0,
      })
        .then((page) => {
          if (active) setProducts(page.items);
        })
        .catch((cause: unknown) => {
          if (!active) return;
          setProducts([]);
          setProductsError(
            errorMessage(cause, "Gagal memuat daftar produk."),
          );
        })
        .finally(() => {
          if (active) setProductsLoading(false);
        });
    }, STOCK_DEBOUNCE_MS);
    return () => {
      active = false;
      window.clearTimeout(timer);
    };
  }, [productSearch, productFilter, stockReloadTick]);

  // Pelanggan aktif untuk penjualan.
  useEffect(() => {
    let active = true;
    setCustomersLoading(true);
    setCustomersError(null);
    void listCustomers({
      search: "",
      category: null,
      status: "ACTIVE",
      limit: 100,
      offset: 0,
    })
      .then((page) => {
        if (active) setCustomers(page.items);
      })
      .catch((cause: unknown) => {
        if (!active) return;
        setCustomers([]);
        setCustomersError(
          errorMessage(cause, "Gagal memuat daftar pelanggan."),
        );
      })
      .finally(() => {
        if (active) setCustomersLoading(false);
      });
    return () => {
      active = false;
    };
  }, [customersReloadTick]);

  // Banner piutang pelanggan terpilih (galat tidak merusak POS).
  useEffect(() => {
    if (!selectedCustomer) {
      setReceivableBanner(null);
      return;
    }
    let active = true;
    setReceivableBanner(null);
    void receivableCustomerGet(selectedCustomer)
      .then((detail) => {
        if (!active) return;
        if (isPositiveInteger(detail.outstanding)) {
          setReceivableBanner({
            kind: "info",
            text: `${detail.customerName} masih punya piutang ${formatRupiah(detail.outstanding)}`,
            customerId: detail.customerId,
          });
        } else {
          setReceivableBanner(null);
        }
      })
      .catch((cause: unknown) => {
        if (!active) return;
        setReceivableBanner({
          kind: "error",
          text: errorMessage(
            cause,
            "Gagal memuat informasi piutang pelanggan.",
          ),
        });
      });
    return () => {
      active = false;
    };
  }, [selectedCustomer, receivableReloadTick]);

  // Peringatan meninggalkan halaman saat keranjang tidak kosong.
  const hasCartItems = lines.length > 0;
  useEffect(() => {
    if (!hasCartItems) return;
    const handler = (event: BeforeUnloadEvent) => {
      event.preventDefault();
      event.returnValue = "";
    };
    window.addEventListener("beforeunload", handler);
    return () => window.removeEventListener("beforeunload", handler);
  }, [hasCartItems]);

  const paymentPayload = useMemo<PaymentPayload>(() => {
    const cash = paymentValue(paymentInputs.cashReceived);
    const qris = paymentValue(paymentInputs.qris);
    const transfer = paymentValue(paymentInputs.transfer);
    const credit = selectedCustomer
      ? paymentValue(paymentInputs.credit)
      : "0";
    if (mode === "CASH") {
      return { cashReceived: cash, qris: "0", transfer: "0", credit: "0" };
    }
    if (mode === "QRIS") {
      return { cashReceived: "0", qris, transfer: "0", credit: "0" };
    }
    if (mode === "TRANSFER") {
      return { cashReceived: "0", qris: "0", transfer, credit: "0" };
    }
    if (mode === "CREDIT") {
      return {
        cashReceived: cash,
        qris: "0",
        transfer: "0",
        credit,
      };
    }
    return { cashReceived: cash, qris, transfer, credit };
  }, [mode, paymentInputs, selectedCustomer]);

  const preparedLines = useMemo(
    () =>
      lines.map((line) => ({
        line,
        quantity: quantityToApi(line.quantity),
      })),
    [lines],
  );
  const hasInvalidQuantity = preparedLines.some(
    (item) => item.quantity === null,
  );
  const linesPayload = useMemo(
    () =>
      preparedLines
        .filter(
          (item): item is { line: CartLine; quantity: string } =>
            item.quantity !== null,
        )
        .map(({ line, quantity }) => ({
          productId: line.productId,
          unitId: line.unitId,
          quantity,
          useWholesale: line.useWholesale,
          discountAmount: paymentValue(line.discountAmount),
        })),
    [preparedLines],
  );

  const previewSignature = useMemo(
    () =>
      payloadSignature({
        lines: lines.map((line) => ({
          productId: line.productId,
          unitId: line.unitId,
          quantity: line.quantity,
          useWholesale: line.useWholesale,
          discountAmount: line.discountAmount,
        })),
        customerId: selectedCustomer,
        payment: paymentPayload,
        cashierSessionId: effectiveCashierSessionId,
        epoch: effectiveCashierEpoch,
      }),
    [
      lines,
      selectedCustomer,
      paymentPayload,
      effectiveCashierSessionId,
      effectiveCashierEpoch,
    ],
  );

  const previewRequest = useMemo(
    () => ({
      lines: linesPayload,
      customerId: selectedCustomer,
      payment: paymentPayload,
      ...(cashierParams ? { cashierSession: cashierParams } : {}),
    }),
    [linesPayload, selectedCustomer, paymentPayload, cashierParams],
  );

  // Pratinjau otomatis debounce 400 ms; respons usang dibuang.
  useEffect(() => {
    let cancelled = false;
    if (lines.length === 0 || hasInvalidQuantity) {
      setPreviewState(null);
      setLastPreview(null);
      setPreviewLoading(false);
      setPreviewError(null);
      return;
    }
    setPreviewLoading(true);
    setPreviewError(null);
    const timer = window.setTimeout(() => {
      const sequence = ++previewSeqRef.current;
      void salePreview(previewRequest)
        .then((result) => {
          if (cancelled || sequence !== previewSeqRef.current) return;
          setPreviewState({ signature: previewSignature, result });
          setLastPreview(result);
          setSubmitIssues([]);
          const nonNormalProductIds = new Set(
            result.lines
              .filter((line) => line.priceSource !== "NORMAL")
              .map((line) => line.productId),
          );
          if (nonNormalProductIds.size > 0) {
            setLines((current) => {
              const needsReset = current.some(
                (line) =>
                  nonNormalProductIds.has(line.productId) &&
                  (line.discountAmount !== "0" || line.discountOpen),
              );
              if (!needsReset) return current;
              return current.map((line) =>
                nonNormalProductIds.has(line.productId)
                  ? { ...line, discountAmount: "0", discountOpen: false }
                  : line,
              );
            });
          }
        })
        .catch((cause: unknown) => {
          if (cancelled || sequence !== previewSeqRef.current) return;
          setPreviewState(null);
          setLastPreview(null);
          if (handleSessionError(cause)) {
            setSessionNotice(
              "Sesi kasir berakhir. Transaksi BELUM tersimpan.",
            );
            return;
          }
          setPreviewError(
            errorMessage(cause, "Gagal memuat pratinjau penjualan."),
          );
        })
        .finally(() => {
          if (!cancelled && sequence === previewSeqRef.current) {
            setPreviewLoading(false);
          }
        });
    }, PREVIEW_DEBOUNCE_MS);
    return () => {
      cancelled = true;
      window.clearTimeout(timer);
    };
  }, [
    previewSignature,
    previewRequest,
    previewReloadTick,
    hasInvalidQuantity,
    lines.length,
    handleSessionError,
  ]);

  const effectivePreview =
    previewState && previewState.signature === previewSignature
      ? previewState.result
      : null;
  const displayPreview = effectivePreview ?? lastPreview;

  const previewLineByProduct = useMemo(() => {
    const map = new Map<
      string,
      SalePreviewResult["lines"][number]
    >();
    for (const line of displayPreview?.lines ?? []) {
      map.set(line.productId, line);
    }
    return map;
  }, [displayPreview]);

  const hasBelowCost =
    effectivePreview?.lines.some((line) => line.belowCost === true) ?? false;
  const canPay = Boolean(
    effectivePreview?.canCheckout &&
      !effectivePreview.needsCashSession &&
      !hasInvalidQuantity,
  );

  const handleCustomerChange = (value: string) => {
    const next = value === "" ? null : value;
    setSelectedCustomer(next);
    if (next === null && mode === "CREDIT") setMode("CASH");
  };

  const updateLine = (key: number, patch: Partial<CartLine>) => {
    setLines((current) =>
      current.map((line) =>
        line.key === key ? { ...line, ...patch } : line,
      ),
    );
  };

  const removeLine = (key: number) => {
    setLines((current) => current.filter((line) => line.key !== key));
  };

  const changeLineUnit = (key: number, unitId: string) => {
    const line = lines.find((entry) => entry.key === key);
    const option = line?.unitOptions.find((entry) => entry.id === unitId);
    if (!line || !option) return;
    updateLine(key, {
      unitId: option.id,
      unitCode: option.code,
      unitName: option.name,
    });
  };

  const handleAddProduct = async (item: StockSummaryItem) => {
    if (!isPositiveInteger(item.storeQty)) return;
    if (lines.some((line) => line.productId === item.productId)) {
      setAddNotice("Produk sudah ada di keranjang.");
      return;
    }
    if (addPending) return;
    setAddPending(item.productId);
    setAddNotice(null);
    setUnitNotice(null);
    try {
      let saleUnitId = item.baseUnitId;
      const conversionIds: string[] = [];
      let incomplete = false;
      try {
        const product = await getProduct(item.productId);
        saleUnitId = product.sale_unit_id;
      } catch {
        incomplete = true;
      }
      try {
        const conversions = await getProductConversions(item.productId);
        for (const conversion of conversions) {
          if (
            typeof conversion.unit_id === "string" &&
            conversion.unit_id !== "" &&
            !conversionIds.includes(conversion.unit_id)
          ) {
            conversionIds.push(conversion.unit_id);
          }
        }
      } catch {
        incomplete = true;
      }
      if (incomplete) {
        setUnitNotice(
          "Daftar satuan lengkap tidak dapat dimuat; hanya satuan yang tersedia yang ditampilkan.",
        );
      }
      const optionIds = Array.from(new Set([saleUnitId, ...conversionIds]));
      const unitOptions = optionIds.map((unitId) =>
        buildUnitOption(unitId, unitsById),
      );
      const defaultUnit =
        unitOptions[0] ?? buildUnitOption(item.baseUnitId, unitsById);
      lineKeyRef.current += 1;
      const key = lineKeyRef.current;
      setLines((current) => {
        if (current.some((line) => line.productId === item.productId)) {
          return current;
        }
        return [
          ...current,
          {
            key,
            productId: item.productId,
            productName: item.name,
            sku: item.sku,
            unitId: defaultUnit.id,
            unitCode: defaultUnit.code,
            unitName: defaultUnit.name,
            unitOptions:
              unitOptions.length > 0 ? unitOptions : [defaultUnit],
            quantity: "1",
            useWholesale: false,
            discountAmount: "0",
            discountOpen: false,
          },
        ];
      });
    } finally {
      setAddPending(null);
    }
  };

  const setApprovalIdsBoth = (ids: Record<string, string>) => {
    approvalIdsRef.current = ids;
  };

  function continueApprovals(ids: Record<string, string>) {
    if (!effectivePreview) return;
    const nextIds = { ...ids };
    for (const request of effectivePreview.approvalsRequired) {
      if (nextIds[request.action]) continue;
      const signature = approvalSignatureFor(request);
      const cached = approvalCacheRef.current.get(request.action);
      if (cachedApprovalValid(cached, signature)) {
        nextIds[request.action] = cached.grant.approvalId;
        continue;
      }
      approvalIdsRef.current = nextIds;
      setPendingApproval(request);
      setApprovalOpen(true);
      return;
    }
    setApprovalIdsBoth(nextIds);
    void executeSale(nextIds);
  }

  async function executeSale(ids: Record<string, string>) {
    if (submittingRef.current) return;
    const requestLines = linesPayload.map((line) => ({ ...line }));
    const requestPayment: PaymentPayload = { ...paymentPayload };
    const requestApprovals = {
      discountApprovalId: ids.DISCOUNT ?? null,
      belowCostApprovalId: ids.BELOW_COST_SALE ?? null,
    };
    const key = idempotencyKey.get({
      lines: requestLines,
      customerId: selectedCustomer,
      payment: requestPayment,
      approvals: requestApprovals,
      cashierSessionId: effectiveCashierSessionId,
      epoch: effectiveCashierEpoch,
    });
    submittingRef.current = true;
    setSubmitting(true);
    setSubmitError(null);
    setSubmitErrorCode(null);
    setSubmitRetryable(false);
    setSubmitIssues([]);
    try {
      const saved = await saleCreate({
        lines: requestLines,
        customerId: selectedCustomer,
        payment: requestPayment,
        approvals: requestApprovals,
        idempotencyKey: key,
        ...(cashierParams ? { cashierSession: cashierParams } : {}),
      });
      idempotencyKey.reset();
      approvalCacheRef.current.clear();
      approvalIdsRef.current = {};
      setApprovalOpen(false);
      setPendingApproval(null);
      setConfirmOpen(false);
      setLines([]);
      setMode("CASH");
      setPaymentInputs(EMPTY_PAYMENT);
      setSelectedCustomer(null);
      setReceivableBanner(null);
      setPreviewState(null);
      setLastPreview(null);
      setPreviewError(null);
      setSubmitError(null);
      setSubmitErrorCode(null);
      setSubmitIssues([]);
      setAddNotice(null);
      setUnitNotice(null);
      setSuccess(saved);
      setStockReloadTick((value) => value + 1);
    } catch (cause: unknown) {
      const serviceError =
        cause instanceof SaleServiceError ? cause : null;
      const code = serviceError?.code;
      if (code === "SES02" || code === "SES03") {
        setSessionNotice(
          "Sesi kasir berakhir. Transaksi BELUM tersimpan.",
        );
        setSubmitError("Transaksi BELUM tersimpan.");
        setSubmitErrorCode(code);
        handleSessionError(cause);
        return;
      }
      if (code) idempotencyKey.reset();
      if (code === "SAL03") {
        setSubmitError("Harga berubah, periksa keranjang.");
        setSubmitErrorCode(code);
        setPreviewReloadTick((value) => value + 1);
        return;
      }
      if (code === "STK02") {
        setSubmitError("Stok Toko berubah, periksa keranjang.");
        setSubmitErrorCode(code);
        const productId =
          typeof serviceError?.details?.product_id === "string"
            ? serviceError.details.product_id
            : null;
        if (productId) {
          setSubmitIssues([
            {
              productId,
              code: "STK02",
              message: serviceError?.message ?? "Stok Toko tidak mencukupi.",
            },
          ]);
        }
        setPreviewReloadTick((value) => value + 1);
        return;
      }
      if (code === "CSH03") {
        setSubmitError(
          serviceError?.message || "Buka kas terlebih dahulu.",
        );
        setSubmitErrorCode(code);
        return;
      }
      if (code === "SAL01") {
        let message =
          serviceError?.message || "Keranjang atau pembayaran belum valid.";
        const rawIssues = serviceError?.details?.issues;
        if (Array.isArray(rawIssues)) {
          const parsed: SubmitIssue[] = [];
          for (const group of rawIssues) {
            if (typeof group !== "object" || group === null) continue;
            const groupRecord = group as Record<string, unknown>;
            const productId =
              typeof groupRecord.product_id === "string"
                ? groupRecord.product_id
                : "";
            const list = Array.isArray(groupRecord.issues)
              ? groupRecord.issues
              : [];
            for (const entry of list) {
              if (typeof entry !== "object" || entry === null) continue;
              const issue = entry as Record<string, unknown>;
              const issueCode =
                typeof issue.code === "string" ? issue.code : "";
              const issueMessage =
                typeof issue.message === "string" ? issue.message : "";
              if (productId && issueMessage) {
                parsed.push({
                  productId,
                  code: issueCode,
                  message: issueMessage,
                });
              }
            }
          }
          if (parsed.length > 0) setSubmitIssues(parsed);
        }
        const paymentIssue = serviceError?.details?.payment_issue;
        if (
          typeof paymentIssue === "object" &&
          paymentIssue !== null &&
          typeof (paymentIssue as Record<string, unknown>).message === "string"
        ) {
          message = `${message} ${String(
            (paymentIssue as Record<string, unknown>).message,
          )}`;
        }
        setSubmitError(message);
        setSubmitErrorCode(code);
        setPreviewReloadTick((value) => value + 1);
        return;
      }
      if (
        code === "APR01" ||
        code === "APR02" ||
        code === "APR03" ||
        code === "APR04"
      ) {
        setSubmitError(
          serviceError?.message ||
            "Persetujuan tidak valid. Minta persetujuan ulang.",
        );
        setSubmitErrorCode(code);
        if (code === "APR03") {
          const expiredId =
            typeof serviceError?.details?.approval_id === "string"
              ? serviceError.details.approval_id
              : null;
          for (const [action, cached] of Array.from(
            approvalCacheRef.current.entries(),
          )) {
            const used = Object.values(ids).includes(cached.grant.approvalId);
            if (
              (expiredId && cached.grant.approvalId === expiredId) ||
              (!expiredId && used)
            ) {
              approvalCacheRef.current.delete(action);
            }
          }
          const remaining: Record<string, string> = {};
          for (const request of effectivePreview?.approvalsRequired ?? []) {
            const cached = approvalCacheRef.current.get(request.action);
            if (cachedApprovalValid(cached, approvalSignatureFor(request))) {
              remaining[request.action] = cached.grant.approvalId;
            }
          }
          setApprovalIdsBoth(remaining);
          continueApprovals(remaining);
        } else {
          approvalCacheRef.current.clear();
          setApprovalIdsBoth({});
          if (code === "APR04") {
            setPreviewReloadTick((value) => value + 1);
          }
        }
        return;
      }
      setSubmitError(
        errorMessage(cause, "Gagal menyimpan transaksi. Coba lagi."),
      );
      setSubmitErrorCode(code ?? null);
      setSubmitRetryable(!code);
    } finally {
      submittingRef.current = false;
      setSubmitting(false);
    }
  }

  const handleApproved = (grant: ApprovalGrant) => {
    if (!pendingApproval) return;
    const signature = approvalSignatureFor(pendingApproval);
    approvalCacheRef.current.set(pendingApproval.action, {
      grant,
      signature,
    });
    const nextIds = {
      ...approvalIdsRef.current,
      [pendingApproval.action]: grant.approvalId,
    };
    setApprovalIdsBoth(nextIds);
    setPendingApproval(null);
    setApprovalOpen(false);
    continueApprovals(nextIds);
  };

  const handleApprovalCancel = () => {
    setApprovalOpen(false);
    setPendingApproval(null);
    setSubmitError("Persetujuan dibatalkan. Transaksi belum disimpan.");
    setSubmitErrorCode(null);
    setSubmitRetryable(false);
  };

  const openConfirm = () => {
    if (!canPay || submitting || !effectivePreview) return;
    setSubmitError(null);
    setSubmitErrorCode(null);
    setSubmitRetryable(false);
    setConfirmOpen(true);
  };

  const handleConfirmCheckout = () => {
    if (!canPay || submitting || !effectivePreview) return;
    setConfirmOpen(false);
    setSubmitError(null);
    setSubmitErrorCode(null);
    setSubmitRetryable(false);
    setSubmitIssues([]);
    setApprovalIdsBoth({});
    continueApprovals({});
  };

  const retrySubmit = () => {
    if (submitting || !effectivePreview || !canPay) return;
    setSubmitError(null);
    setSubmitErrorCode(null);
    setSubmitRetryable(false);
    continueApprovals(approvalIdsRef.current);
  };

  const handleNewTransaction = () => {
    idempotencyKey.reset();
    approvalCacheRef.current.clear();
    setApprovalIdsBoth({});
    setSuccess(null);
    setSubmitError(null);
    setSubmitErrorCode(null);
    setSubmitRetryable(false);
    setSubmitIssues([]);
    setPreviewState(null);
    setLastPreview(null);
    setPreviewError(null);
    setLines([]);
    setMode("CASH");
    setPaymentInputs(EMPTY_PAYMENT);
    setSelectedCustomer(null);
    setReceivableBanner(null);
    setSessionNotice(null);
    setCashReloadTick((value) => value + 1);
    setStockReloadTick((value) => value + 1);
  };

  const locked = submitting || approvalOpen;

  if (success) {
    return (
      <section
        className="mx-auto max-w-5xl space-y-6"
        aria-labelledby="pos-success-title"
      >
        <CashierNav />
        <Card className="border-success/40">
          <div className="flex flex-col gap-4">
            <div>
              <StatusBadge kind="success">Tersimpan</StatusBadge>
              <h1
                id="pos-success-title"
                className="mt-3 text-2xl font-semibold text-on-surface"
              >
                Transaksi Tersimpan
              </h1>
              <p className="mt-1 font-mono text-sm font-semibold text-on-surface">
                {success.saleNumber}
              </p>
              <p className="mt-1 text-sm tabular-nums text-on-surface-variant">
                {formatDateTimeWIB(success.soldAt)}
              </p>
            </div>
            <dl className="grid gap-2 text-sm sm:grid-cols-2">
              <div className="flex justify-between gap-3 rounded-sm bg-surface-container-low p-3">
                <dt className="text-on-surface-variant">Total</dt>
                <dd className="font-semibold tabular-nums text-on-surface">
                  {formatRupiah(success.totalFinal)}
                </dd>
              </div>
              <div className="flex justify-between gap-3 rounded-sm bg-surface-container-low p-3">
                <dt className="text-on-surface-variant">Metode</dt>
                <dd className="font-semibold text-on-surface">
                  {methodLabelFromSaved(success)}
                </dd>
              </div>
              <div className="flex justify-between gap-3 rounded-sm bg-surface-container-low p-3">
                <dt className="text-on-surface-variant">Kembalian</dt>
                <dd className="font-semibold tabular-nums text-on-surface">
                  {formatRupiah(success.changeGiven)}
                </dd>
              </div>
              <div className="flex justify-between gap-3 rounded-sm bg-surface-container-low p-3">
                <dt className="text-on-surface-variant">Piutang</dt>
                <dd className="font-semibold tabular-nums text-on-surface">
                  {formatRupiah(success.creditAmount)}
                </dd>
              </div>
            </dl>
            <div className="flex flex-col gap-2 sm:flex-row">
              <Button variant="outlined" onClick={handleNewTransaction}>
                Transaksi Baru
              </Button>
              <Link
                to={`/penjualan/${success.saleId}`}
                className="inline-flex min-h-11 items-center justify-center rounded-sm bg-primary px-4 font-semibold text-on-primary hover:bg-primary-container"
              >
                Lihat Detail
              </Link>
            </div>
          </div>
        </Card>
      </section>
    );
  }

  const cashSessionBlocked =
    !sessionLoading &&
    (cashSession === null || cashSession.status !== "OPEN");
  // OWNER/ADMIN tidak diblokir oleh absence sesi kasir perangkat;
  // kasir tetap membutuhkan sesi kasir aktif.
  const cashierSessionBlocked = !isOwnerOrAdmin && !cashierSession;
  const sessionBlocked = cashSessionBlocked || cashierSessionBlocked;

  if (sessionBlocked) {
    return (
      <section className="mx-auto max-w-5xl space-y-4">
        <CashierNav />
        {sessionNotice ? (
          <p
            role="alert"
            className="rounded-sm border border-error/30 bg-error-container p-3 text-sm text-on-error-container"
          >
            {sessionNotice}
          </p>
        ) : null}
        {sessionLoadError ? (
          <div
            role="alert"
            className="flex flex-wrap items-center justify-between gap-2 rounded-sm border border-error/30 bg-error-container p-3 text-sm text-on-error-container"
          >
            <span>{sessionLoadError}</span>
            <Button
              variant="outlined"
              onClick={() => setCashReloadTick((value) => value + 1)}
            >
              Coba lagi
            </Button>
          </div>
        ) : null}
        <Card className="border-warning/40">
          <div className="flex flex-col items-center gap-3 py-6 text-center">
            <StatusBadge kind="warning">Kas belum dibuka</StatusBadge>
            <h1 className="text-2xl font-semibold text-on-surface">
              Buka kas terlebih dahulu.
            </h1>
            <p className="max-w-md text-sm leading-6 text-on-surface-variant">
              Seluruh layar POS dinonaktifkan sampai sesi kas hari ini dibuka.
            </p>
            <Link
              to="/kas"
              className="inline-flex min-h-11 items-center justify-center rounded-sm bg-primary px-4 font-semibold text-on-primary hover:bg-primary-container"
            >
              Buka Kas
            </Link>
          </div>
        </Card>
      </section>
    );
  }

  if (sessionLoading || (lookupLoading && units.length === 0)) {
    return (
      <section
        className="mx-auto max-w-5xl space-y-3"
        role="status"
        aria-label="Memuat layar kasir"
      >
        <Skeleton className="h-10 w-64" />
        <Skeleton className="h-40 w-full" />
        <Skeleton className="h-40 w-full" />
      </section>
    );
  }

  const payment = displayPreview?.payment ?? null;
  const confirmPayment = effectivePreview?.payment ?? null;

  return (
    <section
      className="mx-auto max-w-5xl space-y-6"
      aria-labelledby="pos-title"
    >
      <div className="flex flex-wrap items-center justify-between gap-2">
        <Link
          to="/kasir"
          className="inline-flex min-h-11 items-center gap-2 text-sm font-semibold text-on-surface"
        >
          <ArrowLeft aria-hidden="true" size={17} />
          Kembali ke Kasir
        </Link>
        <h1 id="pos-title" className="text-2xl font-semibold text-on-surface">
          Penjualan
        </h1>
      </div>

      <CashierNav />

      {sessionNotice ? (
        <p
          role="alert"
          className="rounded-sm border border-error/30 bg-error-container p-3 text-sm text-on-error-container"
        >
          {sessionNotice}
        </p>
      ) : null}

      {sessionLoadError ? (
        <div
          role="alert"
          className="flex flex-wrap items-center justify-between gap-2 rounded-sm border border-error/30 bg-error-container p-3 text-sm text-on-error-container"
        >
          <span>{sessionLoadError}</span>
          <Button
            variant="outlined"
            onClick={() => setCashReloadTick((value) => value + 1)}
          >
            Coba lagi
          </Button>
        </div>
      ) : null}

      {lookupError ? (
        <div
          role="alert"
          className="flex flex-wrap items-center justify-between gap-2 rounded-sm border border-error/30 bg-error-container p-3 text-sm text-on-error-container"
        >
          <span>{lookupError}</span>
          <Button
            variant="outlined"
            onClick={() => setLookupReloadTick((value) => value + 1)}
          >
            Coba lagi
          </Button>
        </div>
      ) : null}

      {hasBelowCost ? (
        <p
          role="status"
          className="rounded-sm border border-warning/40 bg-warning-container p-3 text-sm font-medium text-on-warning-container"
        >
          Harga di bawah modal. Perlu persetujuan Pemilik/Admin.
        </p>
      ) : null}

      {receivableBanner ? (
        receivableBanner.kind === "info" ? (
          <div
            role="status"
            className="flex flex-wrap items-center justify-between gap-2 rounded-sm border border-warning/40 bg-warning-container p-3 text-sm text-on-warning-container"
          >
            <span>{receivableBanner.text}</span>
            {receivableBanner.customerId ? (
              <Link
                to={`/piutang/${receivableBanner.customerId}`}
                className="inline-flex min-h-11 items-center font-semibold underline"
              >
                Lihat piutang
              </Link>
            ) : null}
          </div>
        ) : (
          <div
            role="alert"
            className="flex flex-wrap items-center justify-between gap-2 rounded-sm border border-warning/40 bg-warning-container p-3 text-sm text-on-warning-container"
          >
            <span>{receivableBanner.text}</span>
            <Button
              variant="outlined"
              onClick={() => setReceivableReloadTick((value) => value + 1)}
            >
              Coba lagi
            </Button>
          </div>
        )
      ) : null}

      {effectivePreview?.needsCashSession ? (
        <div
          role="alert"
          className="flex flex-wrap items-center justify-between gap-2 rounded-sm border border-warning/40 bg-warning-container p-3 text-sm text-on-warning-container"
        >
          <span>Buka kas terlebih dahulu.</span>
          <Link
            to="/kas"
            className="inline-flex min-h-11 items-center font-semibold underline"
          >
            Buka Kas
          </Link>
        </div>
      ) : null}

      <div className="grid gap-6 sm:grid-cols-12">
        <section className="flex min-w-0 flex-col gap-4 sm:col-span-7">
          <Card className="flex min-w-0 flex-col gap-4 p-4 sm:p-5">
            <div className="relative">
              <Search
                aria-hidden="true"
                size={18}
                className="pointer-events-none absolute left-3 top-[2.35rem] text-on-surface-variant"
              />
              <TextField
                label="Cari produk (nama atau SKU)"
                placeholder="Contoh: beras atau BRG-001"
                value={productSearch}
                onChange={(event) => setProductSearch(event.target.value)}
                className="[&_input]:pl-10"
                disabled={locked}
              />
            </div>
            <div
              role="group"
              aria-label="Filter stok"
              className="flex flex-wrap items-center gap-2"
            >
              <Button
                variant={productFilter === "ALL" ? "primary" : "outlined"}
                aria-pressed={productFilter === "ALL"}
                onClick={() => setProductFilter("ALL")}
                disabled={locked}
              >
                Semua
              </Button>
              <Button
                variant={productFilter === "LOW" ? "primary" : "outlined"}
                aria-pressed={productFilter === "LOW"}
                onClick={() => setProductFilter("LOW")}
                disabled={locked}
              >
                Stok menipis
              </Button>
              <Button
                variant={productFilter === "OUT" ? "primary" : "outlined"}
                aria-pressed={productFilter === "OUT"}
                onClick={() => setProductFilter("OUT")}
                disabled={locked}
              >
                Habis
              </Button>
            </div>

            {productsLoading ? (
              <p
                role="status"
                className="rounded-sm bg-surface-container-low p-3 text-sm text-on-surface-variant"
              >
                Memuat produk…
              </p>
            ) : null}

            {productsError ? (
              <div
                role="alert"
                className="flex flex-wrap items-center justify-between gap-2 rounded-sm border border-error/30 bg-error-container p-3 text-sm text-on-error-container"
              >
                <span>{productsError}</span>
                <Button
                  variant="outlined"
                  onClick={() => setStockReloadTick((value) => value + 1)}
                >
                  Coba lagi
                </Button>
              </div>
            ) : null}

            {addNotice ? (
              <p
                role="status"
                className="rounded-sm bg-surface-container-low p-3 text-sm text-on-surface-variant"
              >
                {addNotice}
              </p>
            ) : null}
            {unitNotice ? (
              <p
                role="status"
                className="rounded-sm bg-surface-container-low p-3 text-sm text-on-surface-variant"
              >
                {unitNotice}
              </p>
            ) : null}

            {!productsLoading && !productsError && products.length === 0 ? (
              <EmptyState
                title="Tidak ada produk yang cocok."
                description="Coba ganti kata kunci atau filter stok."
              />
            ) : null}

            {products.length > 0 ? (
              <ul role="list" className="divide-y divide-outline-variant">
                {products.map((item) => {
                  const isEmpty = !isPositiveInteger(item.storeQty);
                  const isLow = !isEmpty && item.isLow;
                  const pending = addPending === item.productId;
                  return (
                    <li key={item.productId}>
                      <button
                        type="button"
                        disabled={isEmpty || locked || addPending !== null}
                        onClick={() => void handleAddProduct(item)}
                        aria-label={`Tambah ${item.name}`}
                        className={`flex min-h-[96px] w-full items-center justify-between gap-4 rounded-md border border-outline-variant bg-surface-container-lowest p-3 text-left transition-colors ${
                          isEmpty
                            ? "cursor-not-allowed opacity-60"
                            : "cursor-pointer hover:bg-surface-container-low"
                        }`}
                      >
                        <div className="min-w-0 flex-1">
                          <div className="flex flex-wrap items-center gap-2">
                            <h3 className="truncate font-semibold text-on-surface">
                              {item.name}
                            </h3>
                            {isEmpty ? (
                              <span className="inline-flex items-center rounded-full bg-error-container px-2 py-0.5 text-[11px] font-semibold text-on-error-container">
                                Habis di Toko
                              </span>
                            ) : isLow ? (
                              <span className="inline-flex items-center rounded-full bg-warning-container px-2 py-0.5 text-[11px] font-semibold text-on-warning-container">
                                Stok menipis
                              </span>
                            ) : null}
                          </div>
                          <p className="text-sm tabular-nums text-on-surface-variant">
                            Toko: {formatQuantity(item.storeQty)}{" "}
                            {item.baseUnitCode}
                          </p>
                          <p className="font-mono text-xs text-on-surface-variant">
                            {item.sku}
                          </p>
                        </div>
                        <span className="text-xs font-semibold text-primary">
                          {pending ? "Menambahkan…" : "Tambah"}
                        </span>
                      </button>
                    </li>
                  );
                })}
              </ul>
            ) : null}
          </Card>
        </section>

        <section className="flex min-w-0 flex-col gap-4 sm:col-span-5">
          <Card className="flex min-w-0 flex-col gap-4 p-4 sm:p-5">
            <div className="flex flex-col gap-1">
              <SelectField
                label="Pelanggan"
                value={selectedCustomer ?? ""}
                onChange={(event) =>
                  handleCustomerChange(event.currentTarget.value)
                }
                disabled={locked || customersLoading}
                helperText={
                  customersLoading
                    ? "Memuat pelanggan…"
                    : "Pilih Umum untuk pembeli tanpa akun."
                }
              >
                <option value="">Umum</option>
                {customers.map((customer) => (
                  <option key={customer.id} value={customer.id}>
                    {customer.name}
                  </option>
                ))}
              </SelectField>
              {customersError ? (
                <div
                  role="alert"
                  className="flex flex-wrap items-center justify-between gap-2 rounded-sm border border-error/30 bg-error-container p-3 text-sm text-on-error-container"
                >
                  <span>{customersError}</span>
                  <Button
                    variant="outlined"
                    onClick={() =>
                      setCustomersReloadTick((value) => value + 1)
                    }
                  >
                    Coba lagi
                  </Button>
                </div>
              ) : null}
            </div>

            <div className="flex items-center justify-between gap-2">
              <h2 className="font-semibold text-on-surface">Keranjang</h2>
              {previewLoading ? (
                <span
                  role="status"
                  className="text-xs font-medium text-on-surface-variant"
                >
                  Menghitung…
                </span>
              ) : null}
            </div>

            {lines.length === 0 ? (
              <EmptyState
                title="Keranjang masih kosong."
                description="Ketuk produk untuk menambah ke keranjang."
              />
            ) : (
              <ul role="list" className="divide-y divide-outline-variant">
                {lines.map((line) => {
                  const previewLine = previewLineByProduct.get(line.productId);
                  const mergedIssues = [
                    ...(previewLine?.issues ?? []),
                    ...submitIssues
                      .filter((issue) => issue.productId === line.productId)
                      .map(({ code, message }) => ({ code, message })),
                  ].filter(
                    (issue, index, all) =>
                      index ===
                      all.findIndex(
                        (other) =>
                          other.code === issue.code &&
                          other.message === issue.message,
                      ),
                  );
                  const quantityInvalid =
                    quantityToApi(line.quantity) === null;
                  return (
                    <li key={line.key} className="space-y-2 py-3">
                      <div className="flex items-start justify-between gap-3">
                        <div className="min-w-0 flex-1">
                          <p className="truncate font-semibold text-on-surface">
                            {line.productName}
                          </p>
                          <p className="text-xs text-on-surface-variant">
                            {line.sku}
                          </p>
                          <div className="mt-1 flex flex-wrap items-center gap-2">
                            <span className="inline-flex items-center rounded-full bg-surface-container-high px-2 py-0.5 text-[11px] font-semibold text-on-surface-variant">
                              {sourceLabel(previewLine?.priceSource ?? null)}
                            </span>
                            {previewLine?.belowCost === true ? (
                              <span className="inline-flex items-center rounded-full bg-warning-container px-2 py-0.5 text-[11px] font-semibold text-on-warning-container">
                                Di bawah modal
                              </span>
                            ) : null}
                          </div>
                        </div>
                        <Button
                          variant="danger"
                          onClick={() => removeLine(line.key)}
                          disabled={locked}
                          aria-label={`Hapus ${line.productName}`}
                        >
                          Hapus
                        </Button>
                      </div>

                      <div className="grid grid-cols-1 gap-2 sm:grid-cols-2">
                        <SelectField
                          label={`Satuan ${line.productName}`}
                          value={line.unitId}
                          onChange={(event) =>
                            changeLineUnit(
                              line.key,
                              event.currentTarget.value,
                            )
                          }
                          disabled={locked || line.unitOptions.length <= 1}
                        >
                          {line.unitOptions.map((option) => (
                            <option key={option.id} value={option.id}>
                              {option.code}
                              {option.name ? ` (${option.name})` : ""}
                            </option>
                          ))}
                        </SelectField>
                        <TextField
                          label={`Kuantitas ${line.unitCode || "satuan"}`}
                          value={line.quantity}
                          inputMode="decimal"
                          onChange={(event) =>
                            updateLine(line.key, {
                              quantity: event.target.value,
                            })
                          }
                          disabled={locked}
                          error={
                            quantityInvalid
                              ? "Kuantitas harus lebih dari 0 dan maksimal tiga angka desimal."
                              : undefined
                          }
                        />
                      </div>

                      <div className="flex flex-wrap items-center justify-between gap-2 text-sm">
                        <div className="tabular-nums text-on-surface">
                          <p className="font-semibold">
                            {previewLine?.unitPrice
                              ? `${formatRupiah(previewLine.unitPrice)} / ${line.unitCode}`
                              : "Harga —"}
                          </p>
                          <p className="text-on-surface-variant">
                            Subtotal:{" "}
                            {previewLine?.lineSubtotal
                              ? formatRupiah(previewLine.lineSubtotal)
                              : "—"}
                          </p>
                          {previewLine &&
                          isPositiveInteger(previewLine.discountAmount) ? (
                            <p className="text-on-surface-variant">
                              Diskon: -
                              {formatRupiah(previewLine.discountAmount)}
                            </p>
                          ) : null}
                        </div>
                        <div className="flex flex-col items-end gap-1">
                          <label className="inline-flex min-h-11 cursor-pointer items-center gap-2 text-sm text-on-surface">
                            <input
                              type="checkbox"
                              checked={line.useWholesale}
                              onChange={(event) =>
                                updateLine(line.key, {
                                  useWholesale: event.target.checked,
                                })
                              }
                              disabled={locked}
                              className="size-4"
                            />
                            <span>Pakai harga grosir</span>
                          </label>
                          {previewLine?.priceSource === "NORMAL" ? (
                            <Button
                              variant="outlined"
                              onClick={() =>
                                updateLine(line.key, {
                                  discountOpen: !line.discountOpen,
                                })
                              }
                              disabled={locked}
                            >
                              Beri Diskon
                            </Button>
                          ) : null}
                        </div>
                      </div>

                      {line.discountOpen &&
                      (previewLine === undefined ||
                        previewLine.priceSource === "NORMAL") ? (
                        <TextField
                          label={`Diskon (Rp) ${line.productName}`}
                          value={line.discountAmount}
                          inputMode="numeric"
                          onChange={(event) =>
                            updateLine(line.key, {
                              discountAmount: moneyInput(
                                event.target.value,
                              ),
                            })
                          }
                          disabled={locked}
                          helperText="Diskon nominal Rupiah untuk harga normal."
                        />
                      ) : null}

                      {mergedIssues.length > 0 ? (
                        <ul
                          role="alert"
                          className="space-y-1 rounded-sm border border-error/30 bg-error-container p-2 text-sm text-on-error-container"
                        >
                          {mergedIssues.map((issue) => (
                            <li key={`${issue.code}-${issue.message}`}>
                              <span>{issue.message}</span>
                              {issue.code === "STK02" ? (
                                <Link
                                  to={STORE_REQUEST_PATH}
                                  className="ml-2 inline-flex min-h-11 items-center font-semibold underline"
                                >
                                  Ajukan Permintaan Stok
                                </Link>
                              ) : null}
                            </li>
                          ))}
                        </ul>
                      ) : null}
                    </li>
                  );
                })}
              </ul>
            )}

            {previewError ? (
              <div
                role="alert"
                className="flex flex-wrap items-center justify-between gap-2 rounded-sm border border-error/30 bg-error-container p-3 text-sm text-on-error-container"
              >
                <span>{previewError}</span>
                <Button
                  variant="outlined"
                  onClick={() => setPreviewReloadTick((value) => value + 1)}
                >
                  Coba lagi
                </Button>
              </div>
            ) : null}
          </Card>

          <Card className="flex min-w-0 flex-col gap-4 p-4 sm:p-5">
            <fieldset className="flex flex-col gap-2">
              <legend className="text-sm font-semibold text-on-surface">
                Metode Pembayaran
              </legend>
              <div className="flex flex-wrap gap-2">
                {PAYMENT_MODES.map((entry) => {
                  const disabled =
                    locked ||
                    (entry.value === "CREDIT" && !selectedCustomer);
                  return (
                    <label
                      key={entry.value}
                      className={`inline-flex min-h-11 cursor-pointer items-center gap-2 rounded-sm border px-3 text-sm font-medium ${
                        mode === entry.value
                          ? "border-primary bg-secondary-container text-on-secondary-container"
                          : "border-outline-variant bg-surface-container-lowest text-on-surface"
                      } ${disabled ? "cursor-not-allowed opacity-60" : ""}`}
                    >
                      <input
                        type="radio"
                        name="payment-mode"
                        value={entry.value}
                        checked={mode === entry.value}
                        onChange={() => setMode(entry.value)}
                        disabled={disabled}
                      />
                      <span>{entry.label}</span>
                    </label>
                  );
                })}
              </div>
              {!selectedCustomer ? (
                <p className="text-sm text-on-surface-variant">
                  Pilih pelanggan terdaftar untuk menjual kredit.
                </p>
              ) : null}
            </fieldset>

            <div className="grid gap-2 sm:grid-cols-2">
              {(mode === "CASH" || mode === "MIXED" || mode === "CREDIT") && (
                <TextField
                  label={
                    mode === "CREDIT"
                      ? "Uang muka (Tunai)"
                      : "Uang diterima (Tunai)"
                  }
                  value={paymentInputs.cashReceived}
                  inputMode="numeric"
                  onChange={(event) =>
                    setPaymentInputs((current) => ({
                      ...current,
                      cashReceived: moneyInput(event.target.value),
                    }))
                  }
                  disabled={locked}
                />
              )}
              {(mode === "QRIS" || mode === "MIXED") && (
                <TextField
                  label="QRIS"
                  value={paymentInputs.qris}
                  inputMode="numeric"
                  onChange={(event) =>
                    setPaymentInputs((current) => ({
                      ...current,
                      qris: moneyInput(event.target.value),
                    }))
                  }
                  disabled={locked}
                />
              )}
              {(mode === "TRANSFER" || mode === "MIXED") && (
                <TextField
                  label="Transfer"
                  value={paymentInputs.transfer}
                  inputMode="numeric"
                  onChange={(event) =>
                    setPaymentInputs((current) => ({
                      ...current,
                      transfer: moneyInput(event.target.value),
                    }))
                  }
                  disabled={locked}
                />
              )}
              {(mode === "CREDIT" ||
                (mode === "MIXED" && selectedCustomer !== null)) && (
                <TextField
                  label="Kredit"
                  value={paymentInputs.credit}
                  inputMode="numeric"
                  onChange={(event) =>
                    setPaymentInputs((current) => ({
                      ...current,
                      credit: moneyInput(event.target.value),
                    }))
                  }
                  disabled={locked || !selectedCustomer}
                  helperText="Kredit dicatat sebagai piutang pelanggan terdaftar."
                />
              )}
            </div>

            {displayPreview && payment ? (
              <div
                aria-label="Ringkasan pembayaran"
                className="space-y-2 rounded-sm border border-outline-variant bg-surface-container-low p-3 text-sm"
              >
                <dl className="space-y-1">
                  <div className="flex justify-between gap-2">
                    <dt className="text-on-surface-variant">Subtotal</dt>
                    <dd className="tabular-nums text-on-surface">
                      {formatRupiah(displayPreview.subtotal)}
                    </dd>
                  </div>
                  <div className="flex justify-between gap-2">
                    <dt className="text-on-surface-variant">Diskon</dt>
                    <dd className="tabular-nums text-on-surface">
                      -{formatRupiah(displayPreview.discountTotal)}
                    </dd>
                  </div>
                  <div className="flex justify-between gap-2">
                    <dt className="text-on-surface-variant">
                      Total sebelum pembulatan
                    </dt>
                    <dd className="tabular-nums text-on-surface">
                      {formatRupiah(displayPreview.totalExact)}
                    </dd>
                  </div>
                  <div className="flex justify-between gap-2">
                    <dt className="text-on-surface-variant">
                      Pembulatan (kelipatan Rp500)
                    </dt>
                    <dd className="tabular-nums text-on-surface">
                      {formatSignedRupiah(payment.rounding)}
                    </dd>
                  </div>
                  <div className="flex justify-between gap-2 font-semibold">
                    <dt className="text-on-surface">Total akhir</dt>
                    <dd className="tabular-nums text-on-surface">
                      {formatRupiah(payment.totalFinal)}
                    </dd>
                  </div>
                  <div className="flex justify-between gap-2">
                    <dt className="text-on-surface-variant">
                      Bagian tunai ditagihkan
                    </dt>
                    <dd className="tabular-nums text-on-surface">
                      {formatRupiah(payment.cashDue)}
                    </dd>
                  </div>
                  <div className="flex justify-between gap-2">
                    <dt className="text-on-surface-variant">
                      Uang diterima (Tunai)
                    </dt>
                    <dd className="tabular-nums text-on-surface">
                      {formatRupiah(payment.cashReceived)}
                    </dd>
                  </div>
                  {payment.paymentValid !== false ? (
                    <div className="flex justify-between gap-2">
                      <dt className="text-on-surface-variant">Kembalian</dt>
                      <dd className="tabular-nums text-on-surface">
                        {formatRupiah(payment.change)}
                      </dd>
                    </div>
                  ) : null}
                  {isPositiveInteger(payment.qris) ? (
                    <div className="flex justify-between gap-2">
                      <dt className="text-on-surface-variant">QRIS</dt>
                      <dd className="tabular-nums text-on-surface">
                        {formatRupiah(payment.qris)}
                      </dd>
                    </div>
                  ) : null}
                  {isPositiveInteger(payment.transfer) ? (
                    <div className="flex justify-between gap-2">
                      <dt className="text-on-surface-variant">Transfer</dt>
                      <dd className="tabular-nums text-on-surface">
                        {formatRupiah(payment.transfer)}
                      </dd>
                    </div>
                  ) : null}
                  {payment.credit && isPositiveInteger(payment.credit) ? (
                    <div className="flex justify-between gap-2">
                      <dt className="text-on-surface-variant">Piutang</dt>
                      <dd className="tabular-nums text-on-surface">
                        {formatRupiah(payment.credit)}
                      </dd>
                    </div>
                  ) : null}
                </dl>
                {payment.paymentIssue ? (
                  <p
                    role="alert"
                    className="rounded-sm border border-error/30 bg-error-container p-2 text-sm text-on-error-container"
                  >
                    {payment.paymentIssue.message}
                  </p>
                ) : null}
              </div>
            ) : (
              <p className="text-sm text-on-surface-variant">
                Ringkasan pembayaran muncul setelah pratinjau dihitung.
              </p>
            )}

            {submitError ? (
              <div
                role="alert"
                className="space-y-2 rounded-sm border border-error/30 bg-error-container p-3 text-sm text-on-error-container"
              >
                <p>{submitError}</p>
                {submitRetryable ? (
                  <Button
                    variant="outlined"
                    onClick={retrySubmit}
                    disabled={submitting || !canPay}
                  >
                    Coba lagi
                  </Button>
                ) : null}
                {submitErrorCode === "CSH03" ? (
                  <Link
                    to="/kas"
                    className="inline-flex min-h-11 items-center font-semibold underline"
                  >
                    Buka Kas
                  </Link>
                ) : null}
              </div>
            ) : null}

            <Button
              className="w-full"
              onClick={openConfirm}
              disabled={
                !canPay ||
                submitting ||
                approvalOpen ||
                previewLoading ||
                previewState === null
              }
            >
              {submitting
                ? "Menyimpan…"
                : canPay
                  ? "Simpan Transaksi"
                  : "Simpan Transaksi (Perbaiki keranjang/pembayaran)"}
            </Button>
          </Card>
        </section>
      </div>

      <Modal
        open={confirmOpen}
        onClose={() => {
          if (!submitting) setConfirmOpen(false);
        }}
        title="Konfirmasi Transaksi"
        description="Periksa kembali rincian transaksi sebelum disimpan."
      >
        <div className="space-y-4">
          <div>
            <h3 className="text-sm font-semibold text-on-surface">Item</h3>
            <ul className="mt-1 space-y-1 text-sm">
              {lines.map((line) => {
                const previewLine = previewLineByProduct.get(line.productId);
                const quantity =
                  quantityToApi(line.quantity) ?? line.quantity;
                return (
                  <li
                    key={line.key}
                    className="flex justify-between gap-2"
                  >
                    <span className="min-w-0">
                      {line.productName} × {quantity} {line.unitCode}
                    </span>
                    <span className="tabular-nums">
                      {previewLine?.lineNet
                        ? formatRupiah(previewLine.lineNet)
                        : "—"}
                    </span>
                  </li>
                );
              })}
            </ul>
          </div>
          {confirmPayment ? (
            <dl className="space-y-1 rounded-sm bg-surface-container-low p-3 text-sm">
              <div className="flex justify-between gap-2">
                <dt className="text-on-surface-variant">Total akhir</dt>
                <dd className="font-semibold tabular-nums">
                  {formatRupiah(confirmPayment.totalFinal)}
                </dd>
              </div>
              <div className="flex justify-between gap-2">
                <dt className="text-on-surface-variant">Metode</dt>
                <dd>
                  {PAYMENT_MODES.find((entry) => entry.value === mode)
                    ?.label ?? mode}
                </dd>
              </div>
              {confirmPayment.credit &&
              isPositiveInteger(confirmPayment.credit) ? (
                <div className="flex justify-between gap-2">
                  <dt className="text-on-surface-variant">Piutang</dt>
                  <dd className="tabular-nums">
                    {formatRupiah(confirmPayment.credit)}
                  </dd>
                </div>
              ) : null}
              {confirmPayment.paymentValid !== false ? (
                <div className="flex justify-between gap-2">
                  <dt className="text-on-surface-variant">Kembalian</dt>
                  <dd className="tabular-nums">
                    {formatRupiah(confirmPayment.change)}
                  </dd>
                </div>
              ) : null}
            </dl>
          ) : null}
          <div className="flex flex-col-reverse gap-2 sm:flex-row sm:justify-end">
            <Button
              variant="outlined"
              onClick={() => setConfirmOpen(false)}
              disabled={submitting}
            >
              Batal
            </Button>
            <Button
              onClick={handleConfirmCheckout}
              disabled={submitting || !canPay}
            >
              {submitting ? "Menyimpan…" : "Konfirmasi & Simpan"}
            </Button>
          </div>
        </div>
      </Modal>

      <ApprovalModal
        open={approvalOpen}
        action={(pendingApproval?.action ?? "DISCOUNT") as ApprovalAction}
        subject={pendingApproval?.subject ?? {}}
        amount={pendingApproval?.amount ?? "0"}
        title={
          pendingApproval?.action === "BELOW_COST_SALE"
            ? "Persetujuan Harga di Bawah Modal"
            : "Persetujuan Diskon"
        }
        description="Minta Pemilik atau Admin memasukkan PIN 6 digit untuk menyetujui transaksi ini."
        summary={
          pendingApproval
            ? pendingApproval.action === "DISCOUNT"
              ? `Diskon ${formatRupiah(pendingApproval.amount)}`
              : `Harga di bawah modal ${formatRupiah(pendingApproval.amount)}`
            : undefined
        }
        onApproved={handleApproved}
        onCancel={handleApprovalCancel}
      />
    </section>
  );
}
