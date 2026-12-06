import { Card } from "../components/ui/Card";
import { StatusBadge } from "../components/ui/StatusBadge";

interface ComingSoonPageProps {
  title: string;
  description: string;
}

export function ComingSoonPage({
  title,
  description,
}: ComingSoonPageProps) {
  return (
    <Card className="mx-auto max-w-3xl">
      <h1 className="text-2xl font-semibold text-on-surface">{title}</h1>
      <p className="mt-3 text-sm leading-6 text-on-surface-variant">
        {description}
      </p>
      <StatusBadge kind="neutral" className="mt-6">
        Segera hadir
      </StatusBadge>
    </Card>
  );
}
