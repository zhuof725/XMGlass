#!/usr/bin/env python3
"""
scan_ipa.py — 离线扫描喜马拉雅 IPA，找 UI / 实验开关的候选字符串。

用途：在 Mac（或任何有 Python 3 的机器）上，对自己合法持有的 IPA 做静态检查，
回答三个问题：
  1. 这个包是不是 FairPlay 加密的（加密包抽不出可读字符串，需要先解密）；
  2. 二进制里有没有玻璃 / Duo / 实验开关相关的类名、方法名、配置 key；
  3. 每个候选出现在什么上下文里。

用法：
  python3 scan_ipa.py Ximalaya.ipa
  python3 scan_ipa.py Payload/Ximalaya.app --out report.txt --top 200
  python3 scan_ipa.py Ximalaya.ipa --grep clicfg_

注意：不做任何修改，只读。
"""

import argparse
import os
import plistlib
import re
import struct
import sys
import zipfile
from collections import defaultdict

MH_MAGIC = 0xFEEDFACE
MH_MAGIC_64 = 0xFEEDFACF
FAT_MAGIC = 0xCAFEBABE
FAT_CIGAM = 0xBEBAFECA

LC_ENCRYPTION_INFO = 0x21
LC_ENCRYPTION_INFO_64 = 0x2C
LC_BUILD_VERSION = 0x32
LC_VERSION_MIN_IPHONEOS = 0x25

TIERS = {
    "high": ["glass", "liquid", "redesign", "ios26", "ios27", "duo", "foldable"],
    "medium": ["expt", "abtest", "ab_test", "experiment", "blur", "translucen",
               "vibran", "tabbar", "tab_bar", "navbar", "nav_bar", "appearance",
               "theme", "skin", "featureflag", "feature_flag"],
    "weak": ["config", "switch", "enable", "ui_", "layout", "setting"],
}

SYMBOL_HINTS = ["glass", "liquid", "duo", "redesign", "theme", "skin",
                "tabbar", "navbar", "appearance", "blur"]

PRINTABLE = re.compile(rb"[\x20-\x7e]{5,}")


def tier_of(text):
    low = text.lower()
    for name in ("high", "medium", "weak"):
        for token in TIERS[name]:
            if token in low:
                return name
    return None


def parse_macho(data, offset=0):
    """返回 (is64, cryptid, sdk, minos)；解析失败返回 None。"""
    if len(data) < offset + 28:
        return None
    magic = struct.unpack_from("<I", data, offset)[0]
    if magic not in (MH_MAGIC, MH_MAGIC_64):
        return None
    is64 = magic == MH_MAGIC_64
    header_size = 32 if is64 else 28
    ncmds, sizeofcmds = struct.unpack_from("<II", data, offset + 16)
    cursor = offset + header_size

    cryptid = 0
    sdk = None
    minos = None
    for _ in range(ncmds):
        if cursor + 8 > len(data):
            break
        cmd, cmdsize = struct.unpack_from("<II", data, cursor)
        if cmdsize < 8:
            break
        if cmd in (LC_ENCRYPTION_INFO, LC_ENCRYPTION_INFO_64) and cursor + 20 <= len(data):
            cryptid = struct.unpack_from("<I", data, cursor + 16)[0]
        elif cmd == LC_BUILD_VERSION and cursor + 20 <= len(data):
            minos_raw, sdk_raw = struct.unpack_from("<II", data, cursor + 12)
            minos = f"{minos_raw >> 16}.{(minos_raw >> 8) & 0xff}"
            sdk = f"{sdk_raw >> 16}.{(sdk_raw >> 8) & 0xff}"
        elif cmd == LC_VERSION_MIN_IPHONEOS and cursor + 16 <= len(data):
            raw = struct.unpack_from("<I", data, cursor + 8)[0]
            minos = f"{raw >> 16}.{(raw >> 8) & 0xff}"
        cursor += cmdsize
    return is64, cryptid, sdk, minos


def iter_macho_slices(data):
    """fat 包里逐个 slice 返回 (offset, size, arch)；thin 包返回自身。"""
    if len(data) < 8:
        return []
    magic = struct.unpack_from(">I", data, 0)[0]
    if magic == FAT_MAGIC:
        count = struct.unpack_from(">I", data, 4)[0]
        slices = []
        for i in range(count):
            base = 8 + i * 20
            if base + 20 > len(data):
                break
            cpu, _sub, off, size, _align = struct.unpack_from(">IIIII", data, base)
            slices.append((off, size, cpu))
        return slices
    magic_le = struct.unpack_from("<I", data, 0)[0]
    if magic_le in (MH_MAGIC, MH_MAGIC_64):
        return [(0, len(data), 0)]
    return []


def extract_strings(data, start, size):
    end = min(len(data), start + size)
    for match in PRINTABLE.finditer(data, start, end):
        raw = match.group()
        yield match.start(), raw.decode("ascii", "replace")


def context_around(data, offset, radius=56):
    start = max(0, offset - radius)
    end = min(len(data), offset + radius)
    chunk = data[start:end]
    return "".join(chr(b) if 0x20 <= b < 0x7F else "." for b in chunk)


def load_info_plist(app_dir):
    path = os.path.join(app_dir, "Info.plist")
    if not os.path.exists(path):
        return {}
    try:
        with open(path, "rb") as handle:
            return plistlib.load(handle)
    except Exception:
        return {}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("target", help="IPA 路径，或 Payload/XXX.app 目录")
    parser.add_argument("--out", default=None, help="报告输出路径")
    parser.add_argument("--top", type=int, default=120, help="最多展示多少条候选")
    parser.add_argument("--grep", default=None, help="额外搜索任意子串")
    parser.add_argument("--max-scan-mb", type=int, default=200,
                        help="单个二进制最多扫描多少 MB（默认 200）")
    args = parser.parse_args()

    tmp_dir = None
    app_dir = None
    if os.path.isdir(args.target):
        app_dir = args.target
    else:
        tmp_dir = os.path.join("/tmp", "xmglass_ipa_%d" % os.getpid())
        os.makedirs(tmp_dir, exist_ok=True)
        with zipfile.ZipFile(args.target) as archive:
            archive.extractall(tmp_dir)
        payload = os.path.join(tmp_dir, "Payload")
        candidates = [d for d in os.listdir(payload) if d.endswith(".app")] \
            if os.path.isdir(payload) else []
        if not candidates:
            print("IPA 里没找到 Payload/*.app", file=sys.stderr)
            return 1
        app_dir = os.path.join(payload, candidates[0])

    info = load_info_plist(app_dir)
    bundle_id = info.get("CFBundleIdentifier", "?")
    version = info.get("CFBundleShortVersionString", "?")
    build = info.get("CFBundleVersion", "?")
    minimum = info.get("MinimumOSVersion", "?")
    compat = info.get("UIDesignRequiresCompatibility", None)
    executable = info.get("CFBundleExecutable")
    if not executable:
        print("Info.plist 里没有 CFBundleExecutable", file=sys.stderr)
        return 1

    binary_path = os.path.join(app_dir, executable)
    with open(binary_path, "rb") as handle:
        data = handle.read()

    limit = args.max_scan_mb * 1024 * 1024
    slices = iter_macho_slices(data)
    if not slices:
        print("不是 Mach-O / fat 二进制", file=sys.stderr)
        return 1

    lines = []
    def emit(text=""):
        lines.append(text)
        print(text)

    emit("== 包信息 ==")
    emit(f"Bundle ID     : {bundle_id}")
    emit(f"版本          : {version} ({build})")
    emit(f"最低 iOS      : {minimum}")
    emit(f"可执行文件    : {binary_path}  ({len(data)/1024/1024:.1f} MB)")
    if compat:
        emit(f"UIDesignRequiresCompatibility = {compat}  ← 声明了退出 Liquid Glass 兼容模式")
    emit()

    encrypted = False
    sdk_text = "?"
    for offset, size, cpu in slices:
        parsed = parse_macho(data, offset)
        if not parsed:
            continue
        _is64, cryptid, sdk, _minos = parsed
        if cryptid:
            encrypted = True
        if sdk:
            sdk_text = sdk
        emit(f"slice offset=0x{offset:x} size={size/1024/1024:.1f}MB cpu={cpu} cryptid={cryptid} sdk={sdk}")
    emit(f"构建 SDK      : {sdk_text}")
    emit()

    if encrypted:
        emit("⚠️ 这个二进制是 FairPlay 加密的（cryptid != 0），可读字符串大多是壳。")
        emit("   需要先用自己设备上的解密副本（例如 frida-ios-dump / ipatool+越狱机）再扫。")
        emit("   下面的结果仅供参考。")
        emit()

    hits = defaultdict(lambda: {"count": 0, "offsets": [], "tier": None, "context": ""})
    symbol_hits = defaultdict(int)
    grep = args.grep.lower() if args.grep else None

    for offset, size, _cpu in slices:
        for file_offset, text in extract_strings(data, offset, min(size, limit)):
            tier = tier_of(text)
            matched = tier is not None or (grep and grep in text.lower())
            if not matched:
                continue
            entry = hits[text]
            entry["count"] += 1
            if len(entry["offsets"]) < 3:
                entry["offsets"].append(file_offset)
                entry["context"] = context_around(data, file_offset)
            if tier:
                order = {"high": 3, "medium": 2, "weak": 1}
                if not entry["tier"] or order[tier] > order[entry["tier"]]:
                    entry["tier"] = tier

            low = text.lower()
            if re.fullmatch(r"[A-Za-z_][A-Za-z0-9_$]*", text) and any(h in low for h in SYMBOL_HINTS):
                symbol_hits[text] += 1

    order = {"high": 0, "medium": 1, "weak": 2, None: 3}
    ranked = sorted(hits.items(), key=lambda kv: (order[kv[1]["tier"]], -kv[1]["count"], kv[0]))

    emit(f"== 候选字符串（{len(ranked)} 条，显示前 {args.top}）==")
    shown = 0
    for text, entry in ranked:
        if shown >= args.top:
            emit(f"… 还有 {len(ranked) - shown} 条")
            break
        label = entry["tier"] or "grep"
        trimmed = text if len(text) <= 160 else text[:160] + "…"
        emit(f"[{label}] x{entry['count']}  {trimmed}")
        for off in entry["offsets"]:
            emit(f"      @0x{off:x}  {entry['context']}")
        shown += 1

    emit()
    emit(f"== 类名 / 符号（{len(symbol_hits)} 条）==")
    for name, count in sorted(symbol_hits.items(), key=lambda kv: -kv[1])[:80]:
        emit(f"x{count}  {name}")

    emit()
    emit("== 结论怎么读 ==")
    emit("· 出现 clicfg_ / expt / abtest 这类 key，说明有服务端实验开关，值得回到 App 里搜同名 key；")
    emit("· 出现 Glass / LiquidGlass / Duo 类名，说明二进制里有对应实现，开关可能存在；")
    emit("· 只有 UIDesignRequiresCompatibility 而没有实现类，说明它只是关掉了系统玻璃，没有自己的玻璃 UI。")

    if args.out:
        with open(args.out, "w", encoding="utf-8") as handle:
            handle.write("\n".join(lines))
        print(f"\n报告已写入 {args.out}")

    if tmp_dir:
        import shutil
        shutil.rmtree(tmp_dir, ignore_errors=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
