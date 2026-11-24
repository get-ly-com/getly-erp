import Storefront from '@/components/Storefront';
import { storefrontProps } from '@/lib/shopServer';

// Public product page: /shop/<shop>/p/<product web address or id>. The server sends the title, description,
// photo, price and stock for search engines and link previews. A product not on the shop is a 404.
export const getServerSideProps = storefrontProps('product');

export default Storefront;
