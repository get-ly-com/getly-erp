"""Validates CFDI 4.0 XML against SAT's official XSDs and computes the cadena original with SAT's
official XSLT, for tests/cfdi.test.mts. Needs lxml and saxonche (pip install lxml saxonche).

  python -I scripts/cfdi/validate.py <dir with the SAT files> <file.xml> [...]

The SAT folder holds the files as published on sat.gob.mx: cfdv40.xsd, catCFDI.xsd, tdCFDI.xsd,
Pagos20.xsd, catPagos.xsd, cadenaoriginal_4_0.xslt, utilerias.xslt, Pagos20.xslt, and for cancellation
requests Cancelacion.xsd (plus xmldsig-core-schema.xsd if it imports it). Remote imports and includes
are pointed at the local copies; XSLT includes for complements we never write are dropped.
Prints one JSON object per file: {"file", "valid", "errors", "cadena"}.
"""
import json
import os
import re
import sys
import tempfile

from lxml import etree


def local_copy(src_dir, out_dir, name, replace):
    with open(os.path.join(src_dir, name), encoding='utf-8') as f:
        text = f.read()
    for pattern, repl in replace:
        text = re.sub(pattern, repl, text)
    path = os.path.join(out_dir, name)
    with open(path, 'w', encoding='utf-8') as f:
        f.write(text)
    return path


def localise_imports(text):
    # schemaLocation="http://www.sat.gob.mx/.../catCFDI.xsd" -> catCFDI.xsd
    return re.sub(r'schemaLocation="[^"]*/([^/"]+\.xsd)"', r'schemaLocation="\1"', text)


def build_schema(src, tmp):
    for name in ['catCFDI.xsd', 'tdCFDI.xsd', 'catPagos.xsd', 'cfdv40.xsd', 'Pagos20.xsd']:
        with open(os.path.join(src, name), encoding='utf-8') as f:
            text = localise_imports(f.read())
        with open(os.path.join(tmp, name), 'w', encoding='utf-8') as f:
            f.write(text)
    wrapper = os.path.join(tmp, 'all.xsd')
    with open(wrapper, 'w', encoding='utf-8') as f:
        f.write('<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">'
                '<xs:import namespace="http://www.sat.gob.mx/cfd/4" schemaLocation="cfdv40.xsd"/>'
                '<xs:import namespace="http://www.sat.gob.mx/Pagos20" schemaLocation="Pagos20.xsd"/>'
                '</xs:schema>')
    return etree.XMLSchema(etree.parse(wrapper))


def build_cancel_schema(src, tmp):
    if not os.path.exists(os.path.join(src, 'Cancelacion.xsd')):
        return None
    for name in os.listdir(src):
        if name.endswith('.xsd') and name not in ('catCFDI.xsd',):
            with open(os.path.join(src, name), encoding='utf-8') as f:
                text = localise_imports(f.read())
            with open(os.path.join(tmp, name), 'w', encoding='utf-8') as f:
                f.write(text)
    return etree.XMLSchema(etree.parse(os.path.join(tmp, 'Cancelacion.xsd')))


def build_xslt(src, tmp):
    for name in ['utilerias.xslt', 'Pagos20.xslt']:
        local_copy(src, tmp, name, [])
    main = local_copy(src, tmp, 'cadenaoriginal_4_0.xslt', [
        (r'<xsl:include href="[^"]*/utilerias\.xslt"\s*/>', '<xsl:include href="utilerias.xslt"/>'),
        (r'<xsl:include href="[^"]*/Pagos20\.xslt"\s*/>', '<xsl:include href="Pagos20.xslt"/>'),
        (r'<xsl:include href="http[^"]*"\s*/>', ''),
    ])
    from saxonche import PySaxonProcessor
    proc = PySaxonProcessor(license=False)
    xp = proc.new_xslt30_processor()
    return proc, xp.compile_stylesheet(stylesheet_file=main)


def main():
    sys.stdout.reconfigure(encoding="utf-8")
    src = sys.argv[1]
    files = sys.argv[2:]
    tmp = tempfile.mkdtemp(prefix='cfdi-xsd-')
    schema = build_schema(src, tmp)
    cancel_schema = build_cancel_schema(src, tempfile.mkdtemp(prefix='cfdi-cancel-'))
    proc, xslt = build_xslt(src, tmp)
    for path in files:
        doc = etree.parse(path)
        root = etree.QName(doc.getroot()).localname
        out = {'file': path}
        if root == 'Cancelacion':
            if cancel_schema is None:
                out.update(valid=None, errors=['Cancelacion.xsd not found'])
            else:
                ok = cancel_schema.validate(doc)
                out.update(valid=ok, errors=[str(e) for e in cancel_schema.error_log])
        else:
            ok = schema.validate(doc)
            out.update(valid=ok, errors=[str(e) for e in schema.error_log])
            node = proc.parse_xml(xml_file_name=os.path.abspath(path))
            out['cadena'] = xslt.transform_to_string(xdm_node=node)
        print(json.dumps(out, ensure_ascii=False))


if __name__ == '__main__':
    main()
