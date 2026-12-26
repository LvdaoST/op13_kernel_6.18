#!/usr/bin/env python3
#
#  manager-apk.py —— 管理器 APK 工具（BakaSU / FinaSU）
#
#  两个子命令：
#    inspect  --apk <apk>
#        打印 APK 的签名证书大小与 SHA256（内核要靠这两个值认管理器）
#        输出：SIZE=0x0377 / SHA256=xxxx...
#
#    reversion --in <apk> --out <apk> --version-name <name>
#        [--keystore <jks> --keystore-pass <pw> --key-alias <alias> --key-pass <pw>]
#        把 APK 的 versionName 换成指定字符串，然后重新签名。
#
#  为什么需要它：
#    管理器首页显示的是 APK 自己的 versionName/versionCode。想"整活"改成
#    自定义字符串，只能改 APK 再重签。而重签之后签名变了，内核里写死的
#    BakaSU 签名就对不上，所以编译脚本会把新的 SIZE/SHA256 传给内核
#    （KSU_EXPECTED_SIZE / KSU_EXPECTED_HASH）。
#
#  依赖：python3（内置 zipfile/struct/hashlib 足够）+ apksigner/zipalign（系统包）
#

import argparse
import hashlib
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import zipfile


def u32(buf, off):
    return struct.unpack_from("<I", buf, off)[0]


def u16(buf, off):
    return struct.unpack_from("<H", buf, off)[0]


def u64(buf, off):
    return struct.unpack_from("<Q", buf, off)[0]


def read_signing_block(path):
    """返回 {block_id: payload}，读不到返回 {}。"""
    with open(path, "rb") as fh:
        data = fh.read()
    idx = data.rfind(b"APK Sig Block 42")
    if idx < 8:
        return {}, data
    size2 = u64(data, idx - 8)
    start = idx + 8 - size2
    if start < 0 or start + 8 > idx:
        return {}, data
    pos = start + 8
    blocks = {}
    while pos < idx - 8:
        length = u64(data, pos)
        block_id = u32(data, pos + 8)
        blocks[block_id] = data[pos + 12:pos + 8 + length]
        pos += 8 + length
    return blocks, data


def cert_from_v2(payload):
    """从 APK Signature Scheme v2 块里取第一张证书（DER）。"""
    def u32_at(buf, off):
        return struct.unpack_from("<I", buf, off)[0]

    def lp(buf, off):
        n = u32_at(buf, off)
        return buf[off + 4:off + 4 + n], off + 4 + n

    # 结构：signers_len | signers
    signers, _ = lp(payload, 0)
    # signer：signed_data_len | signed_data | signatures | public_key
    signer, _ = lp(signers, 0)
    signed, _ = lp(signer, 0)
    # signed_data：digests_len | digests | certs_len | certs | attrs_len | attrs
    pos = 0
    _, pos = lp(signed, pos)
    certs, pos = lp(signed, pos)
    cert, _ = lp(certs, 0)
    return cert


def inspect_apk(path):
    blocks, _ = read_signing_block(path)
    # 内核 apk_sign.c 只接受 v2 块和 verity 填充块，多一个块就整包判无效。
    extra = set(blocks) - {0x7109871A, 0x42726577}
    if extra:
        raise ValueError(
            "APK 签名块含内核不认识的 ID：%s（内核会判为非法签名）"
            % ", ".join("0x%08x" % b for b in sorted(extra))
        )
    payload = blocks.get(0x7109871A)  # APK Signature Scheme v2
    if payload is None:
        return None
    try:
        cert = cert_from_v2(payload)
    except Exception:
        return None
    return len(cert), hashlib.sha256(cert).hexdigest()


def find_dex_string(data, target):
    """在 dex 的 string_ids 里找完全等于 target 的字符串，返回位置列表。"""
    if len(data) < 112 or data[:4] != b"dex\n":
        return []
    count = u32(data, 56)
    base = u32(data, 60)
    hits = []
    for i in range(count):
        off = u32(data, base + 4 * i)
        pos = off
        # 跳过 uleb128 长度
        while pos < len(data) and (data[pos] & 0x80):
            pos += 1
        pos += 1
        end = data.find(b"\x00", pos)
        if end < 0:
            continue
        try:
            text = data[pos:end].decode("utf-8")
        except UnicodeDecodeError:
            continue
        if text == target:
            hits.append((pos, end))
    return hits


def patch_dex_version(data, old, new):
    """把 dex 里等于 old 的字符串换成 new（必须等长），并重算校验和/签名。"""
    hits = find_dex_string(data, old)
    if not hits:
        return data, 0
    if len(old.encode()) != len(new.encode()):
        raise ValueError("versionName 必须与原始字符串等长（%d 字节）" % len(old.encode()))
    buf = bytearray(data)
    for start, end in hits:
        buf[start:end] = new.encode()
    # dex 头：adler32(12:) 与 sha1(32:)
    import zlib
    struct.pack_into("<I", buf, 32, len(buf))
    buf[12:32] = hashlib.sha1(bytes(buf[32:])).digest()
    struct.pack_into("<I", buf, 8, zlib.adler32(bytes(buf[12:])) & 0xFFFFFFFF)
    return bytes(buf), len(hits)


def patch_dex_strings(data, pairs):
    """等长替换若干 dex 字符串，一次重算校验和/签名。pairs = [(old, new), ...]"""
    buf = bytearray(data)
    total = 0
    for old, new in pairs:
        if old == new:
            continue
        if len(old.encode()) != len(new.encode()):
            raise ValueError("%r -> %r 长度不同，不能走等长替换" % (old, new))
        hits = find_dex_string(bytes(buf), old)
        for start, end in hits:
            buf[start:end] = new.encode()
        total += len(hits)
    if not total:
        return bytes(buf), 0
    import zlib
    struct.pack_into("<I", buf, 32, len(buf))
    buf[12:32] = hashlib.sha1(bytes(buf[32:])).digest()
    struct.pack_into("<I", buf, 8, zlib.adler32(bytes(buf[12:])) & 0xFFFFFFFF)
    return bytes(buf), total


# 管理器 App 判断「是否官方管理器」的方式：
#   KsuCli.isOfficialSignature() 把 `ksud debug get-sign <apk>` 的输出
#   和下面这个硬编码字符串做 == 比较。
# 重签后签名必然不同，所以这里把它替换成我们自己的签名，提示就不会再出现。
OFFICIAL_SIG_STR = (
    "size: 0x377, hash: "
    "d3469712b6214462764a1d8d3e5cbe1d6819a0b629791b9f4101867821f1df64"
)


def signature_string_from_keystore(ks, ks_pass, alias):
    """按 v2 签名块的格式算出 `size: 0x.., hash: ..`，不用先签一次 APK。"""
    cert = subprocess.run(
        ["keytool", "-exportcert", "-alias", alias, "-keystore", ks,
         "-storepass", ks_pass],
        check=True, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
    ).stdout
    return "size: 0x%x, hash: %s" % (len(cert), hashlib.sha256(cert).hexdigest())


# ---------------------------------------------------------------------------
#  可变长度 versionName
#  ---------------------------------------------------------------------------
#  等长替换最安全，但原始值只有 10 字节（v4.2.0-rc3），想写长一点就得
#  改动字符串长度。dex 字符串表按偏移寻址，直接改长度会让后面全部错位；
#  二进制 manifest 的字符串池同理。所以长值走这条路：
#    1. 用 apktool -r 反编译（-r = 不碰资源，只解 dex/manifest）
#    2. 在 smali 里换掉版本字符串
#    3. apktool 重建
#    4. 重建 AndroidManifest.xml 的字符串池（长度可变，按 4 字节对齐）
#  资源文件一个字节都不动，所以不会触发 aapt 的 Material 资源名问题。


def _read_pool(m):
    """m = 整个二进制 XML。返回 (utf8, strings, pool_end, style_count)。"""
    base = 8
    if u16(m, base) != 0x0001:
        raise ValueError("不是 string pool")
    hsize = u16(m, base + 2)
    size = u32(m, base + 4)
    count = u32(m, base + 8)
    style_count = u32(m, base + 12)
    flags = u32(m, base + 16)
    strings_start = u32(m, base + 20)
    utf8 = bool(flags & 0x100)
    strings = []
    for i in range(count):
        off = u32(m, base + hsize + 4 * i)
        p = base + strings_start + off
        if utf8:
            n = m[p]
            p += 2 if n & 0x80 else 1
            n = m[p]
            if n & 0x80:
                n = ((n & 0x7F) << 8) | m[p + 1]
                p += 2
            else:
                p += 1
            strings.append(m[p:p + n].decode("utf-8"))
        else:
            n = u16(m, p)
            p += 2
            if n & 0x8000:
                n = ((n & 0x7FFF) << 16) | u16(m, p)
                p += 2
            strings.append(m[p:p + 2 * n].decode("utf-16-le"))
    return utf8, strings, base + size, style_count


def _build_pool(utf8, strings):
    def enc(s):
        if utf8:
            raw = s.encode("utf-8")
            if len(raw) > 0x7F:
                raise ValueError("字符串太长（utf8 pool）")
            return bytes([len(raw), len(raw)]) + raw + b"\x00"
        raw = s.encode("utf-16-le")
        n = len(raw) // 2
        if n > 0x7FFF:
            raise ValueError("字符串太长（utf16 pool）")
        return struct.pack("<H", n) + raw + b"\x00\x00"

    blobs = [enc(s) for s in strings]
    hsize = 28
    offsets, cur = [], 0
    for b in blobs:
        offsets.append(cur)
        cur += len(b)
    strings_start = hsize + 4 * len(strings)
    size = strings_start + cur
    pad = (-size) % 4  # chunk 必须 4 字节对齐
    size += pad
    head = struct.pack("<HHI", 0x0001, hsize, size)
    head += struct.pack("<IIIII", len(strings), 0, 0x100 if utf8 else 0,
                        strings_start, 0)
    return head + b"".join(struct.pack("<I", o) for o in offsets) \
        + b"".join(blobs) + b"\x00" * pad


def patch_manifest_any_length(data, old, new):
    """把二进制 manifest 字符串池里等于 old 的条目换成 new（长度可变）。"""
    utf8, strings, pool_end, style_count = _read_pool(data)
    if style_count:
        raise ValueError("manifest 带 style span，暂不支持改长度")
    if old not in strings:
        return data, 0
    n = strings.count(old)
    strings = [new if s == old else s for s in strings]
    pool = _build_pool(utf8, strings)
    out = data[:8] + pool + data[pool_end:]
    out = out[:4] + struct.pack("<I", len(out)) + out[8:]
    return out, n


def patch_kernel_version_display(src, text):
    """把首页「内核驱动版本」那一行改成固定文本。

    该行由 App 拼成 `getFullVersion() + " (" + version + "/" + uapi + ")"`，
    内核返回的 full version 是编译期常量，不改内核就只能改这里。
    这个字段只用于显示，不参与任何功能判断。
    """
    path = os.path.join(src, "smali", "cg2.smali")
    if not os.path.isfile(path):
        return 0
    with open(path, "r", encoding="utf-8") as fh:
        body = fh.read()
    old = "    :cond_6\n    move-object v11, v0\n"
    escaped = text.replace("\\", "\\\\").replace('"', '\\"')
    new = '    :cond_6\n    const-string v0, "%s"\n    move-object v11, v0\n' % escaped
    if body.count(old) != 1:
        return 0
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(body.replace(old, new))
    return 1


def rebuild_dex_with_apktool(apk, replacements, workdir, kernel_version_display=None):
    """用 apktool 只重编 smali（不动资源），返回重建后 APK 里 dex 的字节。

    注意：不能直接把 apktool 的产物当最终 APK——它会把工作目录一起打进去
    （实测 526 个条目膨胀到 8899 个）。这里只取重建后的 classes*.dex。

    replacements: {旧字符串: 新字符串}
    """
    if shutil.which("apktool") is None:
        sys.exit("改长版本名需要 apktool：sudo apt install -y apktool")
    # 必须放在解包目录之外，否则会被当成 APK 内容一起打进去
    builddir = tempfile.mkdtemp(prefix="mgr-apktool-")
    try:
        src = os.path.join(builddir, "apktool-out")
        rebuilt = os.path.join(builddir, "apktool-rebuilt.apk")
        subprocess.run(["apktool", "d", "-r", "-f", "-o", src, apk],
                       check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

        hits = {k: 0 for k in replacements}
        for root, _, files in os.walk(src):
            for f in files:
                if not f.endswith(".smali"):
                    continue
                path = os.path.join(root, f)
                with open(path, "r", encoding="utf-8") as fh:
                    text = fh.read()
                orig = text
                for old, new in replacements.items():
                    target = '"%s"' % old
                    if target in text:
                        hits[old] += text.count(target)
                        text = text.replace(target, '"%s"' % new)
                if text == orig:
                    continue
                with open(path, "w", encoding="utf-8") as fh:
                    fh.write(text)
        missing = [k for k, v in hits.items() if not v]
        if missing:
            sys.exit("smali 里没找到要替换的字符串：%s"
                     % ", ".join(repr(k) for k in missing))

        if kernel_version_display:
            if not patch_kernel_version_display(src, kernel_version_display):
                sys.exit("找不到「内核驱动版本」显示位置（cg2.smali 结构可能变了）")

        subprocess.run(["apktool", "b", "-o", rebuilt, src],
                       check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        dexes = {}
        with zipfile.ZipFile(rebuilt) as zf:
            for name in zf.namelist():
                if re.fullmatch(r"classes\d*\.dex", name):
                    dexes[name] = zf.read(name)
        if not dexes:
            sys.exit("apktool 重建后没有 dex")
        return dexes, sum(hits.values())
    finally:
        shutil.rmtree(builddir, ignore_errors=True)


def read_manifest_version(apk):
    """从 zip 里读 AndroidManifest.xml（二进制）里疑似版本名，仅用于提示。"""
    with zipfile.ZipFile(apk) as zf:
        try:
            blob = zf.read("AndroidManifest.xml")
        except KeyError:
            return None
    # 二进制 manifest 是 UTF-16LE 池；粗提取可打印 ASCII 串
    text = blob.decode("utf-16-le", "ignore")
    cands = re.findall(r"v\d+\.\d+\.\d+[-A-Za-z0-9.]*", text)
    return cands[0] if cands else None


def patch_manifest_version(data, old, new):
    """AndroidManifest.xml 是二进制 XML，字符串池用 UTF-16LE 存。

    等长替换，不动任何偏移，最安全。
    """
    old_u16 = old.encode("utf-16-le")
    new_u16 = new.encode("utf-16-le")
    if len(old_u16) != len(new_u16):
        return data, 0
    n = data.count(old_u16)
    if not n:
        return data, 0
    return data.replace(old_u16, new_u16), n


def ensure_keystore(args, workdir):
    if args.keystore:
        if not (args.keystore_pass and args.key_alias and args.key_pass):
            sys.exit("使用固定 keystore 时，必须同时给 --keystore-pass/--key-alias/--key-pass")
        if not os.path.isfile(args.keystore):
            # 路径给了但文件不存在 → 按给定参数生成一个，之后一直复用
            print("生成新 keystore：%s" % args.keystore)
            os.makedirs(os.path.dirname(os.path.abspath(args.keystore)), exist_ok=True)
            subprocess.run(
                ["keytool", "-genkeypair", "-alias", args.key_alias, "-keyalg", "RSA",
                 "-keysize", "2048", "-validity", "10000",
                 "-storepass", args.keystore_pass, "-keypass", args.key_pass,
                 "-dname", "CN=OnePlus13 Kernel", "-keystore", args.keystore],
                check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            )
        return args.keystore, args.keystore_pass, args.key_alias, args.key_pass

    ks = os.path.join(workdir, "temp.jks")
    pw = "android"
    subprocess.run(
        ["keytool", "-genkeypair", "-alias", "key0", "-keyalg", "RSA",
         "-keysize", "2048", "-validity", "10000",
         "-storepass", pw, "-keypass", pw,
         "-dname", "CN=OnePlus13 Kernel", "-keystore", ks],
        check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    return ks, pw, "key0", pw


def cmd_inspect(args):
    try:
        info = inspect_apk(args.apk)
    except ValueError as exc:
        sys.exit(str(exc))
    if not info:
        sys.exit("读不出 v2 签名（APK 可能只有 v3 签名）")
    size, sha = info
    print("SIZE=0x%04x" % size)
    print("SHA256=%s" % sha)
    return 0


def cmd_repack(args):
    """只改显示内容、保留原签名身份（走 apktool 重编 dex，不重新签名）。

    用于给「内核里已内置官方签名、不能动内核」的机器做定制包：
    签名必须保持官方，否则内核不认；所以这里只替换 dex，
    签名由调用方用同一份 keystore 重签，或干脆复用官方签名身份。
    """
    if not os.path.isfile(args.input):
        sys.exit("找不到输入 APK：%s" % args.input)
    if shutil.which("apktool") is None:
        sys.exit("需要 apktool：sudo apt install -y apktool")

    workdir = tempfile.mkdtemp(prefix="mgr-repack-")
    try:
        with zipfile.ZipFile(args.input) as zf:
            zf.extractall(workdir)
        dexes, hits = rebuild_dex_with_apktool(
            args.input, {}, workdir, kernel_version_display=args.kernel_version)
        print("apktool 重建完成（smali 替换 %d 处）" % hits)
        for name, data in dexes.items():
            with open(os.path.join(workdir, name), "wb") as fh:
                fh.write(data)

        raw = os.path.join(workdir, "raw.apk")
        aligned = os.path.join(workdir, "aligned.apk")
        with zipfile.ZipFile(raw, "w", zipfile.ZIP_DEFLATED) as zf:
            for root, _, files in os.walk(workdir):
                for f in files:
                    full = os.path.join(root, f)
                    rel = os.path.relpath(full, workdir).replace(os.sep, "/")
                    if rel in ("raw.apk", "aligned.apk"):
                        continue
                    comp = zipfile.ZIP_STORED if rel == "resources.arsc" \
                        else zipfile.ZIP_DEFLATED
                    zf.write(full, rel, compress_type=comp)

        align_cmd = None
        for cand in (["-P", "16", "4"], ["-p", "4"]):
            proc = subprocess.run(["zipalign", "-f"] + cand + [raw, aligned],
                                  stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            if proc.returncode == 0:
                align_cmd = cand
                break
        if align_cmd is None:
            sys.exit("zipalign 失败")
        print("zipalign: %s" % " ".join(align_cmd))

        subprocess.run(
            ["apksigner", "sign",
             "--ks", args.keystore, "--ks-pass", "pass:" + args.keystore_pass,
             "--ks-key-alias", args.key_alias, "--key-pass", "pass:" + args.key_pass,
             "--v1-signing-enabled", "false",
             "--v2-signing-enabled", "true",
             "--v3-signing-enabled", "false",
             "--out", args.output, aligned],
            check=True,
        )
        for junk in (args.output + ".idsig",):
            if os.path.exists(junk):
                os.remove(junk)
        info = inspect_apk(args.output)
        if not info:
            sys.exit("重新签名后读不出 v2 签名")
        print("SIZE=0x%04x" % info[0])
        print("SHA256=%s" % info[1])
        return 0
    finally:
        shutil.rmtree(workdir, ignore_errors=True)


def cmd_reversion(args):
    if not os.path.isfile(args.input):
        sys.exit("找不到输入 APK：%s" % args.input)
    for tool in ("apksigner", "zipalign"):
        if shutil.which(tool) is None:
            sys.exit("缺少 %s，先 sudo apt install -y apksigner zipalign" % tool)

    old = read_manifest_version(args.input)
    if not old:
        sys.exit("读不出原 versionName（APK 结构异常？）")

    new = args.version_name
    # 比原始短 → 用空格补齐，走最安全的等长路径（dex 字节数不变）。
    if len(new.encode()) < len(old.encode()):
        new = new + " " * (len(old) - len(new))

    variable_length = len(old.encode()) != len(new.encode())

    workdir = tempfile.mkdtemp(prefix="mgr-")
    try:
        # 先把签名密钥准备好：后面要把「官方签名」基准串换成它。
        ks, ks_pass, alias, key_pass = ensure_keystore(args, workdir)
        our_sig = signature_string_from_keystore(ks, ks_pass, alias)
        manager = getattr(args, "manager", "bakasu")
        patch_official = manager == "bakasu"
        if patch_official and len(our_sig) != len(OFFICIAL_SIG_STR):
            sys.exit("签名串长度异常：%r" % our_sig)

        # 解包原始 APK；长版本名只替换其中的 dex，其余文件保持原样。
        with zipfile.ZipFile(args.input) as zf:
            names = zf.namelist()
            zf.extractall(workdir)

        dex_names = [n for n in names if re.fullmatch(r"classes\d*\.dex", n)]
        dex_data = {}
        dex_has_version = False
        dex_has_official = False
        for name in dex_names:
            path = os.path.join(workdir, name)
            with open(path, "rb") as fh:
                data = fh.read()
            dex_data[name] = data
            if find_dex_string(data, old):
                dex_has_version = True
            if find_dex_string(data, OFFICIAL_SIG_STR):
                dex_has_official = True

        if manager == "bakasu" and not dex_has_version:
            sys.exit("dex 里没找到 versionName 字符串 %r" % old)
        if patch_official and not dex_has_official:
            sys.exit("dex 里没找到官方签名基准串，App 的签名判断逻辑可能变了：%r"
                     % OFFICIAL_SIG_STR)

        total = 0
        replacements = {}
        if variable_length and dex_has_version:
            replacements[old] = new
        if patch_official:
            replacements[OFFICIAL_SIG_STR] = our_sig

        if variable_length and replacements:
            dexes, smali_hits = rebuild_dex_with_apktool(
                args.input, replacements, workdir,
                kernel_version_display=(args.kernel_version or None)
                if manager == "bakasu" else None)
            print("apktool 重建完成（替换 %d 处 smali 字符串）" % smali_hits)
            for name, data in dexes.items():
                with open(os.path.join(workdir, name), "wb") as fh:
                    fh.write(data)
            total = smali_hits
        elif dex_data:
            pairs = []
            if dex_has_version and old != new:
                pairs.append((old, new))
            if patch_official:
                pairs.append((OFFICIAL_SIG_STR, our_sig))
            for name, data in dex_data.items():
                if not pairs:
                    break
                patched, n = patch_dex_strings(data, pairs)
                if n:
                    with open(os.path.join(workdir, name), "wb") as fh:
                        fh.write(patched)
                    total += n

        mpath = os.path.join(workdir, "AndroidManifest.xml")
        manifest_hits = 0
        if os.path.isfile(mpath):
            with open(mpath, "rb") as fh:
                mdata = fh.read()
            if variable_length:
                mdata2, mn = patch_manifest_any_length(mdata, old, new)
            else:
                mdata2, mn = patch_manifest_version(mdata, old, new)
            if mn:
                with open(mpath, "wb") as fh:
                    fh.write(mdata2)
                print("patched manifest string(s): %d" % mn)
                manifest_hits = mn
        if not manifest_hits:
            sys.exit("AndroidManifest.xml 里没找到 versionName 字符串 %r" % old)

        # 重新打包：resources.arsc 必须存储(不压缩)，否则 Android 12+ 拒绝安装
        raw = os.path.join(workdir, "raw.apk")
        aligned = os.path.join(workdir, "aligned.apk")
        with zipfile.ZipFile(raw, "w", zipfile.ZIP_DEFLATED) as zf:
            for root, _, files in os.walk(workdir):
                for f in files:
                    full = os.path.join(root, f)
                    rel = os.path.relpath(full, workdir)
                    if rel in ("raw.apk", "aligned.apk"):
                        continue
                    rel_posix = rel.replace(os.sep, "/")
                    if rel_posix == "resources.arsc":
                        zf.write(full, rel_posix, compress_type=zipfile.ZIP_STORED)
                    else:
                        zf.write(full, rel_posix, compress_type=zipfile.ZIP_DEFLATED)

        # .so 按页对齐：新版 zipalign 用 -P 16（16 KB 页），旧版只有 -p（4 KB）。
        # OnePlus 13 是 4 KB 页，-p 就够；这里优先用 -P 16 以便兼容未来。
        align_cmd = None
        for cand in (["-P", "16", "4"], ["-p", "4"]):
            proc = subprocess.run(["zipalign", "-f"] + cand + [raw, aligned],
                                  stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            if proc.returncode == 0:
                align_cmd = cand
                break
        if align_cmd is None:
            sys.exit("zipalign 失败（对齐 .so 时出错）")
        print("zipalign: %s" % " ".join(align_cmd))

        # 关键：内核的 apk_sign.c 只认 v2 块（0x7109871a）和 verity 填充块
        # （0x42726577），遇到任何其它块都会 goto invalid：
        #   "} else if (id != 0x42726577u) { goto invalid; }"
        # apksigner 默认会额外写入 v3 块（0xf05368c0），内核因此判定签名无效
        # （表现为 is_manager: 0，管理器提示未安装/未获得权限）。
        # 所以这里必须 v1=false、v2=true、v3=false，与官方 CI 产物保持一致。
        subprocess.run(
            ["apksigner", "sign",
             "--ks", ks, "--ks-pass", "pass:" + ks_pass,
             "--ks-key-alias", alias, "--key-pass", "pass:" + key_pass,
             "--v1-signing-enabled", "false",
             "--v2-signing-enabled", "true",
             "--v3-signing-enabled", "false",
             "--out", args.output, aligned],
            check=True,
        )
        # 清理 apksigner 生成的 .idsig 附属文件
        for junk in (args.output + ".idsig",):
            if os.path.exists(junk):
                os.remove(junk)
        info = inspect_apk(args.output)
        if not info:
            sys.exit("重新签名后读不出 v2 签名")
        if variable_length:
            print("patched versionName (variable length): %r -> %r" % (old, new))
        else:
            print("patched %d dex string(s): %r -> %r" % (total, old, new))
        print("SIZE=0x%04x" % info[0])
        print("SHA256=%s" % info[1])
        return 0
    finally:
        shutil.rmtree(workdir, ignore_errors=True)


def main():
    ap = argparse.ArgumentParser(description="管理器 APK 工具（BakaSU / FinaSU）")
    sub = ap.add_subparsers(dest="cmd", required=True)

    p1 = sub.add_parser("inspect")
    p1.add_argument("--apk", required=True)
    p1.set_defaults(func=cmd_inspect)

    p2 = sub.add_parser("reversion")
    p2.add_argument("--in", dest="input", required=True)
    p2.add_argument("--out", dest="output", required=True)
    p2.add_argument("--version-name", required=True)
    p2.add_argument("--keystore", default="")
    p2.add_argument("--keystore-pass", default="")
    p2.add_argument("--key-alias", default="")
    p2.add_argument("--key-pass", default="")
    p2.add_argument("--manager", default="bakasu", choices=("bakasu", "finasu"),
                    help="管理器类型；BakaSU 需要替换官方签名基准串，FinaSU 不需要")
    p2.add_argument("--kernel-version", default="",
                    help="可选：把首页「内核驱动版本」改成这个文本")
    p2.set_defaults(func=cmd_reversion)

    p3 = sub.add_parser("repack")
    p3.add_argument("--in", dest="input", required=True)
    p3.add_argument("--out", dest="output", required=True)
    p3.add_argument("--kernel-version", required=True,
                    help="首页「内核驱动版本」那一行显示的文本")
    p3.add_argument("--keystore", required=True)
    p3.add_argument("--keystore-pass", required=True)
    p3.add_argument("--key-alias", required=True)
    p3.add_argument("--key-pass", required=True)
    p3.set_defaults(func=cmd_repack)

    args = ap.parse_args()
    sys.exit(args.func(args))


if __name__ == "__main__":
    main()
