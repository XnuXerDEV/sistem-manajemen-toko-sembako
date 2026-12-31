import { useEffect, useState } from "react";
import { Link, useNavigate, useParams } from "react-router-dom";
import { ArrowLeft, FileText } from "lucide-react";
import { useAuth } from "../auth/useAuth";
import { AccessDenied } from "../components/ui/AccessDenied";
import { Card } from "../components/ui/Card";
import { EmptyState } from "../components/ui/EmptyState";
import { ErrorState } from "../components/ui/ErrorState";
import { Skeleton } from "../components/ui/Skeleton";
import { StatusBadge } from "../components/ui/StatusBadge";
import {
  LedgerServiceError,
  journalGet,
  type JournalDetail,
} from "../services/ledgerService";
import { isoToDisplayDate } from "../utils/dates";
import { formatDateTimeWIB, formatRupiah } from "../utils/formatters";
import { errorMessage } from "./saleReturnShared";
import { sourceTypeLabel } from "./ledgerShared";

/**
 * Detail satu jurnal (read-only) untuk OWNER dan ADMIN. Kasir ditolak di UI
 * tanpa memanggil layanan; server juga menolak AUTH2.
 */
export function JournalDetailPage() {
  const { entryId = "" } = useParams();
  const { user } = useAuth();
  const navigate = useNavigate();
  const canRead = user?.role === "OWNER" || user?.role === "ADMIN";

  const [detail, setDetail] = useState<JournalDetail | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [errorCode, setErrorCode] = useState<string | null>(null);
  const [reload, setReload] = useState(0);

  useEffect(() => {
    let active = true;
    if (!canRead) {
      setLoading(false);
      return;
    }
    setLoading(true);
    setError(null);
    setErrorCode(null);
    void journalGet(entryId)
      .then((result) => {
        if (active) setDetail(result);
      })
      .catch((cause: unknown) => {
        if (!active) return;
        setDetail(null);
        setError(errorMessage(cause, "Gagal memuat detail jurnal."));
        setErrorCode(
          cause instanceof LedgerServiceError ? (cause.code ?? null) : null,
        );
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [entryId, reload, canRead]);

  if (!canRead) {
    return (
      <AccessDenied description="Hanya Owner atau Admin yang dapat melihat data keuangan." />
    );
  }

  if (loading) {
    return (
      <section
        className="mx-auto max-w-5xl space-y-3"
        role="status"
        aria-label="Memuat detail jurnal"
      >
        <Skeleton className="h-10 w-64" />
        <Skeleton className="h-32 w-full" />
        <Skeleton className="h-48 w-full" />
      </section>
    );
  }

  if (error) {
    if (errorCode === "AUTH2") {
      return (
        <AccessDenied
          description={error}
          onBack={() => navigate("/keuangan?tab=jurnal")}
        />
      );
    }
    return (
      <section className="mx-auto max-w-5xl space-y-4">
        <Link
          to="/keuangan?tab=jurnal"
          className="inline-flex min-h-11 items-center gap-2 text-sm font-semibold text-on-surface"
        >
          <ArrowLeft aria-hidden="true" size={17} />
          Kembali ke Jurnal
        </Link>
        <Card>
          <ErrorState
            description={error}
            onRetry={() => setReload((value) => value + 1)}
            retryLabel="Muat ulang"
          />
        </Card>
      </section>
    );
  }

  if (!detail) {
    return (
      <section className="mx-auto max-w-5xl">
        <Card>
          <EmptyState
            title="Jurnal tidak ditemukan"
            description="Data jurnal tidak tersedia."
          />
        </Card>
      </section>
    );
  }

  let balanced = false;
  try {
    balanced = BigInt(detail.totalDebit) === BigInt(detail.totalCredit);
  } catch {
    balanced = false;
  }

  const relatedLinks: Array<{
    key: string;
    badgeKind: "warning" | "neutral";
    badgeLabel: string;
    to: string;
    text: string;
  }> = [];
  if (detail.isReversal) {
    const targetId = detail.reversesEntryId;
    relatedLinks.push({
      key: "reversal",
      badgeKind: "warning",
      badgeLabel: "Pembalik",
      to: targetId ? `/keuangan/jurnal/${targetId}` : "#",
      text: `Membalik jurnal ${
        detail.reversesJournalNumber ?? targetId ?? "-"
      }`,
    });
  }
  if (detail.isReversed) {
    const targetId = detail.reversalEntryId;
    relatedLinks.push({
      key: "reversed",
      badgeKind: "neutral",
      badgeLabel: "Dibalik",
      to: targetId ? `/keuangan/jurnal/${targetId}` : "#",
      text: `Dibalik oleh jurnal ${
        detail.reversalJournalNumber ?? targetId ?? "-"
      }`,
    });
  }

  return (
    <section
      className="mx-auto max-w-5xl space-y-5"
      aria-labelledby="journal-detail-title"
    >
      <div>
        <Link
          to="/keuangan?tab=jurnal"
          className="inline-flex min-h-11 items-center gap-2 text-sm font-semibold text-on-surface"
        >
          <ArrowLeft aria-hidden="true" size={17} />
          Kembali ke Jurnal
        </Link>
      </div>

      <div className="flex flex-wrap items-start justify-between gap-3">
        <div className="min-w-0">
          <div className="flex items-center gap-2">
            <FileText aria-hidden="true" className="text-primary" size={22} />
            <h1
              id="journal-detail-title"
              className="text-2xl font-semibold text-on-surface"
            >
              Detail Jurnal
            </h1>
          </div>
          <p className="mt-1 break-words font-mono text-sm font-semibold text-on-surface">
            {detail.journalNumber}
          </p>
        </div>
        {relatedLinks.length > 0 ? (
          <div className="flex flex-col items-start gap-1.5">
            {relatedLinks.map((item) => (
              <div
                key={item.key}
                className="flex flex-wrap items-center gap-2"
              >
                <StatusBadge kind={item.badgeKind}>
                  {item.badgeLabel}
                </StatusBadge>
                <Link
                  to={item.to}
                  className="text-xs font-semibold text-primary hover:underline"
                >
                  {item.text}
                </Link>
              </div>
            ))}
          </div>
        ) : null}
      </div>

      <Card className="grid gap-3 text-sm sm:grid-cols-2">
        <div className="min-w-0">
          <p className="text-xs text-on-surface-variant">
            Tanggal pembukuan
          </p>
          <p className="mt-1 tabular-nums text-on-surface">
            {isoToDisplayDate(detail.entryDate) || detail.entryDate}
          </p>
        </div>
        <div className="min-w-0">
          <p className="text-xs text-on-surface-variant">Waktu posting</p>
          <p className="mt-1 tabular-nums text-on-surface">
            {formatDateTimeWIB(detail.postedAt)}
          </p>
        </div>
        <div className="min-w-0">
          <p className="text-xs text-on-surface-variant">Sumber</p>
          <p className="mt-1 break-words text-on-surface">
            {sourceTypeLabel(detail.sourceType)}
          </p>
          {detail.sourceEvent ? (
            <p className="mt-0.5 break-words text-xs text-on-surface-variant">
              {detail.sourceEvent}
            </p>
          ) : null}
        </div>
        <div className="min-w-0">
          <p className="text-xs text-on-surface-variant">Jumlah baris</p>
          <p className="mt-1 tabular-nums text-on-surface">
            {detail.lineCount} baris
          </p>
        </div>
        <div className="min-w-0 sm:col-span-2">
          <p className="text-xs text-on-surface-variant">Deskripsi</p>
          <p className="mt-1 whitespace-pre-wrap break-words text-on-surface">
            {detail.description}
          </p>
        </div>
      </Card>

      <Card className="space-y-4">
        <div className="flex flex-wrap items-center justify-between gap-3">
          <h2 className="text-lg font-semibold text-on-surface">
            Rincian Baris Jurnal
          </h2>
          <StatusBadge kind={balanced ? "success" : "error"}>
            {balanced ? "Seimbang" : "Tidak seimbang"}
          </StatusBadge>
        </div>

        {detail.lines.length === 0 ? (
          <EmptyState
            title="Belum ada baris jurnal"
            description="Jurnal ini tidak memiliki baris rincian."
          />
        ) : (
          <>
            <div className="hidden rounded-md border border-outline-variant bg-surface-container-lowest lg:block">
              <table className="w-full table-fixed border-collapse text-left text-sm">
                <thead className="bg-surface-container-low text-xs text-on-surface-variant">
                  <tr>
                    <th
                      scope="col"
                      className="w-[8%] border-b border-r border-outline-variant px-3 py-2.5 font-medium"
                    >
                      No
                    </th>
                    <th
                      scope="col"
                      className="w-[34%] border-b border-r border-outline-variant px-3 py-2.5 font-medium"
                    >
                      Kode &amp; Nama Akun
                    </th>
                    <th
                      scope="col"
                      className="w-[24%] border-b border-r border-outline-variant px-3 py-2.5 font-medium"
                    >
                      Memo
                    </th>
                    <th
                      scope="col"
                      className="w-[17%] border-b border-r border-outline-variant px-3 py-2.5 text-right font-medium"
                    >
                      Debit
                    </th>
                    <th
                      scope="col"
                      className="w-[17%] border-b border-outline-variant px-3 py-2.5 text-right font-medium"
                    >
                      Kredit
                    </th>
                  </tr>
                </thead>
                <tbody className="[&>tr:last-child>td]:border-b-0">
                  {detail.lines.map((line) => (
                    <tr
                      key={line.lineId}
                      className="align-top hover:bg-surface-container-low"
                    >
                      <td className="border-b border-r border-outline-variant px-3 py-2.5 text-xs tabular-nums">
                        {line.lineNo}
                      </td>
                      <td className="border-b border-r border-outline-variant px-3 py-2.5">
                        <Link
                          to={`/keuangan?tab=buku-besar&akun=${encodeURIComponent(line.accountCode)}`}
                          className="font-mono text-xs font-semibold text-primary hover:underline"
                        >
                          {line.accountCode}
                        </Link>
                        <p className="mt-1 break-words text-xs text-on-surface-variant">
                          {line.accountName}
                        </p>
                      </td>
                      <td className="break-words border-b border-r border-outline-variant px-3 py-2.5 text-xs text-on-surface-variant">
                        {line.memo ?? "-"}
                      </td>
                      <td className="whitespace-nowrap border-b border-r border-outline-variant px-3 py-2.5 text-right text-xs tabular-nums">
                        {formatRupiah(line.debit)}
                      </td>
                      <td className="whitespace-nowrap border-b border-outline-variant px-3 py-2.5 text-right text-xs tabular-nums">
                        {formatRupiah(line.credit)}
                      </td>
                    </tr>
                  ))}
                  <tr className="bg-surface-container-low font-semibold">
                    <td
                      colSpan={3}
                      className="border-b border-r border-outline-variant px-3 py-2.5 text-sm"
                    >
                      Total
                    </td>
                    <td className="whitespace-nowrap border-b border-r border-outline-variant px-3 py-2.5 text-right text-xs tabular-nums">
                      {formatRupiah(detail.totalDebit)}
                    </td>
                    <td className="whitespace-nowrap border-b border-outline-variant px-3 py-2.5 text-right text-xs tabular-nums">
                      {formatRupiah(detail.totalCredit)}
                    </td>
                  </tr>
                </tbody>
              </table>
            </div>

            <div className="space-y-3 lg:hidden">
              {detail.lines.map((line) => (
                <div
                  key={line.lineId}
                  className="rounded-md border border-outline-variant p-3 text-sm"
                >
                  <div className="flex items-start justify-between gap-2">
                    <div className="min-w-0">
                      <Link
                        to={`/keuangan?tab=buku-besar&akun=${encodeURIComponent(line.accountCode)}`}
                        className="font-mono text-xs font-semibold text-primary hover:underline"
                      >
                        {line.accountCode}
                      </Link>
                      <p className="mt-1 break-words font-medium text-on-surface">
                        {line.accountName}
                      </p>
                      {line.memo ? (
                        <p className="mt-0.5 break-words text-xs text-on-surface-variant">
                          Memo: {line.memo}
                        </p>
                      ) : null}
                    </div>
                    <span className="shrink-0 text-xs tabular-nums text-on-surface-variant">
                      Baris {line.lineNo}
                    </span>
                  </div>
                  <dl className="mt-3 grid grid-cols-2 gap-3 border-t border-outline-variant pt-3">
                    <div className="min-w-0">
                      <dt className="text-xs text-on-surface-variant">Debit</dt>
                      <dd className="mt-1 break-words font-semibold tabular-nums text-on-surface">
                        {formatRupiah(line.debit)}
                      </dd>
                    </div>
                    <div className="min-w-0">
                      <dt className="text-xs text-on-surface-variant">
                        Kredit
                      </dt>
                      <dd className="mt-1 break-words font-semibold tabular-nums text-on-surface">
                        {formatRupiah(line.credit)}
                      </dd>
                    </div>
                  </dl>
                </div>
              ))}
              <div className="rounded-md border border-outline-variant bg-surface-container-low p-3 text-sm">
                <div className="flex justify-between gap-3">
                  <span className="text-on-surface-variant">Total debit</span>
                  <span className="font-semibold tabular-nums text-on-surface">
                    {formatRupiah(detail.totalDebit)}
                  </span>
                </div>
                <div className="mt-2 flex justify-between gap-3">
                  <span className="text-on-surface-variant">Total kredit</span>
                  <span className="font-semibold tabular-nums text-on-surface">
                    {formatRupiah(detail.totalCredit)}
                  </span>
                </div>
              </div>
            </div>
          </>
        )}
      </Card>
    </section>
  );
}
