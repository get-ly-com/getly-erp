import { useRouter } from 'next/router';
import { tabFrom } from '@/lib/platformAdmin';

// The open tab lives in the address (?tab=costs), so links can open it and a refresh keeps it
export default function useTab<T extends string>(keys: readonly T[]): [T, (key: T) => void] {
  const router = useRouter();
  return [
    tabFrom<T>(router.query.tab, keys),
    (key) => { router.replace({ pathname: router.pathname, query: { tab: key } }, undefined, { shallow: true }); }
  ];
}
