import { Libre_Caslon_Display } from 'next/font/google';

// Caslon for property names and prices on the public site and printed brochure. Self-hosted by Next.
const displayFont = Libre_Caslon_Display({
  subsets: ['latin', 'latin-ext'],
  weight: '400',
  display: 'swap',
  variable: '--font-display',
});
export default displayFont;
