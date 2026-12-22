import { useState } from 'react';
import Modal from '@/components/Modal';
import { formatDate } from '@/lib/api';
import type { Why } from '@/lib/todayWhy';
import b from '@/styles/brain.module.css';

// "Why?" on a Today item: this item's facts, the rule that put it there and what takes it off.
// Draws nothing for a kind without an explanation.
export default function WhyThis({ title, detail, since, why }: { title: string; detail?: string; since?: string; why: Why | null }) {
  const [open, setOpen] = useState(false);
  if (!why) return null;

  return (
    <>
      <button type="button" className={`ghost small always ${b.touch}`} aria-haspopup="dialog"
        aria-label={`Why am I seeing "${title}"?`} title="Why am I seeing this?" onClick={() => setOpen(true)}>Why?</button>
      {open && (
        <Modal title="Why am I seeing this?" onClose={() => setOpen(false)}>
          <p><strong>{title}</strong>{detail && <><br />{detail}</>}{since && <><br /><span className="muted">Waiting since {formatDate(since)}</span></>}</p>
          <p>{why.rule}</p>
          <p className="muted">{why.clears}</p>
          <div className="form-actions"><button type="button" onClick={() => setOpen(false)}>Close</button></div>
        </Modal>
      )}
    </>
  );
}
