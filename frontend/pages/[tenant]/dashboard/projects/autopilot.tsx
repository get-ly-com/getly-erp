// APE Autopilot Dashboard Page
// Route: /[tenant]/dashboard/projects/autopilot
// Applied: 2026-11-26

import React, { useEffect, useState } from 'react'
import { useRouter } from 'next/router'
import Head from 'next/head'
import ProjectsAutopilotDashboard from '../../../../components/ProjectsAutopilotDashboard'

const AutopilotPage: React.FC = () => {
  const router = useRouter()
  const { tenant } = router.query
  const [isAuthorized, setIsAuthorized] = useState(false)

  useEffect(() => {
    if (tenant) {
      // TODO: Add authorization check here
      setIsAuthorized(true)
    }
  }, [tenant])

  if (!isAuthorized) {
    return (
      <div className="flex justify-center items-center h-screen">
        <div className="text-center">
          <p className="text-gray-600">Authorizing...</p>
        </div>
      </div>
    )
  }

  return (
    <>
      <Head>
        <title>APE Autopilot Dashboard - Getly</title>
        <meta name="description" content="Autonomous Project Execution - Real-time AI management" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
      </Head>

      <main className="min-h-screen bg-gray-50">
        <ProjectsAutopilotDashboard tenantId={tenant as string} />
      </main>
    </>
  )
}

export default AutopilotPage
