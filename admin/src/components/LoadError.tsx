import { useTranslation } from "react-i18next";

interface LoadErrorProps {
  readonly message: string;
  readonly onRetry: () => void;
}

/** A section that could not load: what happened, and a way to try again (#1077). */
export function LoadError({ message, onRetry }: LoadErrorProps) {
  const { t } = useTranslation();
  return (
    <div className="stack" role="alert">
      <p>{message}</p>
      <button type="button" className="btn btn-secondary" onClick={onRetry}>
        {t("error.retry")}
      </button>
    </div>
  );
}
