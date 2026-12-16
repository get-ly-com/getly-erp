// Ready-made workflows people can start from. Each one opens in the normal workflow editor, switched
// off, so it can be checked and test-run before it does anything. Uses only events and actions the
// workflow engine already supports.

export type TemplateCond = { field: string; op: string; value: string };
export type TemplateAction = { type: 'notify'; roles: string[]; users: string[]; title: string; body: string; link: string };
export type WorkflowTemplate = { key: string; group: string; name: string; why: string; event_type: string; conditions: TemplateCond[]; actions: TemplateAction[] };

const tell = (roles: string[], title: string, body = ''): TemplateAction => ({ type: 'notify', roles, users: [], title, body, link: '' });

export const WORKFLOW_TEMPLATES: WorkflowTemplate[] = [
  { key: 'big-invoice', group: 'Sales', name: 'Big invoice alert', why: 'Know when a large sale is billed.',
    event_type: 'invoice.created', conditions: [{ field: 'amount', op: 'greater_than', value: '10000' }],
    actions: [tell(['owner'], 'Invoice {{number}} for {{amount}} was created')] },
  { key: 'quote-won', group: 'Sales', name: 'Quote won', why: 'Celebrate and start delivery as soon as a quote is accepted.',
    event_type: 'quote.accepted', conditions: [], actions: [tell(['owner', 'admin'], 'Quote {{number}} was accepted')] },
  { key: 'quote-lost', group: 'Sales', name: 'Quote declined', why: 'Follow up while the reason is fresh.',
    event_type: 'quote.declined', conditions: [], actions: [tell(['owner'], 'Quote {{number}} was declined', 'Worth a call to ask why.')] },
  { key: 'invoice-void', group: 'Control', name: 'Voided invoice check', why: 'Every voided invoice gets a second pair of eyes.',
    event_type: 'invoice.void', conditions: [], actions: [tell(['owner', 'accountant'], 'Invoice {{number}} was voided')] },
  { key: 'payment-in', group: 'Cash', name: 'Large payment received', why: 'See big receipts the moment they land.',
    event_type: 'payment.received', conditions: [{ field: 'amount', op: 'greater_than', value: '5000' }],
    actions: [tell(['owner', 'accountant'], 'Payment of {{amount}} received')] },
  { key: 'payment-out', group: 'Cash', name: 'Supplier payment made', why: 'A record of every payment that leaves the bank.',
    event_type: 'payment.made', conditions: [], actions: [tell(['owner'], 'Supplier paid {{amount}}')] },
  { key: 'po-waiting', group: 'Buying', name: 'Purchase order needs approval', why: 'Approvers hear about waiting orders straight away.',
    event_type: 'po.pending', conditions: [], actions: [tell(['owner', 'admin'], 'Purchase order {{number}} waits for approval')] },
  { key: 'request-waiting', group: 'Buying', name: 'Purchase request needs approval', why: 'Stop requests sitting unseen.',
    event_type: 'request.pending', conditions: [], actions: [tell(['owner', 'admin'], 'A purchase request waits for approval')] },
  { key: 'bill-big', group: 'Buying', name: 'Large bill entered', why: 'Check large supplier bills before they are paid.',
    event_type: 'bill.created', conditions: [{ field: 'amount', op: 'greater_than', value: '5000' }],
    actions: [tell(['owner', 'accountant'], 'Bill for {{amount}} entered')] },
  { key: 'stock-low', group: 'Stock', name: 'Low stock warning', why: 'Reorder before you run out.',
    event_type: 'stock.low', conditions: [], actions: [tell(['owner', 'admin'], 'Stock is running low')] },
  { key: 'job-done', group: 'Field work', name: 'Job finished, ready to bill', why: 'Bill finished jobs the same day.',
    event_type: 'job.completed', conditions: [], actions: [tell(['accountant', 'owner'], 'A field job is finished and ready to invoice')] }
];
