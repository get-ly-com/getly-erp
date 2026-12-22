// The lines of a saved quote or proforma. Old test data can hold something that isn't a list, which must not crash the page.
export const documentLines = (lines: unknown): any[] => (Array.isArray(lines) ? lines : []);
