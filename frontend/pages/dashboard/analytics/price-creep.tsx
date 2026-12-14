import { useEffect } from 'react';
import { useRouter } from 'next/router';

// Supplier price creep now lives in Inventory → Price rises (folded into wave 4's screen, migration 5401).
// This page only forwards old links there.
export default function PriceCreepMoved() {
  const router = useRouter();
  useEffect(() => { router.replace('/dashboard/inventory/price-rises'); }, [router]);
  return <p className="muted">Supplier price rises have moved to Inventory → Price rises…</p>;
}
