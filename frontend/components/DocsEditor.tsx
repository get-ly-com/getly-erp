import { ClipboardEvent, forwardRef, useEffect, useImperativeHandle, useRef } from 'react';
import { cleanHtml } from '@/components/DocsUi';
import { openEmbedPicker } from '@/components/KbEmbeds';
import d from '@/styles/docs.module.css';

// A small writing area for knowledge base pages: headings, bold, lists, to-dos, tables, code, quotes and links.
// What it gives back is cleaned again before it is saved and when it is shown.

export type EditorHandle = { html: () => string; focus: () => void };

const TOOLS: { label: string; title: string; run: () => void; style?: any }[] = [
  { label: 'H2', title: 'Heading', run: () => document.execCommand('formatBlock', false, 'h2') },
  { label: 'H3', title: 'Small heading', run: () => document.execCommand('formatBlock', false, 'h3') },
  { label: '¶', title: 'Normal text', run: () => document.execCommand('formatBlock', false, 'p') },
  { label: 'B', title: 'Bold', run: () => document.execCommand('bold'), style: { fontWeight: 700 } },
  { label: 'I', title: 'Italic', run: () => document.execCommand('italic'), style: { fontStyle: 'italic' } },
  { label: '• List', title: 'Bulleted list', run: () => document.execCommand('insertUnorderedList') },
  { label: '1. List', title: 'Numbered list', run: () => document.execCommand('insertOrderedList') },
  { label: '“ Quote', title: 'Quote', run: () => document.execCommand('formatBlock', false, 'blockquote') },
  { label: '☐ To-do', title: 'Checklist item', run: () => document.execCommand('insertHTML', false, '<ul><li>☐ </li></ul>') },
  {
    label: 'Table', title: 'Add a table', run: () => document.execCommand('insertHTML', false,
      '<table><thead><tr><th>Heading</th><th>Heading</th><th>Heading</th></tr></thead><tbody><tr><td><br></td><td><br></td><td><br></td></tr><tr><td><br></td><td><br></td><td><br></td></tr></tbody></table><p><br></p>')
  },
  { label: '</>', title: 'Code block', run: () => document.execCommand('formatBlock', false, 'pre') },
  { label: '—', title: 'Divider line', run: () => document.execCommand('insertHTML', false, '<hr><p><br></p>') },
  {
    label: 'Link', title: 'Add a link', run: () => {
      const url = window.prompt('Link address (starts with https://)');
      if (url && /^(https?:|mailto:)/i.test(url.trim())) document.execCommand('createLink', false, url.trim());
    }
  }
];

const DocsEditor = forwardRef<EditorHandle, { initial: string; label: string }>(function DocsEditor({ initial, label }, ref) {
  const box = useRef<HTMLDivElement>(null);

  useEffect(() => {
    if (box.current) box.current.innerHTML = cleanHtml(initial) || '<p><br></p>';
  }, []);

  useImperativeHandle(ref, () => ({
    html: () => cleanHtml(box.current?.innerHTML || '').replace(/^<p><br><\/p>$/, ''),
    focus: () => box.current?.focus()
  }));

  // kb-embeds: remember where the cursor was, open the picker, put the embed back there
  const insertEmbed = () => {
    const sel = window.getSelection();
    const range = sel && sel.rangeCount && box.current?.contains(sel.anchorNode) ? sel.getRangeAt(0).cloneRange() : null;
    openEmbedPicker((html) => {
      box.current?.focus();
      const now = window.getSelection();
      if (range && now) { now.removeAllRanges(); now.addRange(range); }
      document.execCommand('insertHTML', false, cleanHtml(html));
    });
  };

  // Pasted text keeps its words, not the formatting of the place it came from
  const onPaste = (event: ClipboardEvent<HTMLDivElement>) => {
    const html = event.clipboardData.getData('text/html');
    event.preventDefault();
    if (html) document.execCommand('insertHTML', false, cleanHtml(html));
    else document.execCommand('insertText', false, event.clipboardData.getData('text/plain'));
  };

  return (
    <div className={d.editorWrap}>
      <div className={d.editorBar} role="toolbar" aria-label="Formatting">
        {TOOLS.map((tool) => (
          <button key={tool.label} type="button" title={tool.title} aria-label={tool.title} style={tool.style}
            onMouseDown={(e) => { e.preventDefault(); tool.run(); }}
            onClick={(e) => { if (e.detail === 0) { tool.run(); box.current?.focus(); } }}>{tool.label}</button>
        ))}
        {/* kb-embeds: live ERP data */}
        <button type="button" title="Insert ERP data" aria-label="Insert ERP data" onMouseDown={(e) => e.preventDefault()} onClick={insertEmbed}>ERP data</button>
      </div>
      <div ref={box} className={`${d.prose} ${d.editor}`} contentEditable suppressContentEditableWarning role="textbox"
        aria-multiline="true" aria-label={label} tabIndex={0} onPaste={onPaste} />
    </div>
  );
});

export default DocsEditor;
