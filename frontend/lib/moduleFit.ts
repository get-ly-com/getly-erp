// Industry areas (Property) stay out of the way of companies in another industry. A company with no industry sees everything.
export const fitsIndustry = (product: { packs?: string[] }, state: { pack: string | null } | null): boolean =>
  !product.packs || !state?.pack || product.packs.includes(state.pack);
