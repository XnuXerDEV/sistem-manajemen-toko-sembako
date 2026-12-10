import { useNavigate } from "react-router-dom";
import { Button } from "../components/ui/Button";
import { Card } from "../components/ui/Card";

export function NotFoundPage() {
  const navigate = useNavigate();
  return (
    <Card className="mx-auto max-w-2xl">
      <p className="mb-2 text-sm font-semibold text-primary">404</p>
      <h1 className="text-2xl font-semibold text-on-surface">
        Halaman tidak ditemukan.
      </h1>
      <p className="mt-3 text-sm leading-6 text-on-surface-variant">
        Alamat yang Anda buka tidak tersedia pada aplikasi ini.
      </p>
      <Button variant="tonal" className="mt-6" onClick={() => navigate("/")}>
        Kembali ke beranda
      </Button>
    </Card>
  );
}
