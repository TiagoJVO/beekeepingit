import { BrandPage } from "./BrandPage";

interface LoadingProps {
  message: string;
}

export function Loading({ message }: LoadingProps) {
  return (
    <BrandPage>
      <div className="card" role="status" aria-live="polite">
        <p>{message}</p>
      </div>
    </BrandPage>
  );
}
