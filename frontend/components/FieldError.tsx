import type { ReactNode } from 'react';
import styles from './FieldError.module.css';

type Props = {
  children?: ReactNode;
  /** Id an input or button points at with aria-describedby. */
  id?: string;
  /** True for a validation failure the user must fix: adds role="alert". Status flags leave it off. */
  alert?: boolean;
  /** Render as its own line (p) instead of inline text (span). */
  block?: boolean;
};

/** Inline validation or status text in the danger colour. For load or action failures with a retry, use ErrorNotice. */
export default function FieldError({ children, id, alert = false, block = false }: Props) {
  if (children === null || children === undefined || children === false || children === '') return null;
  const Tag = block ? 'p' : 'span';
  return (
    <Tag id={id} role={alert ? 'alert' : undefined} className={block ? `${styles.field} ${styles.block}` : styles.field}>
      {children}
    </Tag>
  );
}
