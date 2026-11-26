import Storefront from '@/components/Storefront';
import { storefrontProps } from '@/lib/shopServer';

// Public web shop: everything on sale, with search and collections. The page itself lives in components/Storefront,
// shared with the product (/shop/<shop>/p/<product>) and collection (/shop/<shop>/c/<collection>) pages.
// Rendered on the server so search engines and link previews see the shop's name and description.
export const getServerSideProps = storefrontProps('shop');

export default Storefront;
