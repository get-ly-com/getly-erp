import Storefront from '@/components/Storefront';
import { storefrontProps } from '@/lib/shopServer';

// Public collection page: /shop/<shop>/c/<collection>. Collections are set up in Shop > Collections.
export const getServerSideProps = storefrontProps('collection');

export default Storefront;
