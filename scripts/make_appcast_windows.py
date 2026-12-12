#!/usr/bin/env python3
"""Writes the Windows update feed (appcast-windows.xml) that WinSparkle reads, signing the installer
with the same EdDSA (Ed25519) key as the Mac's Sparkle feed.

  SPARKLE_ED_PRIVATE_KEY=<base64 seed> python3 -I scripts/make_appcast_windows.py \
      --installer Sevo-Setup-0.2.0-x64.exe --version 0.2.0 --tag win-v0.2.0 \
      [--previous old-appcast-windows.xml] [--notes "One line of release notes"] --out appcast-windows.xml

The key is the file Sparkle's `generate_keys -x` exports (base64 of the 32-byte seed), passed in the
environment, never on the command line. The script refuses a key whose public half differs from
UpdateKey in Apps/OpWin/Packaging/release.psd1. Older entries from --previous are kept (newest 10).
Standard library only: Ed25519 signing follows RFC 8032 section 5.1 (a few point multiplications;
the installer itself is only hashed)."""
import argparse, base64, datetime, hashlib, html, os, re, sys
import xml.etree.ElementTree as ET

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
KEEP = 10

# --- Ed25519 (RFC 8032) --------------------------------------------------------------------------
P = 2**255 - 19
L = 2**252 + 27742317777372353535851937790883648493
D = -121665 * pow(121666, P - 2, P) % P
SQRT_M1 = pow(2, (P - 1) // 4, P)


def _recover_x(y, sign):
    x2 = (y * y - 1) * pow(D * y * y + 1, P - 2, P) % P
    if x2 == 0:
        return 0 if not sign else None
    x = pow(x2, (P + 3) // 8, P)
    if (x * x - x2) % P:
        x = x * SQRT_M1 % P
    if (x * x - x2) % P:
        return None
    return P - x if (x & 1) != sign else x


_GY = 4 * pow(5, P - 2, P) % P
G = (_recover_x(_GY, 0), _GY, 1, _recover_x(_GY, 0) * _GY % P)


def _add(a, b):
    A = (a[1] - a[0]) * (b[1] - b[0]) % P
    B = (a[1] + a[0]) * (b[1] + b[0]) % P
    C = 2 * a[3] * b[3] * D % P
    Dd = 2 * a[2] * b[2] % P
    E, F, Gg, H = B - A, Dd - C, Dd + C, B + A
    return (E * F % P, Gg * H % P, F * Gg % P, E * H % P)


def _mul(s, point):
    q = (0, 1, 1, 0)
    while s:
        if s & 1:
            q = _add(q, point)
        point = _add(point, point)
        s >>= 1
    return q


def _encode(point):
    zi = pow(point[2], P - 2, P)
    x, y = point[0] * zi % P, point[1] * zi % P
    return (y | ((x & 1) << 255)).to_bytes(32, "little")


def _expand(seed):
    h = hashlib.sha512(seed).digest()
    a = int.from_bytes(h[:32], "little")
    a &= (1 << 254) - 8
    a |= 1 << 254
    return a, h[32:]


def public_key(seed):
    a, _ = _expand(seed)
    return _encode(_mul(a, G))


def sign(seed, message_hash_parts):
    """Signs the message given as an iterable of chunks (read twice, so pass a re-readable factory)."""
    a, prefix = _expand(seed)
    pub = _encode(_mul(a, G))
    h = hashlib.sha512(prefix)
    for chunk in message_hash_parts():
        h.update(chunk)
    r = int.from_bytes(h.digest(), "little") % L
    R = _encode(_mul(r, G))
    k = hashlib.sha512(R + pub)
    for chunk in message_hash_parts():
        k.update(chunk)
    s = (r + int.from_bytes(k.digest(), "little") % L * a) % L
    return R + s.to_bytes(32, "little")


# --- Feed ------------------------------------------------------------------------------------------
def release_settings():
    text = open(os.path.join(ROOT, "Apps", "OpWin", "Packaging", "release.psd1"), encoding="utf-8").read()
    def value(name):
        m = re.search(rf'^\s*{name}\s*=\s*"([^"]*)"', text, re.M)
        if not m:
            sys.exit(f"release.psd1 has no {name}")
        return m.group(1)
    return {k: value(k) for k in ("AppName", "AppUrl", "FeedUrl", "UpdateKey", "MinWindows")}


def chunks(path):
    def read():
        with open(path, "rb") as f:
            while True:
                block = f.read(1 << 20)
                if not block:
                    return
                yield block
    return read


def item_xml(settings, version, url, length, signature, notes, when):
    notes_html = "<p>" + html.escape(notes) + "</p>" if notes else ""
    return (
        "    <item>\n"
        f"      <title>{html.escape(settings['AppName'])} {version}</title>\n"
        f"      <pubDate>{when}</pubDate>\n"
        f"      <sparkle:version>{version}</sparkle:version>\n"
        f"      <sparkle:minimumSystemVersion>{settings['MinWindows']}</sparkle:minimumSystemVersion>\n"
        f"      <description><![CDATA[{notes_html}]]></description>\n"
        f'      <enclosure url="{html.escape(url)}" sparkle:os="windows-x64" length="{length}" '
        f'type="application/octet-stream" sparkle:edSignature="{signature}" '
        'sparkle:installerArguments="/SILENT /SP- /NOCANCEL /SUPPRESSMSGBOXES /UPDATE=1" />\n'
        "    </item>\n"
    )


def previous_items(path, version):
    """Older <item> blocks, verbatim, without any for the version being written."""
    if not path or not os.path.exists(path) or os.path.getsize(path) == 0:
        return []
    text = open(path, encoding="utf-8").read()
    ET.fromstring(text)  # refuses a malformed feed
    items = re.findall(r"    <item>\n.*?    </item>\n", text, re.S)
    return [i for i in items if f"<sparkle:version>{version}</sparkle:version>" not in i]


def self_test():
    """RFC 8032 section 7.1, tests 1 and 2."""
    seed = bytes.fromhex("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60")
    assert public_key(seed).hex() == "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a"
    assert sign(seed, lambda: iter([b""])).hex() == (
        "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b")
    seed = bytes.fromhex("4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb")
    assert public_key(seed).hex() == "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c"
    assert sign(seed, lambda: iter([b"\x72"])).hex() == (
        "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00")
    print("make_appcast_windows: Ed25519 self-test ok")


def main():
    if sys.argv[1:] == ["--self-test"]:
        return self_test()
    ap = argparse.ArgumentParser()
    ap.add_argument("--installer", required=True)
    ap.add_argument("--version", required=True)
    ap.add_argument("--tag", required=True)
    ap.add_argument("--previous")
    ap.add_argument("--notes", default="")
    ap.add_argument("--out", required=True)
    args = ap.parse_args()
    if not re.fullmatch(r"\d+\.\d+\.\d+", args.version):
        sys.exit(f"version must be X.Y.Z, got {args.version}")

    settings = release_settings()
    secret = os.environ.get("SPARKLE_ED_PRIVATE_KEY", "").strip()
    if not secret:
        sys.exit("SPARKLE_ED_PRIVATE_KEY is not set")
    seed = base64.b64decode(secret)
    if len(seed) != 32:
        sys.exit(f"the key decodes to {len(seed)} bytes; expected the 32-byte seed from generate_keys -x")
    if base64.b64encode(public_key(seed)).decode() != settings["UpdateKey"]:
        sys.exit("the private key does not belong to UpdateKey in release.psd1")

    signature = base64.b64encode(sign(seed, chunks(args.installer))).decode()
    repo = settings["AppUrl"].rstrip("/")
    url = f"{repo}/releases/download/{args.tag}/{os.path.basename(args.installer)}"
    when = datetime.datetime.now(datetime.timezone.utc).strftime("%a, %d %b %Y %H:%M:%S +0000")
    items = [item_xml(settings, args.version, url, os.path.getsize(args.installer), signature, args.notes, when)]
    items += previous_items(args.previous, args.version)[: KEEP - 1]
    feed = (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        f'<rss version="2.0" xmlns:sparkle="{SPARKLE}">\n'
        "  <channel>\n"
        f"    <title>{html.escape(settings['AppName'])} for Windows</title>\n"
        f"    <link>{html.escape(settings['FeedUrl'])}</link>\n"
        + "".join(items) +
        "  </channel>\n</rss>\n"
    )
    ET.fromstring(feed)
    with open(args.out, "w", encoding="utf-8", newline="\n") as f:
        f.write(feed)
    print(f"{args.out}: {args.version}, {len(items)} item(s), signature {signature[:16]}…")


if __name__ == "__main__":
    main()
