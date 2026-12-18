import type { GetServerSideProps } from 'next';

// Login rules (8650) were folded into the Access page, which already checks network addresses,
// office hours and countries on every request, not only at sign-in. Old links land there.
export const getServerSideProps: GetServerSideProps = async () => ({
  redirect: { destination: '/dashboard/access', permanent: false },
});

export default function LoginRulesMoved() {
  return null;
}
