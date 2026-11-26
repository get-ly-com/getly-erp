// Manufacturing Grid Godmode Dashboard
// Global production network, autonomous routing, capital-free manufacturing

import { ReactNode } from 'react';

export const metadata = {
  title: 'Manufacturing Grid - Global Production Network',
  description: 'Autonomous order routing, pricing optimization, working capital financing for makers',
};

export default function ManufacturingLayout({ children }: { children: ReactNode }) {
  return (
    <div className="w-full h-full">
      {children}
    </div>
  );
}
