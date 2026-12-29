import type { ReactNode } from "react";
import { ProductLogo } from "./ProductLogo";

/** A screen of one card under the logo: sign-in, loading and the dead ends. */
export function BrandPage({ children }: { readonly children: ReactNode }) {
  return (
    <main className="page brand-page">
      <ProductLogo />
      {children}
    </main>
  );
}
