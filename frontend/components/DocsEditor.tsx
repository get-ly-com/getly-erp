import { ClipboardEvent, DragEvent, forwardRef, useCallback, useEffect, useImperativeHandle, useRef } from 'react';
import { cleanHtml } from '@/components/DocsUi';
import d from '@/styles/docs.module.css';
import { hydrateKbImages, useEditorKit } from '@/components/KbEditorKit';

// A small writing area for knowledge base pages: headings, bold, lists, to-dos, tables, code, quotes and links.
// What it gives back is cleaned again before it is saved and when it is shown.

<<<<<<< HEAD
export type EditorHandle = { html: () => string; focus: () => void; setHtml: (html: string) => void };
=======
export type EditorHandle = { html: () => string; focus: () => void; root: () => HTMLDivElement | null };   // root: live co-editing (KbCoEdit)
>>>>>>> origin/build/kb-coedit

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

const DocsEditor = forwardRef<EditorHandle, { initial: string; label: string; onChange?: () => void }>(function DocsEditor({ initial, label, onChange }, ref) {
  const box = useRef<HTMLDivElement>(null);
  // kb editor kit (8472): "/" menu, pictures, page links
  const changedRef = useRef(onChange);
  changedRef.current = onChange;
  const kit = useEditorKit(box, useCallback(() => changedRef.current?.(), []));

  useEffect(() => {
    if (box.current) box.current.innerHTML = cleanHtml(initial) || '<p><br></p>';
    hydrateKbImages(box.current);
  }, []);

  useImperativeHandle(ref, () => ({
    html: () => cleanHtml(box.current?.innerHTML || '').replace(/^<p><br><\/p>$/, ''),
    focus: () => box.current?.focus(),
    setHtml: (html: string) => {
      if (box.current) box.current.innerHTML = cleanHtml(html) || '<p><br></p>';
      hydrateKbImages(box.current);
    },
    root: () => box.current
  }));

  // Pasted text keeps its words, not the formatting of the place it came from
  const onPaste = (event: ClipboardEvent<HTMLDivElement>) => {
    const files = Array.from(event.clipboardData.files || []);
    if (files.some((f) => f.type.startsWith('image/'))) {
      event.preventDefault();
      kit.insertFiles(files);
      return;
    }
    const html = event.clipboardData.getData('text/html');
    event.preventDefault();
    if (html) document.execCommand('insertHTML', false, cleanHtml(html));
    else document.execCommand('insertText', false, event.clipboardData.getData('text/plain'));
    hydrateKbImages(box.current);
    changedRef.current?.();
  };

  const onDrop = (event: DragEvent<HTMLDivElement>) => {
    const files = Array.from(event.dataTransfer.files || []);
    if (!files.some((f) => f.type.startsWith('image/'))) return;
    event.preventDefault();
    const at = (document as any).caretRangeFromPoint?.(event.clientX, event.clientY) as Range | undefined;
    if (at) { const sel = window.getSelection(); sel?.removeAllRanges(); sel?.addRange(at); }
    kit.insertFiles(files);
  };

  return (
    <div className={d.editorWrap}>
      <div className={d.editorBar} role="toolbar" aria-label="Formatting">
        {TOOLS.map((tool) => (
          <button key={tool.label} type="button" title={tool.title} aria-label={tool.title} style={tool.style}
            onMouseDown={(e) => { e.preventDefault(); tool.run(); }}
            onClick={(e) => { if (e.detail === 0) { tool.run(); box.current?.focus(); } }}>{tool.label}</button>
        ))}
        <button type="button" title="Add a picture" aria-label="Add a picture" onMouseDown={(e) => e.preventDefault()} onClick={kit.pickImage}>Picture</button>
        <button type="button" title="Link to another page" aria-label="Link to another page" onMouseDown={(e) => e.preventDefault()} onClick={kit.linkPage}>Page link</button>
        <span className="muted" style={{ fontSize: 12, alignSelf: 'center' }}>Type / for more</span>
      </div>
      <div ref={box} className={`${d.prose} ${d.editor}`} contentEditable suppressContentEditableWarning role="textbox"
        aria-multiline="true" aria-label={label} tabIndex={0} onPaste={onPaste} onDrop={onDrop}
        onInput={kit.onInput} onKeyDown={kit.onKeyDown} onBlur={kit.onBlur}
        aria-haspopup="listbox" aria-expanded={kit.menuOpen} aria-controls={kit.menuOpen ? 'kb-slash-menu' : undefined}
        aria-activedescendant={kit.activeId} />
      {kit.overlays}
    </div>
  );
});

export default DocsEditor;
