from common import C, E, S, send

FIX = "If any of this looks wrong, reply to this email and we will correct it."
T = {}

# ---------------- network security ----------------
T['network_security'] = dict(
    v=dict(work='network security work', work_short='network work', client='client', tech='engineer',
           visit='firewall and network visit', booking='network visit', plan='managed network plan',
           inv_covers='the network work and support listed on it', pause='further network changes and support',
           ref='site name or ticket number', urgent='If your network is down, call our support line.',
           incident_bit='Your firewall rules are unchanged.', resolved_bit='The change has been tested on your network.',
           agreement='managed firewall', renew_bit='Your firewall support and monitoring carry on as they are.',
           review_noun='network work', review_bit='A line on how the firewall install or network change went is enough.',
           done_noun='project', thanks_for='your network project',
           thanks_bit='Your firewall settings and network diagram are saved in your account.',
           onboard='your onboarding plan for the network review', welcome_bit='Our first step is a walk-through of your sites, firewalls and Wi-Fi.',
           winback_noun='network', winback_bit='Networks change quickly: new sites, new staff at home, new devices on the Wi-Fi. A short review will show whether your firewall rules still fit.',
           thanks_sms='Your network work is complete.',
           pitch='{company} secures office and branch networks, from firewalls and Wi-Fi to remote access, so one weak device cannot reach everything.',
           follow_topic='securing your network',
           arrive_verb='arrived on site', onway_verb='is on the way to your site', onway_end='arrive',
           done_sms='Your network is back in normal use.',
           news_bit='We also share any firewall or router updates that need attention.',
           offer_book='a network review', quote_adjust='We can change the scope, the number of sites or the equipment list.',
           quote_noun='network security', quote_bit='Equipment is listed separately so you can see what is reused and what is new.',
           confirm_bit='Please make sure someone can give our engineer access to the comms cabinet.',
           recall_bit='Regular reviews keep firewall rules tidy and catch changes nobody recorded.',
           remind_bit='Please have someone available with access to your network equipment.',
           remind_2h='Please make sure the comms room is accessible.',
           cancel_bit='Firewall monitoring and support stop on that date. Your configuration backups stay in your account.',
           failed_bit='Monitoring and support carry on for now, but please update the card soon so nothing is interrupted.',
           change_bit='The sites and devices we cover are updated to match.',
           renewal_bit='Firewall monitoring and support carry on as normal.',
           trial_bit='During the trial we have been watching your network traffic and firewall alerts.'),
    rows=[
        C('chat', 'trade_faq', 'Answers to common questions', [
            "Do we need new equipment? Not always. We check first whether your current firewalls and switches can be reconfigured.",
            "Will the internet go down during the work? We plan changes for [your quiet hours] so staff are not disrupted.",
            "What does it cost? [your pricing]. Any equipment is quoted separately.",
            "Which areas do you cover? [your service area].",
            "Can you look after several branches? Yes. We can connect and secure sites across [your coverage].",
        ]),
        send('send_managed_firewall_and_support_contracts', 'Send: managed firewall and support contract',
             'Your managed firewall contract details from {company}',
             'Here is a summary of your managed firewall and support contract with us:',
             ['Client or vendor: {f:counterparty}', 'Contract: {f:contract}', 'Total value: {f:total_value}',
              'Start date: {f:starts_on}', 'Expiry date: {f:expires_on}', 'Break notice: {f:break_notice}',
              'Auto renews: {f:auto_renews}', 'Key terms: {f:key_terms}'], FIX),
        send('send_network_segmentation_tests', 'Send: network segmentation test',
             'Your network segmentation test results from {company}',
             'Here are the results of the segmentation test on your network. We checked whether traffic can cross between areas that should be kept apart.',
             ['Segment: {f:segment}', 'Test date: {f:test_date}', 'Paths tested: {f:paths_tested}',
              'Unexpected paths: {f:unexpected_paths}'],
             'Any unexpected path is a route we will close. ' + FIX),
        E('crm', 'trade_welcome', 'Welcome, in your words', 'Lock down your office network and remote access',
          "Hello {name},\n\nWe work with businesses whose offices, shops and sites connect to each other and to staff at home. "
          "We review the network, secure it and keep watch, so one weak device cannot open the door to everything.\n\n"
          "What you get with us:\n"
          "- Firewalls looked after: business firewalls set up, updated and reviewed on a schedule.\n"
          "- Network split by risk: guests, cameras, tills and office systems kept apart so one cannot reach another.\n"
          "- Safe remote access: staff connect from home with multi-factor login.\n"
          "- Proper Wi-Fi: staff and guest Wi-Fi separated and encrypted.\n"
          "- Alerts that reach a person: suspicious traffic flagged to our team during [your monitoring hours].\n\n"
          "Reply any time with a question.\n\n{company}"),
    ])

# ---------------- endpoint security ----------------
T['endpoint_security'] = dict(
    v=dict(work='device protection', work_short='device protection service', client='client', tech='engineer',
           visit='device rollout', booking='device rollout session', plan='device protection plan',
           inv_covers='device protection for the laptops, desktops and phones listed',
           pause='device monitoring and support',
           ref='device name or ticket number', urgent='If a device looks infected, disconnect it from the network and call our support line.',
           incident_bit='Your devices stay protected while we work on it.', resolved_bit='The device has been checked and is clean.',
           agreement='device protection', renew_bit='Every device keeps its protection agent and patching schedule.',
           review_noun='device protection', review_bit='A line on how the rollout went, or how we handled an alert, is enough.',
           done_noun='rollout', thanks_for='protecting your devices',
           thanks_bit='Every enrolled laptop, desktop and phone now shows in your device list.',
           onboard='your rollout plan for installing the protection agent', welcome_bit='Our first step is a list of every laptop, desktop and phone your staff use.',
           winback_noun='device protection', winback_bit='Since then you may have new laptops, new starters or staff working from new places. Any device without protection is an easy way in for ransomware.',
           thanks_sms='Your devices are enrolled and protected.',
           pitch='{company} protects staff laptops and phones with detection and response, patching and remote wipe, wherever people work.',
           follow_topic='protecting your staff laptops and phones',
           arrive_verb='arrived', onway_verb='is on the way', onway_end='arrive',
           done_sms='Your devices are protected and reporting in.',
           news_bit='We also flag any urgent operating system updates you should apply.',
           offer_book='a device check', quote_adjust='We can change the number of devices or the platforms covered.',
           quote_noun='device protection', quote_bit='It is priced per device, so it is easy to adjust as your team grows.',
           confirm_bit='Please ask staff to have their laptops charged and connected to the internet.',
           recall_bit='A regular check confirms every device has a working agent and current patches.',
           remind_bit='Please make sure staff devices are switched on and online.',
           remind_2h='Please keep staff laptops on and connected.',
           cancel_bit='Protection agents stop reporting to us on that date. We will send steps for removing them.',
           failed_bit='Your devices stay protected for now, but please update the card soon so monitoring is not interrupted.',
           change_bit='The number of devices we protect is updated to match.',
           renewal_bit='Every device stays protected and patched as normal.',
           trial_bit='During the trial your devices have been reporting to our team.'),
    rows=[
        C('chat', 'trade_faq', 'Answers to common questions', [
            "What does it cost per device? [your per-device pricing].",
            "Will it slow laptops down? The agent is lightweight. If staff notice any slowdown, we tune it.",
            "Do you need to come to our office? No, rollout is done remotely. Site visits are available in [your service area].",
            "What happens if a device is infected? We isolate it, contact you within [your response times], then help clean and restore it.",
            "Is there a minimum contract? [your contract terms].",
        ]),
        send('send_edr_agent_coverage', 'Send: EDR agent coverage',
             'Your device protection coverage from {company}',
             'Here is the latest check of how many of your devices have our detection and response agent installed:',
             ['Site: {f:site}', 'Check date: {f:check_date}', 'Endpoints: {f:endpoints}',
              'Agents installed: {f:agents_installed}', 'Agents outdated: {f:agents_outdated}'],
             'Devices without an agent, or with an outdated one, are not fully protected. We will contact you about updating them.'),
        send('send_lost_or_stolen_devices', 'Send: lost or stolen device',
             'Lost or stolen device update from {company}',
             'Here is the record of the lost or stolen device you reported:',
             ['Device tag: {f:device_tag}', 'Status: {f:status}', 'Reported on: {f:reported_on}',
              'Devices: {f:devices}', 'Remote wiped: {f:remote_wiped}'],
             'If the device turns up, tell us before it is switched back on. ' + FIX),
        send('send_patch_status_reviews', 'Send: endpoint patch status',
             'Your device patch status from {company}',
             'Here is the latest patch review for your devices:',
             ['Device group: {f:device_group}', 'OS: {f:os}', 'Review date: {f:review_date}',
              'Missing patches: {f:missing_patches}', 'SLA met: {f:sla_met}'],
             'Devices with missing patches will be updated in the next patch window. ' + FIX),
        send('send_usb_and_device_control', 'Send: USB and device control',
             'Your USB and device control report from {company}',
             'Here is this week\'s report on USB drives and other devices plugged into your computers:',
             ['Host name: {f:host_name}', 'Device class: {f:device_class}', 'Week ending: {f:week_ending}',
              'Blocked attempts: {f:blocked_attempts}', 'Exceptions granted: {f:exceptions_granted}'],
             'If staff need a device allowed for work, reply and we will review the request.'),
        E('crm', 'trade_welcome', 'Welcome, in your words', 'Stop ransomware at the device, before it spreads',
          "Hello {name},\n\nWe work with businesses whose staff use laptops at home, in the office and on the road. "
          "We protect every device, keep it patched and act quickly when something suspicious runs.\n\n"
          "What you get with us:\n"
          "- Detection and response: we spot and stop suspicious behaviour, not just known viruses.\n"
          "- People on the alerts: our team reviews alerts and isolates an infected device when needed.\n"
          "- Patching kept current: operating system and app updates applied on a schedule.\n"
          "- Encryption and remote wipe: disks encrypted, with remote lock and wipe for lost devices.\n"
          "- Windows, Mac and mobile: one service across [your supported platforms].\n\n"
          "Reply any time with a question.\n\n{company}"),
    ])

# ---------------- application security ----------------
T['application_security'] = dict(
    v=dict(work='application security work', work_short='code review', client='client', tech='security engineer',
           visit='code review session', booking='code review session', plan='application security plan',
           inv_covers='the code reviews and application testing listed', pause='code reviews and pipeline support',
           ref='app name or ticket number', urgent='If you have a live security issue in production, call our support line.',
           incident_bit='Your code and pipeline settings are unchanged.', resolved_bit='The fix has been checked in your code.',
           agreement='application security', renew_bit='Pipeline checks and code reviews carry on as they are.',
           review_noun='application security work', review_bit='A line on how the code review helped your developers is enough.',
           done_noun='review', thanks_for='your application security review',
           thanks_bit='The findings, with fix steps for your developers, are in your report.',
           onboard='your onboarding plan for the first code review', welcome_bit='Our first step is a short call with your lead developer to agree which apps and repos are in scope.',
           winback_noun='application security', winback_bit='Your apps have probably shipped many releases since our last review, with new features and new libraries. Each one can bring in new flaws.',
           thanks_sms='Your code review report is ready.',
           pitch='{company} reviews code and CI pipelines for software teams, finds the flaws attackers use and helps developers fix them without slowing releases.',
           follow_topic='security reviews for your apps',
           arrive_verb='joined the call', onway_verb='is getting ready for your session', onway_end='join',
           done_sms='Findings and fix steps will follow in your report.',
           news_bit='We also cover library vulnerabilities your developers should know about.',
           offer_book='a code review', quote_adjust='We can change which apps are in scope or the depth of testing.',
           quote_noun='application security', quote_bit='It lists the apps, repos and type of testing included.',
           confirm_bit='Please make sure a developer who knows the codebase can join.',
           recall_bit='A review after major releases catches flaws before customers find them.',
           remind_bit='Please confirm we have read access to the agreed repositories.',
           remind_2h='Please have a developer ready to join.',
           cancel_bit='Pipeline checks we run stop on that date. Your past reports stay in your account.',
           failed_bit='Pipeline checks carry on for now, but please update the card soon so nothing is interrupted.',
           change_bit='The apps and repos we cover are updated to match.',
           renewal_bit='Pipeline checks and reviews carry on as normal.',
           trial_bit='During the trial we have been scanning the repos you connected.'),
    rows=[
        C('chat', 'trade_faq', 'Answers to common questions', [
            "Will this slow our releases? No. Checks are tuned to block only serious issues, so you get fewer surprises later.",
            "Which languages do you cover? [your supported languages and frameworks].",
            "Do you need access to our repositories? Read access to the agreed repos only, under NDA.",
            "What does it cost? It depends on the size of the app and the depth of testing. [your pricing]",
            "Can this help with our client audits? Yes. Our report can be used as evidence of security testing.",
        ]),
        send('send_appsec_service_and_bounty_contracts', 'Send: appsec service and bounty contract',
             'Your application security contract details from {company}',
             'Here is a summary of your application security service or bug bounty agreement with us:',
             ['Client or platform: {f:counterparty}', 'Agreement type: {f:agreement_type}', 'Contract value: {f:contract_value}',
              'Effective from: {f:effective_from}', 'End date: {f:ends_on}', 'Break notice: {f:break_notice}',
              'Legal reviewed: {f:legal_reviewed}', 'Service levels: {f:service_levels}'], FIX),
        send('send_bug_bounty_reports', 'Send: bug bounty report',
             'Bug bounty report update from {company}',
             'Here is the status of a bug bounty report on your app:',
             ['Report ID: {f:report_id}', 'Severity: {f:severity}', 'Received on: {f:received_on}',
              'Bounty paid: {f:bounty_paid}', 'Fixed: {f:fixed}'],
             'If the fix is still open, we can help your developers confirm it is closed. ' + FIX),
        send('send_threat_models', 'Send: threat model',
             'Your threat model summary from {company}',
             'Here is a summary of the threat model we built with your team:',
             ['Application: {f:application}', 'Method: {f:method}', 'Modelled on: {f:modelled_on}',
              'Threats identified: {f:threats}', 'Mitigations agreed: {f:mitigations_agreed}'],
             'The full model, with each threat and its fix, is in your report. ' + FIX),
        E('crm', 'trade_welcome', 'Welcome, in your words', 'Catch security bugs before your customers do',
          "Hello {name},\n\nWe work with software teams shipping web and mobile apps. "
          "We review your code and pipeline, find the flaws that matter and help your developers fix them without slowing releases.\n\n"
          "What you get with us:\n"
          "- Code review that finds real issues: manual and automated review aimed at the flaws attackers use.\n"
          "- Less noise: scanner findings checked and ranked so developers fix what matters first.\n"
          "- Safer libraries: third-party dependencies scanned, with update paths suggested.\n"
          "- Checks in your pipeline: security tests in CI so an issue blocks a merge, not a release.\n"
          "- Training on your own code: short sessions using examples from your codebase.\n\n"
          "Reply any time with a question.\n\n{company}"),
    ])

# ---------------- cloud security ----------------
T['cloud_security'] = dict(
    v=dict(work='cloud security service', work_short='cloud monitoring', client='client', tech='cloud engineer',
           visit='cloud onboarding session', booking='cloud onboarding session', plan='cloud security plan',
           inv_covers='threat detection and response for the cloud accounts and workloads listed', pause='cloud monitoring and response',
           ref='cloud account name or ticket number', urgent='If you see suspicious activity in your cloud accounts, call our support line.',
           incident_bit='Monitoring of your cloud accounts continues.', resolved_bit='The affected workload has been checked.',
           agreement='cloud security', renew_bit='Threat detection across your cloud accounts carries on as it is.',
           review_noun='cloud security service', review_bit='A line on how we handled your alerts or onboarding is enough.',
           done_noun='onboarding', thanks_for='looking after your cloud security',
           thanks_bit='Your accounts and workloads are connected and showing in your dashboard.',
           onboard='your onboarding plan for connecting your cloud accounts', welcome_bit='Our first step is to agree which accounts, clusters and named contacts are in scope.',
           winback_noun='cloud security', winback_bit='Cloud setups change fast: new accounts, new clusters, new keys. Anything we are not watching is a blind spot.',
           thanks_sms='Your cloud accounts are connected and monitored.',
           pitch='{company} watches cloud accounts, containers and Kubernetes for threats, and responds with you when something looks wrong.',
           follow_topic='threat detection for your cloud',
           arrive_verb='joined the call', onway_verb='is getting ready for your session', onway_end='join',
           done_sms='Your accounts are now monitored.',
           news_bit='We also share cloud misconfigurations we are seeing exploited.',
           offer_book='a cloud review', quote_adjust='We can change the accounts, workloads or response hours covered.',
           quote_noun='cloud security', quote_bit='It lists the accounts and workloads we will monitor.',
           confirm_bit='Please have someone with admin access to your cloud accounts on the call.',
           recall_bit='Regular reviews catch new accounts and workloads that are not yet monitored.',
           remind_bit='Please have someone with cloud admin access available.',
           remind_2h='Please have your cloud admin ready to join.',
           cancel_bit='Monitoring of your cloud accounts stops on that date. We will send steps to remove our access.',
           failed_bit='Monitoring carries on for now, but please update the card soon so nothing is interrupted.',
           change_bit='The accounts and workloads we monitor are updated to match.',
           renewal_bit='Threat detection and response carry on as normal.',
           trial_bit='During the trial our analysts have been watching the accounts you connected.'),
    rows=[
        C('chat', 'trade_faq', 'Answers to common questions', [
            "How is this different from a configuration check? A check looks at your settings once. We watch activity all the time and respond to threats.",
            "Will sensors slow our workloads? They are lightweight, and we test the impact during setup.",
            "What does it cost? It depends on the workloads and accounts we monitor. [your pricing]",
            "Who acts during an incident? We follow the agreed playbooks and contact your named people. [your response times]",
            "Do you support Kubernetes? [your supported platforms].",
        ]),
        send('send_cloud_security_service_contracts', 'Send: cloud security service contract',
             'Your cloud security contract details from {company}',
             'Here is a summary of your cloud security service contract with us:',
             ['Client: {f:party}', 'Agreement type: {f:agreement_type}', 'Contract value: {f:contract_value}',
              'Commenced: {f:commenced}', 'Renewal date: {f:renewal_date}', 'Notice period: {f:notice_period}',
              'Legal reviewed: {f:legal_reviewed}', 'SLA terms: {f:sla_terms}'], FIX),
        send('send_cloud_workload_alerts', 'Send: cloud workload alerts',
             'Cloud workload alerts from {company}',
             'Here is a summary of alerts our analysts reviewed on one of your cloud workloads:',
             ['Workload: {f:workload}', 'Category: {f:category}', 'Alert date: {f:alert_date}', 'Alerts: {f:alerts}'],
             'If you need us to take action on any of these, reply and we will follow the agreed playbook.'),
        send('send_compliance_benchmark_scores', 'Send: compliance benchmark score',
             'Your cloud benchmark score from {company}',
             'Here is your latest score against a cloud security benchmark:',
             ['Account: {f:account}', 'Benchmark: {f:benchmark}', 'Scan date: {f:scan_date}',
              'Score (%): {f:score_pct}', 'Reported to client: {f:reported_to_client}'],
             'The failed checks and how to fix them are in your dashboard. ' + FIX),
        send('send_cspm_findings', 'Send: CSPM finding',
             'Cloud configuration finding from {company}',
             'Our posture scan found cloud resources that do not meet a control:',
             ['Cloud account: {f:cloud_account}', 'Control: {f:control}', 'Framework: {f:framework}',
              'Failed resources: {f:failed_resources}', 'Fixed: {f:fixed}'],
             'We can help your team fix these, or confirm they are accepted risks.'),
        E('crm', 'trade_welcome', 'Welcome, in your words', 'Know the moment someone misuses your cloud',
          "Hello {name},\n\nWe work with teams running production workloads, containers and Kubernetes in the cloud. "
          "We set up threat detection across your accounts and respond with you when something looks wrong.\n\n"
          "What you get with us:\n"
          "- Detection across every account: logs and runtime signals watched for suspicious behaviour.\n"
          "- Container and Kubernetes protection: images scanned, runtime watched and risky clusters hardened.\n"
          "- Alerts checked by people: our analysts contact you only when action is needed.\n"
          "- Response playbooks: agreed steps to isolate workloads and revoke keys quickly.\n"
          "- Regular threat reports: a plain summary each [your reporting cycle] of what we saw and changed.\n\n"
          "Reply any time with a question.\n\n{company}"),
    ])
