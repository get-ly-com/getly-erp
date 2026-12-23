// The Property pages, shared by the menu, search and the row of links on each page
export const SECTIONS: { name: string; path: string; needs?: string }[] = [
  { name: 'Overview', path: '/dashboard/property' },
  { name: 'Listings', path: '/dashboard/property/listings' },
  { name: 'Buyers', path: '/dashboard/property/buyers' },
  { name: 'Viewings', path: '/dashboard/property/viewings' },
  { name: 'Offers and deals', path: '/dashboard/property/deals' },
  { name: 'Private collections', path: '/dashboard/property/collections' },
  { name: 'Owners and rent', path: '/dashboard/property/owners', needs: 'accounting' },
  { name: 'Website', path: '/dashboard/property/website' },
];
