import { Metadata } from 'next'

export const metadata: Metadata = {
  title: 'HCOS: Human Capital Operating System | Get-ly',
  description: '5-phase godmode learning engine: capabilities as currency, ROI-driven training, autonomous orchestration',
}

export default function HCOSLayout({
  children,
}: {
  children: React.ReactNode
}) {
  return (
    <div className="bg-gradient-to-br from-slate-900 via-purple-900 to-black min-h-screen">
      <div className="max-w-7xl mx-auto p-6">
        <div className="mb-8">
          <h1 className="text-5xl font-black mb-2 bg-gradient-to-r from-cyan-400 via-purple-400 to-pink-400 bg-clip-text text-transparent">
            Human Capital Operating System
          </h1>
          <p className="text-purple-300 text-lg">5-phase godmode: Organizational capability as a revenue driver</p>
        </div>

        <div className="grid grid-cols-5 gap-3 mb-8">
          <div className="bg-cyan-900/30 border border-cyan-500/50 rounded-lg p-3">
            <div className="text-xs font-bold text-cyan-300 uppercase">Phase 1</div>
            <div className="text-sm text-cyan-100">Capability Tokens</div>
          </div>
          <div className="bg-purple-900/30 border border-purple-500/50 rounded-lg p-3">
            <div className="text-xs font-bold text-purple-300 uppercase">Phase 2</div>
            <div className="text-sm text-purple-100">ROI Tracking</div>
          </div>
          <div className="bg-pink-900/30 border border-pink-500/50 rounded-lg p-3">
            <div className="text-xs font-bold text-pink-300 uppercase">Phase 3</div>
            <div className="text-sm text-pink-100">Benchmarking</div>
          </div>
          <div className="bg-green-900/30 border border-green-500/50 rounded-lg p-3">
            <div className="text-xs font-bold text-green-300 uppercase">Phase 4</div>
            <div className="text-sm text-green-100">God-Mode Plans</div>
          </div>
          <div className="bg-orange-900/30 border border-orange-500/50 rounded-lg p-3">
            <div className="text-xs font-bold text-orange-300 uppercase">Phase 5</div>
            <div className="text-sm text-orange-100">Instructor Network</div>
          </div>
        </div>

        {children}
      </div>
    </div>
  )
}
