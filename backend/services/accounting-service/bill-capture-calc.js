// Pure helpers for the bill-capture inbox routes: mapping a capture's extracted fields onto a
// accounting.bills row, and checking the preconditions for confirming a capture into a real bill.
// Duplicate detection, vendor/PO/account matching and the review-notes themselves are computed in the
// database (accounting.bill_capture_match, money_review_srv); this file only shapes and validates the
// confirm step's own inputs, which is the one piece of logic worth unit-testing on the Node side.

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const DATE = /^\d{4}-\d{2}-\d{2}$/;

const toNumber = (value) => {
  const number = Number(value);
  return Number.isFinite(number) ? number : NaN;
};

// Same shape accounting-service/server.js expects for POST /bills line items, built from a capture's
// fields.lines instead of a hand-typed form.
const mapCaptureLine = (line, index) => {
  const amount = toNumber(line?.amount);
  if (line?.item_id) {
    if (!UUID.test(line.item_id) || !(Number.isInteger(Number(line.quantity)) && Number(line.quantity) > 0) || !(amount > 0)) {
      throw Object.assign(new Error(`Line ${index + 1} needs an item, a whole quantity and an amount before it can be confirmed`), { status: 400 });
    }
    return {
      description: line.description || null,
      item_id: line.item_id,
      quantity: Number(line.quantity),
      amount,
      tax_rate_id: line.tax_rate_id || null,
      cost_center_id: line.cost_center_id || null,
    };
  }
  if (!UUID.test(line?.account_id || '') || !(amount > 0)) {
    throw Object.assign(new Error(`Line ${index + 1} needs an account before it can be confirmed`), { status: 400 });
  }
  return {
    description: line.description || null,
    account_id: line.account_id,
    amount,
    tax_rate_id: line.tax_rate_id || null,
    cost_center_id: line.cost_center_id || null,
  };
};

// Builds the row to insert into accounting.bills from a capture's current fields (as bill_capture_get
// returns them), letting the caller override the vendor/po/account the matcher picked. The database
// trigger that numbers the bill and works out tax/totals runs on insert, same as POST /bills.
const buildBillRowFromCapture = (tenantId, capture, overrides = {}) => {
  const vendorId = overrides.vendor_id || capture.vendor_id;
  if (!UUID.test(vendorId || '')) {
    throw Object.assign(new Error('Match this bill to a vendor before confirming it'), { status: 400 });
  }
  const fields = capture.fields || {};
  const lines = Array.isArray(fields.lines) ? fields.lines : [];
  if (lines.length === 0) {
    throw Object.assign(new Error('There are no lines to confirm. Add at least one.'), { status: 400 });
  }
  const billDate = DATE.test(fields.bill_date || '') ? fields.bill_date : null;
  const dueDate = DATE.test(fields.due_date || '') ? fields.due_date : null;

  const row = {
    tenant_id: tenantId,
    vendor_id: vendorId,
    vendor_ref: fields.bill_number ? String(fields.bill_number).slice(0, 60) : null,
    due_date: dueDate,
    notes: `From the bill inbox: ${capture.file_name || 'document'}`.slice(0, 300),
    currency: fields.currency ? String(fields.currency).toUpperCase() : null,
    exchange_rate: 1,
    line_items: lines.map(mapCaptureLine),
  };
  if (billDate) row.bill_date = billDate;
  return row;
};

// Confirm refuses a capture that is already dealt with, and (unless told to override) one flagged as a
// likely duplicate by accounting.bill_capture_match — that logic lives in the database and is not redone here.
const checkConfirmPreconditions = (capture, { override = false } = {}) => {
  if (!capture) throw Object.assign(new Error('Not found'), { status: 404 });
  if (capture.status === 'created') {
    throw Object.assign(new Error('This capture has already been confirmed into a bill'), { status: 409 });
  }
  if (capture.status === 'rejected') {
    throw Object.assign(new Error('This capture was rejected'), { status: 409 });
  }
  if (capture.duplicate && !override) {
    throw Object.assign(new Error(capture.duplicate.reason || 'This looks like a duplicate bill'), {
      status: 409,
      duplicate: capture.duplicate,
    });
  }
};

module.exports = { mapCaptureLine, buildBillRowFromCapture, checkConfirmPreconditions };
