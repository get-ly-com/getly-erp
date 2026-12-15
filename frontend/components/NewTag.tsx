// Small "New" label shown in front of every innovation card title.
export default function NewTag() {
  return (
    <span
      style={{
        display: 'inline-block', marginRight: 8, padding: '1px 8px', borderRadius: 999,
        background: '#16a34a', color: '#fff', fontSize: 11, fontWeight: 700,
        letterSpacing: 0.3, verticalAlign: 'middle', lineHeight: '18px',
      }}
    >
      New
    </span>
  );
}
