"""Independent checks for the Brazil NF-e / NFS-e files made by frontend/tests/nfe-brazil.test.mts.

Usage: python -I tests/nfe_xsd_check.py <schema.xsd> <file.xml> [--sig ElementName]

1. Validates the file against the official XSD with lxml (libxml2), not with our own code.
2. With --sig, checks the XML signature with lxml's Canonical XML 1.0 and the `cryptography`
   package: the digest of the signed element and the RSA signature over SignedInfo.
Prints one JSON line: {"valid": bool, "errors": [...], "signature": "ok" | "digest" | "rsa" | null}
"""
import base64
import hashlib
import json
import sys

from lxml import etree

DS = "http://www.w3.org/2000/09/xmldsig#"


def canonical(element):
    """Canonical XML 1.0 of one element, namespaces it inherits included.

    The element is parsed again as its own document first: lxml 6.1 with libxml2 2.11 adds a wrong xmlns=""
    to the children when it canonicalises an element that is still inside a larger document.
    """
    alone = etree.fromstring(etree.tostring(element, with_tail=False))
    return etree.tostring(alone, method="c14n", exclusive=False, with_comments=False)


def check_signature(doc, element_name):
    root = doc.getroot()
    sig = root.find(".//{%s}Signature" % DS)
    if sig is None:
        return "missing"
    ref = sig.find(".//{%s}Reference" % DS)
    uri = ref.get("URI").lstrip("#")
    target = None
    for el in root.iter():
        if isinstance(el.tag, str) and etree.QName(el).localname == element_name and el.get("Id") == uri:
            target = el
    if target is None:
        return "no-target"
    alg = sig.find(".//{%s}DigestMethod" % DS).get("Algorithm")
    h = hashlib.sha256 if alg.endswith("sha256") else hashlib.sha1
    canon = canonical(target)
    digest = base64.b64encode(h(canon).digest()).decode()
    if digest != sig.find(".//{%s}DigestValue" % DS).text:
        return "digest"
    from cryptography import x509
    from cryptography.hazmat.primitives import hashes
    from cryptography.hazmat.primitives.asymmetric import padding

    si = sig.find("{%s}SignedInfo" % DS)
    si_canon = canonical(si)
    cert = x509.load_der_x509_certificate(base64.b64decode(sig.find(".//{%s}X509Certificate" % DS).text))
    value = base64.b64decode(sig.find("{%s}SignatureValue" % DS).text)
    sig_alg = si.find("{%s}SignatureMethod" % DS).get("Algorithm")
    try:
        cert.public_key().verify(value, si_canon, padding.PKCS1v15(), hashes.SHA256() if sig_alg.endswith("sha256") else hashes.SHA1())
    except Exception:
        return "rsa"
    return "ok"


def main():
    xsd_path, xml_path = sys.argv[1], sys.argv[2]
    sig_el = sys.argv[4] if len(sys.argv) > 4 and sys.argv[3] == "--sig" else None
    schema = etree.XMLSchema(etree.parse(xsd_path))
    doc = etree.parse(xml_path)
    valid = schema.validate(doc)
    errors = [f"line {e.line}: {e.message}" for e in schema.error_log][:20]
    signature = check_signature(doc, sig_el) if sig_el else None
    print(json.dumps({"valid": valid, "errors": errors, "signature": signature}))


if __name__ == "__main__":
    main()
