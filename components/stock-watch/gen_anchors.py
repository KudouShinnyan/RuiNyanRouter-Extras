#!/usr/bin/env python3
# gen_anchors.py：把 Mozilla CA bundle（PEM，curl.se 的 cacert.pem）
# 转成 BearSSL trust anchors 头文件 anchors.h。
# 用法: gen_anchors.py <cacert.pem> <anchors.h>
# 只用标准库手解 DER：取每个根证书的 subject DN 原始字节 +
# SPKI 公钥（RSA 的 n/e、EC 的曲线+点）。BearSSL 不支持的公钥类型
# （Ed25519、RSA-PSS 等少数根）跳过并在 stderr 明说个数，
# 这类根签发的链会校验失败（见 README 边界说明）。
import base64
import re
import sys

EC_CURVES = {
    (1, 2, 840, 10045, 3, 1, 7): "BR_EC_secp256r1",
    (1, 3, 132, 0, 34): "BR_EC_secp384r1",
    (1, 3, 132, 0, 35): "BR_EC_secp521r1",
}
OID_RSA = (1, 2, 840, 113549, 1, 1, 1)
OID_EC = (1, 2, 840, 10045, 2, 1)


def read_tlv(buf, pos):
    """返回 (tag, content_start, content_end, next_pos)。只处理单字节 tag。"""
    tag = buf[pos]
    pos += 1
    if tag & 0x1F == 0x1F:
        raise ValueError("multi-byte tag")
    first = buf[pos]
    pos += 1
    if first & 0x80:
        n = first & 0x7F
        if n == 0 or n > 4:
            raise ValueError("bad length")
        length = int.from_bytes(buf[pos:pos + n], "big")
        pos += n
    else:
        length = first
    return tag, pos, pos + length, pos + length


def children(buf, start, end):
    """迭代一层子 TLV，产出 (tag, tlv_start, content_start, content_end)。"""
    pos = start
    while pos < end:
        tag, cs, ce, nxt = read_tlv(buf, pos)
        yield tag, pos, cs, ce
        pos = nxt


def parse_oid(buf, start, end):
    vals = [buf[start] // 40, buf[start] % 40]
    acc = 0
    for b in buf[start + 1:end]:
        acc = (acc << 7) | (b & 0x7F)
        if not b & 0x80:
            vals.append(acc)
            acc = 0
    return tuple(vals)


def strip_int(buf, start, end):
    while end - start > 1 and buf[start] == 0:
        start += 1
    return buf[start:end]


def parse_cert(der):
    """返回 (dn_bytes, kind, key...) 或 None（不支持的公钥类型）。"""
    tag, cs, ce, _ = read_tlv(der, 0)
    if tag != 0x30:
        raise ValueError("cert not SEQ")
    tbs = next(children(der, cs, ce))
    if tbs[0] != 0x30:
        raise ValueError("tbs not SEQ")
    fields = list(children(der, tbs[2], tbs[3]))
    i = 0
    if fields[0][0] == 0xA0:  # [0] version
        i = 1
    # serial, signature, issuer, validity, subject, spki
    subject = fields[i + 4]
    dn = der[subject[1]:subject[3]]
    spki = fields[i + 5]
    spki_fields = list(children(der, spki[2], spki[3]))
    alg_fields = list(children(der, spki_fields[0][2], spki_fields[0][3]))
    oid = parse_oid(der, alg_fields[0][2], alg_fields[0][3])
    bitstr = spki_fields[1]
    if der[bitstr[2]] != 0:
        raise ValueError("spki bitstring unused bits")
    key = der[bitstr[2] + 1:bitstr[3]]
    if oid == OID_RSA:
        tag, kcs, kce, _ = read_tlv(key, 0)
        nums = list(children(key, kcs, kce))
        n = strip_int(key, nums[0][2], nums[0][3])
        e = strip_int(key, nums[1][2], nums[1][3])
        return dn, "RSA", n, e
    if oid == OID_EC:
        if len(alg_fields) < 2 or alg_fields[1][0] != 0x06:
            return None
        curve_oid = parse_oid(der, alg_fields[1][2], alg_fields[1][3])
        curve = EC_CURVES.get(curve_oid)
        if curve is None:
            return None
        return dn, "EC", curve, key
    return None


def fmt_bytes(name, data):
    lines = ["static const unsigned char %s[] = {" % name]
    for i in range(0, len(data), 12):
        chunk = ", ".join("0x%02X" % b for b in data[i:i + 12])
        lines.append("\t" + chunk + ("," if i + 12 < len(data) else ""))
    lines.append("};\n")
    return "\n".join(lines)


def main():
    if len(sys.argv) != 3:
        print(__doc__, file=sys.stderr)
        return 2
    pem = open(sys.argv[1], "rb").read().decode("ascii", "ignore")
    blocks = re.findall(
        r"-----BEGIN CERTIFICATE-----(.+?)-----END CERTIFICATE-----",
        pem, re.S)
    anchors = []
    skipped = 0
    for block in blocks:
        der = base64.b64decode(re.sub(r"[^A-Za-z0-9+/=]", "", block))
        try:
            parsed = parse_cert(der)
        except Exception as exc:  # 单张坏证书不拖垮整包，明说跳过
            print("gen_anchors: 跳过解析失败的证书: %s" % exc, file=sys.stderr)
            parsed = None
        if parsed is None:
            skipped += 1
            continue
        anchors.append(parsed)
    if len(anchors) < 50:
        print("gen_anchors: anchors 太少（%d），bundle 可能坏了" % len(anchors),
              file=sys.stderr)
        return 1
    out = []
    out.append("/* 由 gen_anchors.py 从 Mozilla CA bundle 生成，勿手改。")
    out.append(" * 共 %d 个 trust anchors（跳过 %d 个 BearSSL 不支持的公钥类型）。 */"
               % (len(anchors), skipped))
    for i, a in enumerate(anchors):
        out.append(fmt_bytes("TA%d_DN" % i, a[0]))
        if a[1] == "RSA":
            out.append(fmt_bytes("TA%d_RSA_N" % i, a[2]))
            out.append(fmt_bytes("TA%d_RSA_E" % i, a[3]))
        else:
            out.append(fmt_bytes("TA%d_EC_Q" % i, a[3]))
    out.append("static const br_x509_trust_anchor TAs[] = {")
    for i, a in enumerate(anchors):
        out.append("\t{")
        out.append("\t\t{ (unsigned char *)TA%d_DN, sizeof TA%d_DN }," % (i, i))
        out.append("\t\tBR_X509_TA_CA,")
        out.append("\t\t{")
        if a[1] == "RSA":
            out.append("\t\t\tBR_KEYTYPE_RSA,")
            out.append("\t\t\t{ .rsa = {")
            out.append("\t\t\t\t(unsigned char *)TA%d_RSA_N, sizeof TA%d_RSA_N," % (i, i))
            out.append("\t\t\t\t(unsigned char *)TA%d_RSA_E, sizeof TA%d_RSA_E," % (i, i))
            out.append("\t\t\t} }")
        else:
            out.append("\t\t\tBR_KEYTYPE_EC,")
            out.append("\t\t\t{ .ec = {")
            out.append("\t\t\t\t%s," % a[2])
            out.append("\t\t\t\t(unsigned char *)TA%d_EC_Q, sizeof TA%d_EC_Q," % (i, i))
            out.append("\t\t\t} }")
        out.append("\t\t}")
        out.append("\t},")
    out.append("};\n")
    out.append("#define TAs_NUM   %d" % len(anchors))
    with open(sys.argv[2], "w") as f:
        f.write("\n".join(out) + "\n")
    print("gen_anchors: %d anchors（跳过 %d）-> %s"
          % (len(anchors), skipped, sys.argv[2]), file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
