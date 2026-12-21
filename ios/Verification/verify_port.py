#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
MapArtEngine.swift 移植的 Python 等价验证（本机无 Swift 工具链时的弱验证）。

做四件事：
1. 静态核对 Swift 源码：关键常量、API 名、中文报错文案与 Java 版对照、
   无 UI 依赖、括号配平。
2. 关键原语镜像实现并验证：CRC32C（已知向量）、纯 Swift SHA-256 回退
   的常量与算法镜像、纯 Swift inflate 回退的算法镜像（对 zlib 原始
   DEFLATE 流与 prototype-db 真实块）、stored-block 编码。
3. 引擎逻辑等价镜像（scan/import/estimate/自校验/回滚，逐项照
   Java/Swift 版）：复制 prototype-db 到临时副本（大表硬链接），跑
   4x4/5bit/平滑石头背板 mapart:海报1、撞名、2x2 无背板、
   2x2/4bit 石英，独立回读校验像素/模板/中心/MANIFEST/
   原有记录聚合哈希不变；再跑合成小库（去重/复用/取消/
   MANIFEST padding+分片/.log seq 基线/超长模板名/
   孤儿表与旧日志忽略）。
   压缩用 zlib level 9 原始 DEFLATE（与 Java Deflater(9, nowrap)
   同口径）；测试图与 EngineTestMain.swift 的 makeTiles 逐像素一致，
   与安卓 AWT 测试图不同，增量与安卓 26,259 只应同量级。
4. 源 prototype-db 前后快照一致（只读，不动本体）。

用法：python3 verify_port.py [prototype-db/db 路径]
"""
import hashlib
import os
import random
import re
import shutil
import struct
import sys
import zlib
from pathlib import Path

CHECKS = 0


def check(cond, msg):
    global CHECKS
    CHECKS += 1
    if not cond:
        raise AssertionError("校验失败：" + msg)
    print("  PASS " + msg)


# ================= 基础原语（镜像 Swift/Java） =================

CRC_TABLE = []
for _i in range(256):
    _crc = _i
    for _ in range(8):
        _crc = (_crc >> 1) ^ (0x82F63B78 if _crc & 1 else 0)
    CRC_TABLE.append(_crc)


def crc32c_raw(data: bytes) -> int:
    crc = 0xFFFFFFFF
    for b in data:
        crc = CRC_TABLE[(crc ^ b) & 0xFF] ^ (crc >> 8)
    return crc ^ 0xFFFFFFFF


def crc32c(type_byte: int, data: bytes) -> int:
    crc = 0xFFFFFFFF
    crc = CRC_TABLE[(crc ^ (type_byte & 0xFF)) & 0xFF] ^ (crc >> 8)
    for b in data:
        crc = CRC_TABLE[(crc ^ b) & 0xFF] ^ (crc >> 8)
    return crc ^ 0xFFFFFFFF


def mask_crc(crc: int) -> int:
    return ((((crc >> 15) | ((crc << 17) & 0xFFFFFFFF)) + 0xA282EAD8)
            & 0xFFFFFFFF)


def write_varint(out: bytearray, v: int):
    v &= (1 << 64) - 1
    while v & ~0x7F:
        out.append((v & 0x7F) | 0x80)
        v >>= 7
    out.append(v)


def varint_enc(v: int) -> bytes:
    out = bytearray()
    write_varint(out, v)
    return bytes(out)


class Cursor:
    def __init__(self, b: bytes):
        self.b = b
        self.p = 0

    def varint(self) -> int:
        r = 0
        shift = 0
        while True:
            if self.p >= len(self.b):
                raise EngineException("数据截断（varint）")
            x = self.b[self.p]
            self.p += 1
            r |= (x & 0x7F) << shift
            if not (x & 0x80):
                break
            shift += 7
            if shift > 63:
                raise EngineException("varint 过长")
        # 转有符号 64 位（同 Java long / Swift Int64(bitPattern:)）
        return r - (1 << 64) if r >= (1 << 63) else r

    def u8(self) -> int:
        if self.p >= len(self.b):
            raise EngineException("数据截断")
        v = self.b[self.p]
        self.p += 1
        return v

    def bytes(self, n: int) -> bytes:
        if n < 0 or self.p + n > len(self.b):
            raise EngineException("数据截断")
        out = self.b[self.p:self.p + n]
        self.p += n
        return out

    def skip(self, n: int):
        if n < 0 or self.p + n > len(self.b):
            raise EngineException("数据截断")
        self.p += n


def read_int_le(b, off):
    return struct.unpack_from("<i", b, off)[0]


def read_long_le(b, off):
    return struct.unpack_from("<q", b, off)[0]


def sha256_hex(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def quantize(tile: bytes, bits: int) -> bytes:
    mask = 0xF8 if bits == 5 else 0xF0 if bits == 4 else 0xFF
    out = bytearray(len(tile))
    for i in range(0, len(tile), 4):
        out[i] = tile[i] & mask
        out[i + 1] = tile[i + 1] & mask
        out[i + 2] = tile[i + 2] & mask
        out[i + 3] = 255
    return bytes(out)


def deflate_raw(data: bytes) -> bytes:
    """Java Deflater(9, nowrap=true) / Swift COMPRESSION_ZLIB 口径。"""
    c = zlib.compressobj(9, zlib.DEFLATED, -15)
    return c.compress(data) + c.flush()


def deflate_stored(data: bytes) -> bytes:
    """镜像 Swift deflateStored 回退编码。"""
    if not data:
        return bytes([0x01, 0x00, 0x00, 0xFF, 0xFF])
    out = bytearray()
    offset = 0
    while offset < len(data):
        chunk = min(65535, len(data) - offset)
        out.append(0x01 if offset + chunk == len(data) else 0x00)
        out += struct.pack("<H", chunk)
        out += struct.pack("<H", (~chunk) & 0xFFFF)
        out += data[offset:offset + chunk]
        offset += chunk
    return bytes(out)


def inflate(data: bytes, nowrap: bool, file_name: str) -> bytes:
    """镜像 Swift inflate：nowrap=原始 DEFLATE；否则 zlib 封装剥头尾+Adler。"""
    payload = data
    expected_adler = None
    if not nowrap:
        if len(data) < 6:
            raise EngineException("表文件解压失败：" + file_name)
        cmf, flg = data[0], data[1]
        if (cmf & 0x0F != 8 or cmf >> 4 > 7
                or ((cmf << 8) | flg) % 31 != 0 or flg & 0x20):
            raise EngineException("表文件解压失败：" + file_name)
        expected_adler = struct.unpack(">I", data[-4:])[0]
        payload = data[2:-4]
    try:
        out = zlib.decompress(payload, -15)
    except zlib.error:
        raise EngineException("表文件解压失败：" + file_name)
    if expected_adler is not None and zlib.adler32(out) & 0xFFFFFFFF != expected_adler:
        raise EngineException("表文件解压失败：" + file_name)
    return out


class EngineException(Exception):
    pass


# ================= 纯 Swift 回退算法镜像 =================

SHA256_K = [
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1,
    0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
    0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786,
    0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147,
    0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
    0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b,
    0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a,
    0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
    0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2]
SHA256_H = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
            0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]


def sha256_pure(data: bytes) -> bytes:
    """逐行镜像 Swift sha256Pure。"""
    m32 = 0xFFFFFFFF
    h = list(SHA256_H)
    msg = bytearray(data)
    bit_len = len(data) * 8
    msg.append(0x80)
    while len(msg) % 64 != 56:
        msg.append(0)
    msg += struct.pack(">Q", bit_len)

    def rotr(x, n):
        return ((x >> n) | (x << (32 - n))) & m32

    w = [0] * 64
    for block_start in range(0, len(msg), 64):
        for i in range(16):
            w[i] = struct.unpack_from(">I", msg, block_start + 4 * i)[0]
        for i in range(16, 64):
            s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
            s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
            w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & m32
        a, b, c, d, e, f, g, hh = h
        for i in range(64):
            s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
            ch = (e & f) ^ (~e & g)
            t1 = (hh + s1 + ch + SHA256_K[i] + w[i]) & m32
            s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
            maj = (a & b) ^ (a & c) ^ (b & c)
            t2 = (s0 + maj) & m32
            hh, g, f, e, d, c, b, a = g, f, e, (d + t1) & m32, c, b, a, (t1 + t2) & m32
        h = [(x + y) & m32 for x, y in zip(h, [a, b, c, d, e, f, g, hh])]
    return b"".join(struct.pack(">I", v) for v in h)


class InflateBitReader:
    """镜像 Swift InflateBitReader。"""

    def __init__(self, data):
        self.data = data
        self.pos = 0
        self.bit_buf = 0
        self.bit_cnt = 0

    def bits(self, need, file_name):
        while self.bit_cnt < need:
            if self.pos >= len(self.data):
                raise EngineException("表文件解压失败：" + file_name)
            self.bit_buf |= self.data[self.pos] << self.bit_cnt
            self.pos += 1
            self.bit_cnt += 8
        value = self.bit_buf & ((1 << need) - 1)
        self.bit_buf >>= need
        self.bit_cnt -= need
        return value

    def align_to_byte(self):
        self.bit_buf = 0
        self.bit_cnt = 0


class InflateHuffman:
    """镜像 Swift InflateHuffman。"""

    def __init__(self, lengths, file_name):
        counts = [0] * 16
        for ln in lengths:
            if ln < 0 or ln > 15:
                raise EngineException("表文件解压失败：" + file_name)
            counts[ln] += 1
        if counts[0] == len(lengths):
            raise EngineException("表文件解压失败：" + file_name)
        left = 1
        for ln in range(1, 16):
            left <<= 1
            left -= counts[ln]
            if left < 0:
                raise EngineException("表文件解压失败：" + file_name)
        offsets = [0] * 16
        for ln in range(1, 15):
            offsets[ln + 1] = offsets[ln] + counts[ln]
        symbols = [0] * (len(lengths) - counts[0])
        for sym, ln in enumerate(lengths):
            if ln != 0:
                symbols[offsets[ln]] = sym
                offsets[ln] += 1
        self.counts = counts
        self.symbols = symbols

    def decode(self, reader, file_name):
        code = first = index = 0
        for ln in range(1, 16):
            code |= reader.bits(1, file_name)
            count = self.counts[ln]
            if code - first < count:
                return self.symbols[index + (code - first)]
            index += count
            first = (first + count) << 1
            code <<= 1
        raise EngineException("表文件解压失败：" + file_name)


def inflate_pure(raw: bytes, file_name: str) -> bytes:
    """逐段镜像 Swift inflatePure。"""
    reader = InflateBitReader(raw)
    out = bytearray()

    def fail():
        raise EngineException("表文件解压失败：" + file_name)

    length_base = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27,
                   31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    length_extra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3,
                    3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    dist_base = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
                 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145,
                 8193, 12289, 16385, 24577]
    dist_extra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7,
                  8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
    while True:
        bfinal = reader.bits(1, file_name)
        btype = reader.bits(2, file_name)
        if btype == 0:
            reader.align_to_byte()
            if reader.pos + 4 > len(raw):
                fail()
            ln = raw[reader.pos] | (raw[reader.pos + 1] << 8)
            nlen = raw[reader.pos + 2] | (raw[reader.pos + 3] << 8)
            reader.pos += 4
            if ln != (nlen ^ 0xFFFF) or reader.pos + ln > len(raw):
                fail()
            out += raw[reader.pos:reader.pos + ln]
            reader.pos += ln
        elif btype in (1, 2):
            if btype == 1:
                lit_lengths = [8] * 144 + [9] * 112 + [7] * 24 + [8] * 8
                lit_table = InflateHuffman(lit_lengths, file_name)
                dist_table = InflateHuffman([5] * 30, file_name)
            else:
                hlit = reader.bits(5, file_name) + 257
                hdist = reader.bits(5, file_name) + 1
                hclen = reader.bits(4, file_name) + 4
                order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3,
                         13, 2, 14, 1, 15]
                code_lengths = [0] * 19
                for i in range(hclen):
                    code_lengths[order[i]] = reader.bits(3, file_name)
                code_table = InflateHuffman(code_lengths, file_name)
                lengths = []
                while len(lengths) < hlit + hdist:
                    sym = code_table.decode(reader, file_name)
                    if sym < 16:
                        lengths.append(sym)
                    elif sym == 16:
                        if not lengths:
                            fail()
                        lengths += [lengths[-1]] * (3 + reader.bits(2, file_name))
                    elif sym == 17:
                        lengths += [0] * (3 + reader.bits(3, file_name))
                    elif sym == 18:
                        lengths += [0] * (11 + reader.bits(7, file_name))
                    else:
                        fail()
                if len(lengths) != hlit + hdist or lengths[256] == 0:
                    fail()
                lit_table = InflateHuffman(lengths[:hlit], file_name)
                dist_table = InflateHuffman(lengths[hlit:], file_name)
            while True:
                sym = lit_table.decode(reader, file_name)
                if sym < 256:
                    out.append(sym)
                elif sym == 256:
                    break
                else:
                    li = sym - 257
                    if li >= len(length_base):
                        fail()
                    length = length_base[li]
                    if length_extra[li] > 0:
                        length += reader.bits(length_extra[li], file_name)
                    dsym = dist_table.decode(reader, file_name)
                    if dsym >= len(dist_base):
                        fail()
                    dist = dist_base[dsym]
                    if dist_extra[dsym] > 0:
                        dist += reader.bits(dist_extra[dsym], file_name)
                    if dist < 1 or dist > len(out):
                        fail()
                    frm = len(out) - dist
                    for _ in range(length):
                        out.append(out[frm])
                        frm += 1
                if len(out) > (1 << 29):
                    fail()
        else:
            fail()
        if bfinal == 1:
            break
    return bytes(out)


# ================= NBT（镜像） =================

def nbt_name(out, name):
    b = name.encode("utf-8")
    out.append(len(b) & 0xFF)
    out.append((len(b) >> 8) & 0xFF)
    out += b


def nbt_byte(out, name, v):
    out.append(1); nbt_name(out, name); out.append(v & 0xFF)


def nbt_short(out, name, v):
    out.append(2); nbt_name(out, name)
    out.append(v & 0xFF); out.append((v >> 8) & 0xFF)


def nbt_int(out, name, v):
    out.append(3); nbt_name(out, name); out += struct.pack("<i", v)


def nbt_long(out, name, v):
    out.append(4); nbt_name(out, name); out += struct.pack("<q", v)


def nbt_string(out, name, v):
    out.append(8); nbt_name(out, name); nbt_name(out, v)


def nbt_compound(out, name, body):
    out.append(10); nbt_name(out, name); out += body; out.append(0)


def nbt_list_int(out, name, vals):
    out.append(9); nbt_name(out, name); out.append(3)
    out += struct.pack("<i", len(vals))
    for v in vals:
        out += struct.pack("<i", v)


def build_map_record(tile, map_id, x_center, z_center):
    out = bytearray()
    out.append(10); nbt_name(out, "")
    out.append(7); nbt_name(out, "colors")
    out += struct.pack("<i", len(tile)); out += tile
    out.append(9); nbt_name(out, "decorations"); out.append(0)
    out += struct.pack("<i", 0)
    nbt_byte(out, "dimension", 0)
    nbt_byte(out, "fullyExplored", 0)
    nbt_short(out, "height", 128)
    nbt_long(out, "mapId", map_id)
    nbt_byte(out, "mapLocked", 1)
    nbt_long(out, "parentMapId", -1)
    nbt_byte(out, "scale", 0)
    nbt_byte(out, "unlimitedTracking", 0)
    nbt_short(out, "width", 128)
    nbt_int(out, "xCenter", x_center)
    nbt_int(out, "zCenter", z_center)
    out.append(0)
    return bytes(out)


# backing: "none" / "smoothStone" / "quartz"
def build_template(width, height, backing, cell_map_ids, art_name):
    sx = 1 if backing == "none" else 2
    cells = width * height
    bpd = bytearray()
    for y in range(height):
        for z in range(width):
            index = y * width + z
            row = height - 1 - y
            map_id = cell_map_ids[row * width + z]
            display = bytearray()
            nbt_string(display, "Name", "%s %d-%d" % (art_name, row + 1, z + 1))
            tag = bytearray()
            nbt_long(tag, "map_uuid", map_id)
            nbt_compound(tag, "display", bytes(display))
            item = bytearray()
            nbt_string(item, "Name", "minecraft:filled_map")
            nbt_byte(item, "Count", 1)
            nbt_compound(item, "tag", bytes(tag))
            be = bytearray()
            nbt_string(be, "id", "ItemFrame")
            nbt_compound(be, "Item", bytes(item))
            cell = bytearray()
            nbt_compound(cell, "block_entity_data", bytes(be))
            nbt_compound(bpd, str(index), bytes(cell))
    palette_list = bytearray()
    palette_list.append(9); nbt_name(palette_list, "block_palette")
    palette_list.append(10); palette_list += struct.pack("<i", sx)
    frame_states = bytearray()
    nbt_int(frame_states, "facing_direction", 4)
    nbt_byte(frame_states, "item_frame_map_bit", 1)
    nbt_string(palette_list, "name", "minecraft:frame")
    nbt_compound(palette_list, "states", bytes(frame_states))
    palette_list.append(0)
    if backing == "smoothStone":
        nbt_string(palette_list, "name", "minecraft:smooth_stone")
        nbt_compound(palette_list, "states", b"")
        nbt_short(palette_list, "val", 0)
        nbt_int(palette_list, "version", 18090528)
        palette_list.append(0)
    elif backing == "quartz":
        states = bytearray()
        nbt_string(states, "chisel_type", "default")
        nbt_string(states, "pillar_axis", "y")
        nbt_string(palette_list, "name", "minecraft:quartz_block")
        nbt_compound(palette_list, "states", bytes(states))
        nbt_short(palette_list, "val", 0)
        nbt_int(palette_list, "version", 17959425)
        palette_list.append(0)
    defn = bytearray(palette_list)
    nbt_compound(defn, "block_position_data", bytes(bpd))
    palette = bytearray()
    nbt_compound(palette, "default", bytes(defn))
    structure = bytearray()
    structure.append(9); nbt_name(structure, "block_indices")
    structure.append(9); structure += struct.pack("<i", 2)
    structure.append(3); structure += struct.pack("<i", sx * cells)
    for _ in range(cells):
        structure += struct.pack("<i", 0)
    if sx == 2:
        for _ in range(cells):
            structure += struct.pack("<i", 1)
    structure.append(3); structure += struct.pack("<i", sx * cells)
    for _ in range(sx * cells):
        structure += struct.pack("<i", -1)
    structure.append(9); nbt_name(structure, "entities")
    structure.append(10); structure += struct.pack("<i", 0)
    nbt_compound(structure, "palette", bytes(palette))
    root = bytearray()
    root.append(10); nbt_name(root, "")
    nbt_int(root, "format_version", 1)
    nbt_list_int(root, "size", [sx, height, width])
    nbt_compound(root, "structure", bytes(structure))
    nbt_list_int(root, "structure_world_origin", [0, 0, 0])
    root.append(0)
    return bytes(root)


class NbtCursor:
    def __init__(self, b):
        self.b = b
        self.p = 0

    def u8(self):
        if self.p < 0 or self.p >= len(self.b):
            raise EngineException("NBT 数据截断")
        v = self.b[self.p]
        self.p += 1
        return v

    def i8(self):
        v = self.u8()
        return v - 256 if v >= 128 else v

    def i16(self):
        if self.p < 0 or self.p + 2 > len(self.b):
            raise EngineException("NBT 数据截断")
        v = struct.unpack_from("<h", self.b, self.p)[0]
        self.p += 2
        return v

    def i32(self):
        if self.p < 0 or self.p + 4 > len(self.b):
            raise EngineException("NBT 数据截断")
        v = read_int_le(self.b, self.p)
        self.p += 4
        return v

    def i64(self):
        if self.p < 0 or self.p + 8 > len(self.b):
            raise EngineException("NBT 数据截断")
        v = read_long_le(self.b, self.p)
        self.p += 8
        return v

    def name(self):
        ln = self.i16() & 0xFFFF
        if self.p < 0 or self.p + ln > len(self.b):
            raise EngineException("NBT 数据截断")
        s = self.b[self.p:self.p + ln].decode("utf-8", "replace")
        self.p += ln
        return s

    def skip_payload(self, t):
        if t == 1:
            self.p += 1
        elif t == 2:
            self.p += 2
        elif t in (3, 5):
            self.p += 4
        elif t in (4, 6):
            self.p += 8
        elif t == 7:
            self.p += self.i32()
        elif t == 8:
            self.name()
        elif t == 9:
            elem = self.u8()
            ln = self.i32()
            if ln < 0:
                raise EngineException("NBT 数据截断")
            for _ in range(ln):
                self.skip_payload(elem)
        elif t == 10:
            while True:
                tt = self.u8()
                if tt == 0:
                    break
                self.name()
                self.skip_payload(tt)
        elif t == 11:
            ln = self.i32()
            if ln < 0 or self.p + 4 * ln > len(self.b):
                raise EngineException("NBT 数据截断")
            self.p += 4 * ln
        elif t == 12:
            ln = self.i32()
            if ln < 0 or self.p + 8 * ln > len(self.b):
                raise EngineException("NBT 数据截断")
            self.p += 8 * ln
        else:
            raise EngineException("NBT 标签类型异常：%d" % t)
        if self.p < 0 or self.p > len(self.b):
            raise EngineException("NBT 数据截断")

    def parse_payload(self, t):
        if t == 1:
            return self.i8()
        if t == 2:
            return self.i16()
        if t == 3:
            return self.i32()
        if t == 4:
            return self.i64()
        if t == 5:
            return struct.unpack("<f", struct.pack("<i", self.i32()))[0]
        if t == 6:
            return struct.unpack("<d", struct.pack("<q", self.i64()))[0]
        if t == 7:
            ln = self.i32()
            if ln < 0 or self.p + ln > len(self.b):
                raise EngineException("NBT 数据截断")
            out = self.b[self.p:self.p + ln]
            self.p += ln
            return out
        if t == 8:
            return self.name()
        if t == 9:
            elem = self.u8()
            ln = self.i32()
            if ln < 0:
                raise EngineException("NBT 列表长度异常")
            return [self.parse_payload(elem) for _ in range(ln)]
        if t == 10:
            return self.parse_compound_body()
        if t == 11:
            ln = self.i32()
            if ln < 0 or self.p + 4 * ln > len(self.b):
                raise EngineException("NBT 数据截断")
            return [self.i32() for _ in range(ln)]
        if t == 12:
            ln = self.i32()
            if ln < 0 or self.p + 8 * ln > len(self.b):
                raise EngineException("NBT 数据截断")
            return [self.i64() for _ in range(ln)]
        raise EngineException("NBT 标签类型异常：%d" % t)

    def parse_compound_body(self):
        m = {}
        while True:
            t = self.u8()
            if t == 0:
                break
            name = self.name()
            m[name] = self.parse_payload(t)
        return m


def parse_nbt_root(v):
    c = NbtCursor(v)
    if c.u8() != 10:
        raise EngineException("NBT 根节点不是 compound")
    c.name()
    return c.parse_compound_body()


def parse_map_fields(v):
    try:
        c = NbtCursor(v)
        if c.u8() != 10:
            return None
        c.name()
        f = {"colorsOff": -1, "colorsLen": -1, "mapLocked": -1, "scale": -1,
             "hasCenter": False, "xCenter": 0, "zCenter": 0}
        has_x = has_z = False
        while True:
            t = c.u8()
            if t == 0:
                break
            name = c.name()
            if t == 7 and name == "colors":
                ln = c.i32()
                if ln < 0 or c.p + ln > len(v):
                    return None
                f["colorsOff"] = c.p
                f["colorsLen"] = ln
                c.p += ln
            elif t == 1 and name == "mapLocked":
                f["mapLocked"] = c.i8()
            elif t == 1 and name == "scale":
                f["scale"] = c.i8()
            elif t == 3 and name == "xCenter":
                f["xCenter"] = c.i32()
                has_x = True
            elif t == 3 and name == "zCenter":
                f["zCenter"] = c.i32()
                has_z = True
            else:
                c.skip_payload(t)
        f["hasCenter"] = has_x and has_z
        return f
    except Exception:
        return None


# ================= SSTable / log / MANIFEST（镜像） =================

TABLE_MAGIC = 0xDB4775248B80FB57
BLOCK_TYPE_STATS = {}
RAW_BLOCK_SAMPLES = []  # (type, raw, decoded) 前若干个压缩块，供 inflate 镜像验证


def parse_block(data, file_name, handler):
    if len(data) < 4:
        raise EngineException("表文件块过小：" + file_name)
    restarts = read_int_le(data, len(data) - 4)
    if restarts < 0 or len(data) < 4 + 4 * restarts:
        raise EngineException("表文件块重启点异常：" + file_name)
    end = len(data) - 4 - 4 * restarts
    c = Cursor(data)
    last_key = b""
    while c.p < end:
        shared = c.varint()
        non_shared = c.varint()
        value_len = c.varint()
        if (shared < 0 or non_shared < 0 or value_len < 0
                or shared > len(last_key)
                or c.p + non_shared + value_len > end):
            raise EngineException("表文件块条目异常：" + file_name)
        key = last_key[:shared] + data[c.p:c.p + non_shared]
        c.p += non_shared
        value = data[c.p:c.p + value_len]
        c.p += value_len
        last_key = key
        handler(key, value)


def read_block(fh, file_name, file_len, offset, size, verify_crc):
    if offset < 0 or size < 0 or offset + size + 5 > file_len:
        raise EngineException("表文件块范围异常：" + file_name)
    fh.seek(offset)
    raw = fh.read(size)
    trailer = fh.read(5)
    if len(raw) != size or len(trailer) != 5:
        raise EngineException("表文件块范围异常：" + file_name)
    ctype = trailer[0]
    BLOCK_TYPE_STATS[ctype] = BLOCK_TYPE_STATS.get(ctype, 0) + 1
    if verify_crc:
        stored = struct.unpack_from("<I", trailer, 1)[0]
        if stored != mask_crc(crc32c(ctype, raw)):
            raise EngineException("表文件块 CRC 校验失败：" + file_name)
    if ctype == 0:
        return raw
    out = inflate(raw, ctype == 4, file_name)
    if len(RAW_BLOCK_SAMPLES) < 24:
        RAW_BLOCK_SAMPLES.append((ctype, raw, out))
    return out


def read_table(path, verify_crc, handler):
    file_name = os.path.basename(path)
    with open(path, "rb") as fh:
        fh.seek(0, os.SEEK_END)
        file_len = fh.tell()
        if file_len < 48:
            raise EngineException("表文件过小：" + file_name)
        fh.seek(file_len - 48)
        footer = fh.read(48)
        if struct.unpack_from("<Q", footer, 40)[0] != TABLE_MAGIC:
            raise EngineException("表文件魔数不正确：" + file_name)
        fc = Cursor(footer)
        meta_off, meta_size = fc.varint(), fc.varint()
        index_off, index_size = fc.varint(), fc.varint()
        if verify_crc:
            read_block(fh, file_name, file_len, meta_off, meta_size, True)
        index_block = read_block(fh, file_name, file_len,
                                 index_off, index_size, verify_crc)
        handles = []

        def on_index(_k, v):
            hc = Cursor(v)
            handles.append((hc.varint(), hc.varint()))
        parse_block(index_block, file_name, on_index)
        for off, size in handles:
            block = read_block(fh, file_name, file_len, off, size, verify_crc)

            def on_entry(ikey, value):
                if len(ikey) < 8:
                    raise EngineException("内部键长度异常：" + file_name)
                tag = struct.unpack_from("<Q", ikey, len(ikey) - 8)[0]
                handler(ikey[:-8], tag >> 8, tag & 0xFF, value)
            parse_block(block, file_name, on_entry)


class BlockBuilder:
    RESTART_INTERVAL = 16

    def __init__(self):
        self.buf = bytearray()
        self.restarts = [0]
        self.counter = 0
        self.last_key = b""
        self.entries = 0

    def add(self, key, value):
        shared = 0
        if self.counter < self.RESTART_INTERVAL:
            limit = min(len(self.last_key), len(key))
            while shared < limit and self.last_key[shared] == key[shared]:
                shared += 1
        else:
            self.restarts.append(len(self.buf))
            self.counter = 0
        write_varint(self.buf, shared)
        write_varint(self.buf, len(key) - shared)
        write_varint(self.buf, len(value))
        self.buf += key[shared:]
        self.buf += value
        self.last_key = key
        self.counter += 1
        self.entries += 1

    def finish(self):
        out = bytearray(self.buf)
        for r in self.restarts:
            out += struct.pack("<i", r)
        out += struct.pack("<i", len(self.restarts))
        return bytes(out)

    def size_estimate(self):
        return len(self.buf) + 4 * (len(self.restarts) + 1)


class TableWriter:
    def __init__(self, path):
        self.fh = open(path, "wb")
        self.offset = 0
        self.data_block = BlockBuilder()
        self.index_block = BlockBuilder()
        self.pending = None
        self.last_key = None
        self.smallest = None
        self.largest = None

    def write_block(self, raw):
        comp = deflate_raw(raw)
        if len(comp) < len(raw) - len(raw) // 8:
            data, ctype = comp, 4
        else:
            data, ctype = raw, 0
        handle = (self.offset, len(data))
        self.fh.write(data)
        self.fh.write(bytes([ctype]))
        self.fh.write(struct.pack("<I", mask_crc(crc32c(ctype, data))))
        self.offset += len(data) + 5
        return handle

    def flush_data(self):
        if self.data_block.entries == 0:
            return
        self.pending = self.write_block(self.data_block.finish())
        self.data_block = BlockBuilder()

    def add(self, ikey, value):
        if self.pending is not None:
            h = bytearray()
            write_varint(h, self.pending[0])
            write_varint(h, self.pending[1])
            self.index_block.add(self.last_key, bytes(h))
            self.pending = None
        if self.smallest is None:
            self.smallest = ikey
        self.largest = ikey
        self.last_key = ikey
        self.data_block.add(ikey, value)
        if self.data_block.size_estimate() >= 262144:
            self.flush_data()

    def finish(self):
        self.flush_data()
        if self.pending is not None:
            h = bytearray()
            write_varint(h, self.pending[0])
            write_varint(h, self.pending[1])
            self.index_block.add(self.last_key, bytes(h))
            self.pending = None
        meta = self.write_block(BlockBuilder().finish())
        index = self.write_block(self.index_block.finish())
        footer = bytearray()
        write_varint(footer, meta[0])
        write_varint(footer, meta[1])
        write_varint(footer, index[0])
        write_varint(footer, index[1])
        while len(footer) < 40:
            footer.append(0)
        footer += struct.pack("<Q", TABLE_MAGIC)
        self.fh.write(bytes(footer))
        self.offset += 48
        self.fh.flush()
        os.fsync(self.fh.fileno())
        self.fh.close()
        return self.offset

    def abort(self):
        try:
            self.fh.close()
        except Exception:
            pass


def internal_key(user_key, seq, typ):
    tag = ((seq & ((1 << 56) - 1)) << 8) | (typ & 0xFF)
    return user_key + struct.pack("<Q", tag)


def read_log_file(path, strict, handler):
    data = Path(path).read_bytes()
    file_name = os.path.basename(path)
    fragment = None
    pos = 0
    while pos < len(data):
        block_remaining = 32768 - (pos % 32768)
        if block_remaining < 7:
            pos += block_remaining
            continue
        if len(data) - pos < 7:
            if strict and any(data[pos:]):
                raise EngineException(file_name + " 尾部记录不完整")
            break
        stored = struct.unpack_from("<I", data, pos)[0]
        ln = data[pos + 4] | (data[pos + 5] << 8)
        typ = data[pos + 6]
        if stored == 0 and ln == 0 and typ == 0:
            pos += block_remaining
            continue
        if ln > block_remaining - 7 or pos + 7 + ln > len(data):
            if strict:
                raise EngineException(file_name + " 记录长度异常")
            break
        payload = data[pos + 7:pos + 7 + ln]
        if mask_crc(crc32c(typ, payload)) != stored:
            if strict:
                raise EngineException(file_name + " CRC 校验失败")
            break
        pos += 7 + ln
        if typ == 1:
            if fragment is not None and strict:
                raise EngineException(file_name + " 分片记录未结束")
            fragment = None
            handler(payload)
        elif typ == 2:
            fragment = bytearray(payload)
        elif typ == 3:
            if fragment is None:
                if strict:
                    raise EngineException(file_name + " 分片记录缺少起始片")
            else:
                fragment += payload
        elif typ == 4:
            if fragment is None:
                if strict:
                    raise EngineException(file_name + " 分片记录缺少起始片")
            else:
                fragment += payload
                handler(bytes(fragment))
                fragment = None
        else:
            if strict:
                raise EngineException(file_name + " 记录类型异常：%d" % typ)
            return
    if fragment is not None and strict:
        raise EngineException(file_name + " 分片记录不完整")


def build_version_edit(next_file, last_seq, file_num, file_size, smallest, largest):
    out = bytearray()
    write_varint(out, 3); write_varint(out, next_file)
    write_varint(out, 4); write_varint(out, last_seq)
    write_varint(out, 7); write_varint(out, 0)
    write_varint(out, file_num); write_varint(out, file_size)
    write_varint(out, len(smallest)); out += smallest
    write_varint(out, len(largest)); out += largest
    return bytes(out)


def append_log_record(path, payload):
    file_len = os.path.getsize(path)
    block_offset = file_len % 32768
    out = bytearray()
    remaining = len(payload)
    offset = 0
    first = True
    while True:
        block_remaining = 32768 - block_offset
        if block_remaining < 7:
            out += b"\x00" * block_remaining
            block_offset = 0
            block_remaining = 32768
        capacity = block_remaining - 7
        frag_len = min(remaining, capacity)
        last = frag_len == remaining
        typ = 1 if first and last else 2 if first else 4 if last else 3
        fragment = payload[offset:offset + frag_len]
        out += struct.pack("<I", mask_crc(crc32c(typ, fragment)))
        out.append(frag_len & 0xFF)
        out.append((frag_len >> 8) & 0xFF)
        out.append(typ)
        out += fragment
        offset += frag_len
        remaining -= frag_len
        block_offset += 7 + frag_len
        first = False
        if last:
            break
    with open(path, "ab") as fh:
        fh.write(bytes(out))
        fh.flush()
        os.fsync(fh.fileno())
    return len(out)


class ManifestInfo:
    def __init__(self, path):
        self.file = path
        self.next_file = 0
        self.last_sequence = 0
        self.log_number = 0
        self.prev_log_number = 0
        # MANIFEST 存活表编号集；集外 .ldb 是孤儿表，扫描忽略
        self.live_tables = set()


def java_trim(s):
    return s.strip("".join(chr(i) for i in range(0x21)))


def read_manifest(db_dir):
    current = os.path.join(db_dir, "CURRENT")
    if not os.path.isfile(current):
        raise EngineException("存档缺少 CURRENT 文件，不是完整的 LevelDB 目录")
    name = java_trim(Path(current).read_bytes().decode("utf-8", "replace"))
    if not name or "/" in name or "\\" in name:
        raise EngineException("CURRENT 内容异常：" + name)
    manifest_file = os.path.join(db_dir, name)
    if not os.path.isfile(manifest_file):
        raise EngineException("MANIFEST 文件不存在：" + name)
    info = ManifestInfo(manifest_file)

    def on_payload(payload):
        c = Cursor(payload)
        while c.p < len(payload):
            tag = c.varint()
            if tag == 1:
                c.skip(c.varint())
            elif tag == 2:
                info.log_number = c.varint()
            elif tag == 3:
                info.next_file = c.varint()
            elif tag == 4:
                info.last_sequence = c.varint()
            elif tag == 5:
                c.varint(); c.skip(c.varint())
            elif tag == 6:
                c.varint(); info.live_tables.discard(c.varint())
            elif tag == 7:
                c.varint(); info.live_tables.add(c.varint()); c.varint()
                c.skip(c.varint()); c.skip(c.varint())
            elif tag == 9:
                info.prev_log_number = c.varint()
            else:
                raise EngineException("MANIFEST 含未知 VersionEdit 标签：%d" % tag)
    read_log_file(manifest_file, True, on_payload)
    return info


# ================= 扫描 / 导入 / 估算（镜像） =================

MAP_PREFIX = b"map_"
TEMPLATE_PREFIX = b"structuretemplate_"
MAP_UUID_PATTERN = bytes([4, 8, 0]) + b"map_uuid"


def pack_center(x, z):
    return (x << 32) | (z & 0xFFFFFFFF)


class Options:
    def __init__(self, width, height, quant_bits, template_name,
                 art_name=None, backing=None):
        self.width = width
        self.height = height
        self.quant_bits = quant_bits
        self.template_name = template_name
        self.art_name = art_name
        self.backing = backing


class Scan:
    def __init__(self, progress, full):
        self.progress = progress
        self.full = full
        self.record_count = 0
        self.max_seq = 0
        self.templates = {}  # name -> [seq, present]
        self.map_ids = set()
        self.present_maps = set()
        self.map_version_seq = {}
        self.referenced_ids = set()
        self.centers = set()
        self.color_hash_to_ids = {}
        self.map_color_hash = {}
        self.manifest = None
        self.max_existing_file_num = 0

    def present_templates(self):
        return {n for n, st in self.templates.items() if st[1]}

    def reusable_map_id(self, color_hash):
        for mid in self.color_hash_to_ids.get(color_hash, []):
            if mid in self.present_maps:
                return mid
        return None

    def on_entry(self, user_key, seq, typ, value):
        self.record_count += 1
        if seq > self.max_seq:
            self.max_seq = seq
        if (self.record_count & 0x1FFF) == 0:
            check_cancelled(self.progress)
            report_progress(self.progress, "扫描存档", self.record_count, -1)
        is_put = typ == 1
        if user_key.startswith(TEMPLATE_PREFIX):
            name = user_key[len(TEMPLATE_PREFIX):].decode("utf-8", "replace")
            st = self.templates.setdefault(name, [-1, False])
            if seq >= st[0]:
                st[0] = seq
                st[1] = is_put
        elif user_key.startswith(MAP_PREFIX):
            try:
                mid = int(user_key[len(MAP_PREFIX):].decode("utf-8"))
            except (ValueError, UnicodeDecodeError):
                mid = None
            if mid is not None:
                self.map_ids.add(mid)
                known = self.map_version_seq.get(mid, -1)
                if seq >= known:
                    self.map_version_seq[mid] = seq
                    if is_put:
                        self.present_maps.add(mid)
                        if self.full and value is not None:
                            self.index_map_value(mid, value)
                    else:
                        self.present_maps.discard(mid)
                        self.remove_color_hash(mid)
        if self.full and is_put and value is not None:
            self.scan_map_uuid_refs(value)

    def index_map_value(self, mid, value):
        f = parse_map_fields(value)
        if f is None:
            self.remove_color_hash(mid)
            return
        if f["hasCenter"]:
            self.centers.add(pack_center(f["xCenter"], f["zCenter"]))
        if f["mapLocked"] == 1 and f["scale"] == 0 and f["colorsLen"] == 65536:
            h = sha256_hex(value[f["colorsOff"]:f["colorsOff"] + f["colorsLen"]])
            old = self.map_color_hash.get(mid)
            self.map_color_hash[mid] = h
            if old is not None and old != h:
                self.remove_from_color_index(old, mid)
            ids = self.color_hash_to_ids.setdefault(h, [])
            if mid not in ids:
                ids.append(mid)
        else:
            self.remove_color_hash(mid)

    def remove_color_hash(self, mid):
        old = self.map_color_hash.pop(mid, None)
        if old is not None:
            self.remove_from_color_index(old, mid)

    def remove_from_color_index(self, h, mid):
        ids = self.color_hash_to_ids.get(h)
        if ids is not None:
            ids = [i for i in ids if i != mid]
            if ids:
                self.color_hash_to_ids[h] = ids
            else:
                del self.color_hash_to_ids[h]

    def scan_map_uuid_refs(self, v):
        # 等价于 Java/Swift 逐字节扫描：命中后跳过 pattern+8 字节
        pos = 0
        limit = len(v) - len(MAP_UUID_PATTERN) - 8
        while pos <= limit:
            i = v.find(MAP_UUID_PATTERN, pos)
            if i < 0 or i > limit:
                break
            self.referenced_ids.add(
                read_long_le(v, i + len(MAP_UUID_PATTERN)))
            pos = i + len(MAP_UUID_PATTERN) + 8


def check_cancelled(p):
    if p is not None and p.is_cancelled():
        raise EngineException("已取消")


def report_progress(p, stage, done, total):
    if p is not None:
        p.on_progress(stage, done, total)


def file_number_of(name):
    if name.startswith("MANIFEST-"):
        try:
            return int(name[len("MANIFEST-"):])
        except ValueError:
            return 0
    dot = name.find(".")
    if dot > 0:
        num = name[:dot]
        if num.isascii() and num.isdigit():
            return int(num)
    return 0


def scan(db_dir, progress, full):
    if not os.path.isdir(db_dir):
        raise EngineException("存档 db 目录不存在：" + db_dir)
    check_cancelled(progress)
    tables, logs = [], []
    s = Scan(progress, full)
    for name in os.listdir(db_dir):
        path = os.path.join(db_dir, name)
        if not os.path.isfile(path):
            continue
        num = file_number_of(name)
        s.max_existing_file_num = max(s.max_existing_file_num, num)
        if name.endswith(".ldb") or name.endswith(".sst"):
            tables.append(path)
        elif name.endswith(".log"):
            logs.append(path)
    key = lambda p: (file_number_of(os.path.basename(p)), os.path.basename(p))
    tables.sort(key=key)
    logs.sort(key=key)
    s.manifest = read_manifest(db_dir)
    s.max_seq = max(s.max_seq, s.manifest.last_sequence)
    # 只扫 MANIFEST 存活表与当前日志，孤儿表/旧日志忽略（同引擎）
    tables = [t for t in tables
              if file_number_of(os.path.basename(t)) in s.manifest.live_tables]
    if s.manifest.log_number > 0:
        logs = [l for l in logs
                if file_number_of(os.path.basename(l)) >= s.manifest.log_number
                or file_number_of(os.path.basename(l))
                == s.manifest.prev_log_number]
    report_progress(progress, "扫描存档", 0, -1)
    for t in tables:
        check_cancelled(progress)
        read_table(t, False, s.on_entry)
    for log in logs:
        check_cancelled(progress)

        def on_payload(payload, log=log):
            if len(payload) < 12:
                return
            base_seq = read_long_le(payload, 0)
            count = struct.unpack_from("<I", payload, 8)[0]
            if count > 0 and base_seq + count - 1 > s.max_seq:
                s.max_seq = base_seq + count - 1
            c = Cursor(payload)
            c.p = 12
            idx = 0
            while c.p < len(payload):
                typ = c.u8()
                k = c.bytes(c.varint())
                value = None
                if typ == 1:
                    value = c.bytes(c.varint())
                elif typ != 0:
                    raise EngineException(
                        "日志文件条目类型异常：" + os.path.basename(log))
                s.on_entry(k, base_seq + idx, typ, value)
                idx += 1
        read_log_file(log, False, on_payload)
    report_progress(progress, "扫描存档", s.record_count, s.record_count)
    return s


def scan_db(db_dir, progress=None):
    s = scan(db_dir, progress, False)
    return {"templateNames": s.present_templates(),
            "mapCount": len(s.present_maps),
            "recordCount": s.record_count}


def strip_namespace(template_name):
    i = template_name.find(":")
    if i >= 0 and i + 1 < len(template_name):
        return template_name[i + 1:]
    return template_name


def validate_import(db_dir, tiles, o):
    if not os.path.isdir(db_dir):
        raise EngineException("存档 db 目录不存在：" + db_dir)
    if o.width < 1 or o.height < 1:
        raise EngineException("拼图尺寸不合法")
    if o.quant_bits not in (8, 5, 4):
        raise EngineException(f"量化档位只支持 8/5/4 bit（实际 {o.quant_bits}）")
    if not java_trim(o.template_name):
        raise EngineException("模板名不能为空")
    if len(tiles) != o.width * o.height:
        raise EngineException("图块数量与拼图尺寸不一致")
    for t in tiles:
        if len(t) != 65536:
            raise EngineException("图块数据不完整（每块须为 128×128 RGBA）")


def verify_template(tpl, width, height, backing, cell_map_ids, art_name):
    sx = 1 if backing == "none" else 2
    root = parse_nbt_root(tpl)

    def fail(what):
        raise EngineException("自校验失败：模板字段异常（" + what + "）")

    def as_long(v):
        return v if isinstance(v, int) else -(1 << 63)
    if as_long(root.get("format_version")) != 1:
        fail("format_version")
    size = root.get("size")
    if size != [sx, height, width]:
        fail("size")
    if root.get("structure_world_origin") != [0, 0, 0]:
        fail("structure_world_origin")
    structure = root.get("structure")
    if not isinstance(structure, dict):
        fail("structure")
    if structure.get("entities") != []:
        fail("entities")
    indices = structure.get("block_indices")
    if not isinstance(indices, list) or len(indices) != 2:
        fail("block_indices")
    layer0, layer1 = indices
    cells = sx * width * height
    if len(layer0) != cells or len(layer1) != cells:
        fail("block_indices 长度")
    for i in range(cells):
        if as_long(layer0[i]) != (0 if i < width * height else 1):
            fail("block_indices layer0")
        if as_long(layer1[i]) != -1:
            fail("block_indices layer1")
    defn = structure.get("palette", {}).get("default")
    if not isinstance(defn, dict):
        fail("palette.default")
    block_palette = defn.get("block_palette")
    if not isinstance(block_palette, list) or len(block_palette) != sx:
        fail("block_palette")
    frame = block_palette[0]
    if frame.get("name") != "minecraft:frame":
        fail("palette 展示框")
    fs = frame.get("states", {})
    if as_long(fs.get("facing_direction")) != 4 \
            or as_long(fs.get("item_frame_map_bit")) != 1:
        fail("展示框 states")
    if backing != "none":
        back = block_palette[1]
        expect_name = ("minecraft:smooth_stone" if backing == "smoothStone"
                       else "minecraft:quartz_block")
        expect_version = 18090528 if backing == "smoothStone" else 17959425
        if back.get("name") != expect_name or as_long(back.get("val")) != 0 \
                or as_long(back.get("version")) != expect_version:
            fail("背板 palette")
        states = back.get("states")
        if not isinstance(states, dict):
            fail("背板 states")
        if backing == "quartz" and (states.get("chisel_type") != "default"
                                     or states.get("pillar_axis") != "y"):
            fail("石英 states")
        if backing == "smoothStone" and states:
            fail("平滑石头 states")
    bpd = defn.get("block_position_data")
    if not isinstance(bpd, dict) or len(bpd) != width * height:
        fail("block_position_data")
    for y in range(height):
        for z in range(width):
            index = y * width + z
            row = height - 1 - y
            be = bpd.get(str(index), {}).get("block_entity_data")
            if not be or be.get("id") != "ItemFrame":
                fail("ItemFrame")
            item = be.get("Item", {})
            if item.get("Name") != "minecraft:filled_map" \
                    or as_long(item.get("Count")) != 1:
                fail("filled_map 物品")
            tag = item.get("tag", {})
            if as_long(tag.get("map_uuid")) != cell_map_ids[row * width + z]:
                fail("map_uuid")
            display = tag.get("display", {})
            if display.get("Name") != "%s %d-%d" % (art_name, row + 1, z + 1):
                fail("display.Name")


def verify_new_table(table_file, entries, o, backing, cell_map_ids, art_name,
                     unique_tiles, need_new, unique_map_ids):
    back = {}

    def on_entry(user_key, seq, typ, value):
        if typ != 1:
            raise EngineException("自校验失败：新表含非写入条目")
        back[user_key.decode("utf-8", "replace")] = value
    read_table(table_file, True, on_entry)
    if len(back) != len(entries):
        raise EngineException("自校验失败：新表条目数不一致")
    for user_key, value, _ikey in entries:
        if back.get(user_key.decode("utf-8", "replace")) != value:
            raise EngineException("自校验失败：新表回读内容不一致")
    for u in need_new:
        v = back.get("map_" + str(unique_map_ids[u]))
        if v is None or len(v) != 65732:
            raise EngineException("自校验失败：新地图记录长度异常")
        f = parse_map_fields(v)
        if (f is None or f["mapLocked"] != 1 or f["scale"] != 0
                or f["colorsLen"] != 65536
                or v[f["colorsOff"]:f["colorsOff"] + 65536] != unique_tiles[u]):
            raise EngineException("自校验失败：新地图像素不一致")
    tpl = back.get("structuretemplate_" + o.template_name)
    if tpl is None:
        raise EngineException("自校验失败：模板记录缺失")
    verify_template(tpl, o.width, o.height, backing, cell_map_ids, art_name)


def import_tiles(db_dir, tiles, o, progress=None):
    validate_import(db_dir, tiles, o)
    backing = o.backing or "smoothStone"
    art_name = java_trim(o.art_name) if o.art_name and java_trim(o.art_name) \
        else strip_namespace(o.template_name)
    check_cancelled(progress)
    quantized = [quantize(t, o.quant_bits) for t in tiles]
    hash_to_unique = {}
    unique_tiles, unique_hashes = [], []
    tile_unique_idx = [0] * len(quantized)
    for i, q in enumerate(quantized):
        h = sha256_hex(q)
        if h in hash_to_unique:
            tile_unique_idx[i] = hash_to_unique[h]
        else:
            hash_to_unique[h] = len(unique_tiles)
            tile_unique_idx[i] = len(unique_tiles)
            unique_tiles.append(q)
            unique_hashes.append(h)
    s = scan(db_dir, progress, True)
    if o.template_name in s.present_templates():
        raise EngineException("模板名已存在：" + o.template_name + "，请换一个名字")
    check_cancelled(progress)
    unique_map_ids = [0] * len(unique_tiles)
    need_new = []
    for u in range(len(unique_tiles)):
        existing = s.reusable_map_id(unique_hashes[u])
        if existing is not None:
            unique_map_ids[u] = existing
        else:
            need_new.append(u)
    used_ids = set(s.map_ids) | s.referenced_ids
    rng = random.SystemRandom()
    for u in need_new:
        while True:
            mid = rng.getrandbits(64)
            if mid >= (1 << 63):
                mid -= (1 << 64)
            if mid not in (0, -1) and mid not in used_ids:
                break
        used_ids.add(mid)
        unique_map_ids[u] = mid
    reused_cells = len(tiles) - len(need_new)
    centers = {}
    used_centers = set(s.centers)
    cand = 0
    for u in need_new:
        while True:
            x = 200064 + 128 * cand
            cand += 1
            if x > (1 << 31) - 1 - 128:
                raise EngineException("找不到可用的地图中心坐标")
            if pack_center(x, 200064) not in used_centers:
                used_centers.add(pack_center(x, 200064))
                centers[u] = (x, 200064)
                break
    cell_map_ids = [unique_map_ids[tile_unique_idx[i]] for i in range(len(tiles))]
    entries = []  # [user_key, value, ikey]
    for u in need_new:
        cx, cz = centers[u]
        value = build_map_record(unique_tiles[u], unique_map_ids[u], cx, cz)
        entries.append([("map_" + str(unique_map_ids[u])).encode(), value, None])
    template_value = build_template(o.width, o.height, backing,
                                    cell_map_ids, art_name)
    entries.append([("structuretemplate_" + o.template_name).encode("utf-8"),
                    template_value, None])
    entries.sort(key=lambda e: e[0])
    seq0 = s.max_seq + 1
    if seq0 < 1 or seq0 + len(entries) >= (1 << 56):
        raise EngineException("存档序列号异常，无法安全写入")
    new_file_num = max(s.manifest.next_file, s.max_existing_file_num + 1)
    while True:
        table_file = os.path.join(db_dir, "%06d.ldb" % new_file_num)
        if not os.path.exists(table_file):
            break
        new_file_num += 1
    check_cancelled(progress)
    report_progress(progress, "写入地图画", 0, len(entries))
    manifest_size_before = os.path.getsize(s.manifest.file)
    manifest_appended = False
    try:
        writer = TableWriter(table_file)
        try:
            for i, e in enumerate(entries):
                check_cancelled(progress)
                e[2] = internal_key(e[0], seq0 + i, 1)
                writer.add(e[2], e[1])
                report_progress(progress, "写入地图画", i + 1, len(entries))
            table_size = writer.finish()
        except BaseException:
            writer.abort()
            raise
        report_progress(progress, "校验写入结果", 0, 1)
        verify_new_table(table_file, entries, o, backing, cell_map_ids,
                         art_name, unique_tiles, need_new, unique_map_ids)
        check_cancelled(progress)
        edit = build_version_edit(new_file_num + 1,
                                  seq0 + len(entries) - 1,
                                  new_file_num, table_size,
                                  writer.smallest, writer.largest)
        appended = append_log_record(s.manifest.file, edit)
        manifest_appended = True
        report_progress(progress, "校验写入结果", 1, 1)
        return {"dbDeltaBytes": table_size + appended,
                "newMapCount": len(need_new),
                "reusedMapCount": reused_cells,
                "templateName": o.template_name,
                "_tableNumber": new_file_num,
                "_cellMapIds": cell_map_ids}
    except BaseException as ex:
        if not manifest_appended:
            try:
                if os.path.getsize(s.manifest.file) != manifest_size_before:
                    with open(s.manifest.file, "r+b") as fh:
                        fh.truncate(manifest_size_before)
                        fh.flush()
                        os.fsync(fh.fileno())
            except Exception:
                pass
            if os.path.exists(table_file):
                try:
                    os.remove(table_file)
                except OSError:
                    pass
                if os.path.exists(table_file):
                    raise EngineException(
                        str(ex) + "（且新表文件 " + os.path.basename(table_file)
                        + " 删除失败，请手动删除）")
        raise


def estimate_delta(tiles, o):
    if not tiles or o is None:
        return 0
    bits = o.quant_bits if o.quant_bits in (4, 5) else 8
    seen = set()
    total = 0
    for t in tiles:
        if len(t) != 65536:
            continue
        q = quantize(t, bits)
        h = sha256_hex(q)
        if h not in seen:
            seen.add(h)
            total += len(deflate_raw(q)) + 80
    if o.width >= 1 and o.height >= 1 and o.width * o.height == len(tiles):
        dummy = [1000000 + i for i in range(len(tiles))]
        backing = o.backing or "smoothStone"
        art = java_trim(o.art_name) if o.art_name and java_trim(o.art_name) \
            else "地图画"
        tpl = build_template(o.width, o.height, backing, dummy, art)
        template_est = len(deflate_raw(tpl)) + 120
    else:
        template_est = 200 + len(tiles) * 60
    return total + template_est + 160


# ================= 测试图（与 EngineTestMain.swift 一致） =================

def make_tiles(w, h, variant):
    W, H = w * 128, h * 128

    def blend(dst, src, alpha):
        return (src * alpha + dst * (255 - alpha)) // 255
    pixels = bytearray(W * H * 4)
    for y in range(H):
        for x in range(W):
            r = (x * 255 // max(1, W - 1) + variant * 37) & 0xFF
            g = (y * 255 // max(1, H - 1) + variant * 91) & 0xFF
            b = ((x + y) * 255 // max(1, W + H - 2) + variant * 53) & 0xFF
            cx, cy, rx, ry = W * 3 // 8, H * 3 // 8, W // 4, H // 4
            dx, dy = x - cx, y - cy
            if dx * dx * ry * ry + dy * dy * rx * rx <= rx * rx * ry * ry:
                r, g, b = blend(r, 255, 200), blend(g, 180, 200), blend(b, 40, 200)
            if W // 2 <= x < W // 2 + W // 3 and H // 2 <= y < H // 2 + H // 3:
                r, g, b = blend(r, 30, 190), blend(g, 90, 190), blend(b, 200, 190)
            ax, ay = W * 3 // 4, 10
            bx, by = W - 10, H // 3
            cx2, cy2 = W // 2 + 20, H // 3

            def sign(px, py, qx, qy, rx2, ry2):
                return (px - rx2) * (qy - ry2) - (qx - rx2) * (py - ry2)
            d1 = sign(x, y, ax, ay, bx, by)
            d2 = sign(x, y, bx, by, cx2, cy2)
            d3 = sign(x, y, cx2, cy2, ax, ay)
            if not ((d1 < 0 or d2 < 0 or d3 < 0) and (d1 > 0 or d2 > 0 or d3 > 0)):
                r, g, b = blend(r, 40, 200), blend(g, 200, 200), blend(b, 120, 200)
            if y >= H - 24:
                v = 255 if ((x // 8) + variant) % 2 == 0 else 0
                r = g = b = v
            i = (y * W + x) * 4
            pixels[i:i + 4] = bytes([r, g, b, 255])
    tiles = []
    for row in range(h):
        for col in range(w):
            tile = bytearray(65536)
            for y in range(128):
                src = ((row * 128 + y) * W + col * 128) * 4
                tile[y * 512:(y + 1) * 512] = pixels[src:src + 512]
            tiles.append(bytes(tile))
    return tiles


def solid_tile(seed):
    t = bytearray(65536)
    for i in range(0, len(t), 4):
        px = i // 4
        t[i] = (seed * 40 + (px & 0x3F)) & 0xFF
        t[i + 1] = (seed * 70 + ((px >> 6) & 0x3F)) & 0xFF
        t[i + 2] = (seed * 110) & 0xFF
        t[i + 3] = 128
    return bytes(t)


# ================= 独立校验（照 EngineTest 口径） =================

def table_files(db):
    return sorted(os.path.join(db, n) for n in os.listdir(db)
                  if n.endswith(".ldb") or n.endswith(".sst"))


def aggregate(db, exclude_keys):
    """userkey + 小端 len + sha256(value) 顺序累积（表文件名序、表内序）。"""
    h = hashlib.sha256()
    count = 0
    max_seq = 0
    keys = set()
    map_ids = set()

    def on_entry(user_key, seq, typ, value):
        nonlocal count, max_seq
        max_seq = max(max_seq, seq)
        if user_key in exclude_keys:
            return
        count += 1
        keys.add(user_key)
        if user_key.startswith(b"map_"):
            try:
                map_ids.add(int(user_key[4:].decode()))
            except ValueError:
                pass
        h.update(user_key)
        h.update(struct.pack("<q", len(value)))
        h.update(hashlib.sha256(value).digest())
    for table in table_files(db):
        read_table(table, False, on_entry)
    return {"count": count, "maxSeq": max_seq, "hash": h.hexdigest(),
            "keys": keys, "mapIds": map_ids}


def db_bytes(db):
    return sum(os.path.getsize(os.path.join(db, n))
               for n in os.listdir(db)
               if os.path.isfile(os.path.join(db, n)))


def file_sizes(db):
    return {n: os.path.getsize(os.path.join(db, n))
            for n in os.listdir(db)
            if os.path.isfile(os.path.join(db, n))}


def manifest_info(db):
    info = read_manifest(db)
    edits = [0]

    def count_payload(_p):
        edits[0] += 1
    read_log_file(info.file, True, count_payload)
    return info, edits[0]


def log_max_seq(db):
    best = 0
    for n in os.listdir(db):
        if not n.endswith(".log"):
            continue

        def on_payload(payload):
            nonlocal best
            if len(payload) < 12:
                return
            seq = read_long_le(payload, 0)
            count = struct.unpack_from("<I", payload, 8)[0]
            if count > 0:
                best = max(best, seq + count - 1)
        read_log_file(os.path.join(db, n), False, on_payload)
    return best


def verify_imported(db, result, tiles, w, h, bits, tpl_name, art_name,
                    backing, before, all_new_keys, expected_last_seq):
    """独立回读新表：CRC、模板逐格、像素、中心、MANIFEST、原有哈希。"""
    table = os.path.join(db, "%06d.ldb" % result["_tableNumber"])
    entries = {}
    seqs = []

    def on_entry(user_key, seq, typ, value):
        entries[user_key.decode("utf-8")] = value
        seqs.append(seq)
        check(user_key not in before["keys"] or user_key in all_new_keys,
              "新键此前不存在: " + user_key.decode("utf-8", "replace"))
    read_table(table, True, on_entry)
    for k in entries:
        all_new_keys.add(k.encode("utf-8"))
    tpl = entries.get("structuretemplate_" + tpl_name)
    check(tpl is not None, "新表含模板记录 structuretemplate_" + tpl_name)
    root = parse_nbt_root(tpl)
    sx = 1 if backing == "none" else 2
    check(root.get("format_version") == 1, "format_version=1")
    check(root.get("size") == [sx, h, w], "size=[%d,%d,%d]" % (sx, h, w))
    check(root.get("structure_world_origin") == [0, 0, 0],
          "structure_world_origin=[0,0,0]")
    structure = root["structure"]
    check(structure.get("entities") == [], "entities 为空")
    layer0, layer1 = structure["block_indices"]
    check(len(layer0) == sx * w * h and len(layer1) == sx * w * h,
          "block_indices 长度")
    layers_ok = all(layer0[x * h * w + y * w + z] == x
                    and layer1[x * h * w + y * w + z] == -1
                    for x in range(sx) for y in range(h) for z in range(w))
    check(layers_ok, "layer0 展示框/背板逐格 + layer1 全 -1（index=x*sy*sz+y*sz+z）")
    defn = structure["palette"]["default"]
    palette = defn["block_palette"]
    check(len(palette) == sx, "block_palette 条数=%d" % sx)
    frame = palette[0]
    check(frame.get("name") == "minecraft:frame"
          and frame["states"].get("facing_direction") == 4
          and frame["states"].get("item_frame_map_bit") == 1
          and "val" not in frame and "version" not in frame,
          "palette[0] 展示框 facing=4 map_bit=1 无 val/version")
    if backing == "smoothStone":
        b = palette[1]
        check(b.get("name") == "minecraft:smooth_stone" and b["states"] == {}
              and b.get("val") == 0 and b.get("version") == 18090528,
              "palette[1] 平滑石头 states{} val=0 version=18090528")
    elif backing == "quartz":
        b = palette[1]
        check(b.get("name") == "minecraft:quartz_block"
              and b["states"].get("chisel_type") == "default"
              and b["states"].get("pillar_axis") == "y"
              and b.get("val") == 0 and b.get("version") == 17959425,
              "palette[1] 石英 chisel=default pillar=y val=0 version=17959425")
    bpd = defn["block_position_data"]
    check(len(bpd) == w * h, "block_position_data 条数=%d" % (w * h))
    centers = set()
    for y in range(h):
        for z in range(w):
            index = y * w + z
            row = h - 1 - y
            be = bpd[str(index)]["block_entity_data"]
            check(be.get("id") == "ItemFrame", "格 %d id=ItemFrame" % index)
            item = be["Item"]
            tag = item["tag"]
            uuid = tag["map_uuid"]
            check(item.get("Name") == "minecraft:filled_map"
                  and item.get("Count") == 1, "格 %d filled_map x1" % index)
            check(tag["display"]["Name"] == "%s %d-%d" % (art_name, row + 1, z + 1),
                  "格 %d display.Name=%s" % (index, tag["display"]["Name"]))
            map_rec = entries.get("map_" + str(uuid))
            check(map_rec is not None, "格 %d 地图记录存在 map_%d" % (index, uuid))
            check(len(map_rec) == 65732, "地图记录长 65732")
            m = parse_nbt_root(map_rec)
            check(m["colors"] == quantize(tiles[row * w + z], bits),
                  "格 %d 像素与量化 tile[%d][%d] 一致" % (index, row, z))
            check(m.get("mapId") == uuid and m.get("mapLocked") == 1
                  and m.get("scale") == 0 and m.get("parentMapId") == -1
                  and m.get("width") == 128 and m.get("height") == 128
                  and m.get("dimension") == 0 and m.get("fullyExplored") == 0
                  and m.get("unlimitedTracking") == 0
                  and m.get("decorations") == [],
                  "格 %d 地图字段 mapLocked/scale/parent/尺寸" % index)
            cx, cz = m["xCenter"], m["zCenter"]
            check(cx % 128 == 0 and cz % 128 == 0,
                  "格 %d 中心 %%128==0 (%d,%d)" % (index, cx, cz))
            check(pack_center(cx, cz) not in centers, "格 %d 中心不重复" % index)
            centers.add(pack_center(cx, cz))
    info, edits = manifest_info(db)
    print("  MANIFEST: next_file=%d last_seq=%d edits=%d"
          % (info.next_file, info.last_sequence, edits))
    check(info.next_file == result["_tableNumber"] + 1,
          "MANIFEST next_file = 新表号+1")
    check(info.last_sequence == expected_last_seq,
          "MANIFEST last_sequence = %d（实际 %d）"
          % (expected_last_seq, info.last_sequence))
    check(max(seqs) == expected_last_seq
          and min(seqs) == expected_last_seq - len(seqs) + 1,
          "新表 seq 连续 %d..%d" % (min(seqs), max(seqs)))
    after = aggregate(db, all_new_keys)
    check(after["count"] == before["count"],
          "排除新键后记录数不变 %d" % after["count"])
    check(after["hash"] == before["hash"], "原有记录聚合哈希不变")


# ================= 静态核对 Swift 源码 =================

def static_checks(swift_path, java_path):
    print("[静态] Swift 源码常量/API/文案对照")
    swift = Path(swift_path).read_text(encoding="utf-8")
    java = Path(java_path).read_text(encoding="utf-8")
    constants = ["0xdb4775248b80fb57", "0x82F63B78", "0xa282ead8", "262144",
                 "32768", "65732", "18090528", "17959425", "200064",
                 "COMPRESSION_ZLIB", "CryptoKit", "SystemRandomNumberGenerator",
                 "minecraft:frame", "minecraft:smooth_stone",
                 "minecraft:quartz_block", "minecraft:filled_map",
                 "ItemFrame", "map_uuid", "structuretemplate_",
                 "facing_direction", "item_frame_map_bit",
                 "chisel_type", "pillar_axis", "format_version",
                 "structure_world_origin", "block_position_data",
                 "block_indices", "block_palette", "parentMapId",
                 "mapLocked", "fullyExplored", "unlimitedTracking",
                 "xCenter", "zCenter", "decorations", "colors"]
    for c in constants:
        check(c in swift, "Swift 含常量/字段 " + c)
    for api in ["enum Backing", "case none", "case smoothStone", "case quartz",
                "struct Options", "struct Result", "struct DbInfo",
                "protocol MapArtProgress", "func scanDb", "func importTiles",
                "func estimateDelta", "dbDeltaBytes", "newMapCount",
                "reusedMapCount", "templateNames", "mapCount", "recordCount"]:
        check(api in swift, "Swift 含 API " + api)
    check("import UIKit" not in swift and "import SwiftUI" not in swift,
          "Swift 无 UI 依赖")
    check("canImport(Compression)" in swift and "canImport(CryptoKit)" in swift,
          "Compression/CryptoKit 条件编译")
    # 中文报错文案：Java EngineException 首段字面量应全部出现在 Swift
    java_msgs = set(re.findall(r'new EngineException\("([^"]*)"', java))
    swift_msgs = set(re.findall(r'EngineException\("([^"]*)"', swift))
    # Swift 字符串插值 \(...) 与 Java 拼接在首段上等价，截到插值前比较
    swift_prefixes = {m.split("\\(")[0] for m in swift_msgs}
    # 「导入参数为空」：Java 版 Options 可为 null；Swift 版 Options
    # 非可选、类型系统保证非空，该文案不可达，属预期差异。
    allowed_missing = {"导入参数为空"}
    missing = [m for m in sorted(java_msgs)
               if m not in allowed_missing
               and m not in swift_msgs and m not in swift_prefixes
               and not any(m.startswith(p) and p for p in swift_prefixes)]
    check(not missing, "Java 中文报错文案全部在 Swift 中（缺失：%s）" % missing)
    extra = sorted(m for m in swift_msgs if m not in java_msgs)
    print("  Swift 独有报错文案（IO 包装等）：%s" % extra)
    # SHA-256 回退常量与已知值一致
    k_in_swift = [int(x, 16) for x in re.findall(r"0x[0-9a-f]{8}", swift)
                  if int(x, 16) in SHA256_K]
    check(k_in_swift == SHA256_K, "Swift SHA-256 K 常量表与 FIPS 180-4 一致")
    h_in_swift = [int(x, 16) for x in re.findall(r"0x[0-9a-f]{8}", swift)
                  if int(x, 16) in SHA256_H]
    check(h_in_swift == SHA256_H, "Swift SHA-256 H 初值与 FIPS 180-4 一致")
    # 括号配平（跳过字符串与行注释的粗略扫描）
    depth = {"{": 0, "(": 0, "[": 0}
    pairs = {"}": "{", ")": "(", "]": "["}
    i = 0
    in_str = in_line_comment = False
    while i < len(swift):
        ch = swift[i]
        nxt = swift[i + 1] if i + 1 < len(swift) else ""
        if in_line_comment:
            if ch == "\n":
                in_line_comment = False
        elif in_str:
            if ch == "\\":
                i += 1
            elif ch == '"':
                in_str = False
        elif ch == "/" and nxt == "/":
            in_line_comment = True
        elif ch == '"':
            in_str = True
        elif ch in depth:
            depth[ch] += 1
        elif ch in pairs:
            depth[pairs[ch]] -= 1
            if depth[pairs[ch]] < 0:
                break
        i += 1
    check(all(v == 0 for v in depth.values()),
          "Swift 括号配平 %s" % depth)
    print("  Swift 行数=%d Java 行数=%d"
          % (swift.count("\n") + 1, java.count("\n") + 1))


# ================= 原语验证 =================

def primitive_checks():
    print("[原语] CRC32C / SHA-256 镜像 / inflate 镜像 / stored 编码")
    check(crc32c_raw(b"123456789") == 0xE3069283,
          "CRC32C 已知向量 crc32c(\"123456789\")=0xE3069283")
    check(mask_crc(0) == 0xA282EAD8, "maskCrc(0)=0xa282ead8")
    check(crc32c(4, b"hello") == crc32c_raw(bytes([4]) + b"hello"),
          "crc32c(typeByte+data) 口径")
    for data in [b"", b"abc", b"a" * 100000, bytes(range(256)) * 40]:
        check(sha256_pure(data) == hashlib.sha256(data).digest(),
              "sha256Pure 镜像与 hashlib 一致（len=%d）" % len(data))
    rng = random.Random(20261220)
    samples = [b"", b"\x03\x00", b"hello world" * 100,
               bytes(rng.getrandbits(8) for _ in range(70000)),
               quantize(make_tiles(1, 1, 1)[0], 5),
               build_template(4, 4, "smoothStone", list(range(16)), "海报1"),
               b"\x00" * 100000, bytes([i & 0xFF for i in range(200000)])]
    for idx, data in enumerate(samples):
        for level in (0, 1, 6, 9):
            c = zlib.compressobj(level, zlib.DEFLATED, -15)
            raw = c.compress(data) + c.flush()
            if data:
                check(inflate_pure(raw, "t") == data,
                      "inflatePure 镜像解 zlib level%d 流（样本%d len=%d）"
                      % (level, idx, len(data)))
        stored = deflate_stored(data)
        check(zlib.decompress(stored, -15) == data,
              "deflateStored 编码可被 zlib 原始解压（样本%d）" % idx)
        if data:
            check(inflate_pure(stored, "t") == data,
                  "inflatePure 解 stored 流（样本%d）" % idx)
    # zlib 封装口径：剥头尾+Adler 校验
    wrapped = zlib.compress(b"zlib wrapper test" * 50)
    check(inflate(wrapped, False, "t") == b"zlib wrapper test" * 50,
          "zlib 封装剥头尾解压")
    bad = bytearray(wrapped)
    bad[-1] ^= 0xFF
    try:
        inflate(bytes(bad), False, "t")
        check(False, "Adler 校验应报错")
    except EngineException as e:
        check("表文件解压失败" in str(e), "Adler 不符抛表文件解压失败")
    # NBT 尺寸
    rec = build_map_record(bytes(65536), -12345, 200064, 200064)
    check(len(rec) == 65732, "buildMapRecord 总长 65732")
    f = parse_map_fields(rec)
    check(f["mapLocked"] == 1 and f["scale"] == 0 and f["colorsLen"] == 65536
          and f["xCenter"] == 200064 and f["zCenter"] == 200064,
          "parseMapFields 提取字段正确")
    for backing, expect_sx in [("none", 1), ("smoothStone", 2), ("quartz", 2)]:
        tpl = build_template(4, 4, backing, list(range(100, 116)), "海报1")
        root = parse_nbt_root(tpl)
        check(root["size"] == [expect_sx, 4, 4],
              "模板 size 背板=%s -> [%d,4,4]（原始 %d 字节）"
              % (backing, expect_sx, len(tpl)))
        verify_template(tpl, 4, 4, backing, list(range(100, 116)), "海报1")
        check(True, "verifyTemplate 自校验通过 背板=" + backing)


# ================= 合成小库（照 EngineTest syntheticTests） =================

class CancelProgress:
    def on_progress(self, stage, done, total):
        pass

    def is_cancelled(self):
        return True


def log_record(payload):
    out = bytearray()
    out += struct.pack("<I", mask_crc(crc32c(1, payload)))
    out.append(len(payload) & 0xFF)
    out.append((len(payload) >> 8) & 0xFF)
    out.append(1)
    out += payload
    return bytes(out)


def synthetic_tests(work_root):
    print("[5] 合成小库：去重/复用/取消/MANIFEST padding+分片/.log seq")
    db = os.path.join(work_root, "synthetic-db")
    os.makedirs(db)
    Path(db, "CURRENT").write_bytes(b"MANIFEST-000001\n")
    edit = bytearray()
    edit += varint_enc(2); edit += varint_enc(2)
    edit += varint_enc(3); edit += varint_enc(3)
    edit += varint_enc(4); edit += varint_enc(100)
    manifest = log_record(bytes(edit))
    padded = manifest + b"\x00" * (32765 - len(manifest))
    Path(db, "MANIFEST-000001").write_bytes(padded)
    batch = bytearray(struct.pack("<q", 5000) + struct.pack("<i", 2))
    tpl_key = "structuretemplate_mapart:日志模板".encode("utf-8")
    batch.append(1)
    batch += varint_enc(len(tpl_key)); batch += tpl_key
    batch += varint_enc(3); batch += bytes([1, 2, 3])
    map_key = b"map_424242"
    batch.append(1)
    batch += varint_enc(len(map_key)); batch += map_key
    batch += varint_enc(2); batch += bytes([4, 5])
    Path(db, "000002.log").write_bytes(log_record(bytes(batch)))
    # 旧日志 000001.log（编号 < log_number=2）：游戏已淘汰，扫描应忽略
    old_batch = bytearray(struct.pack("<q", 4000) + struct.pack("<i", 1))
    old_key = "structuretemplate_mapart:旧日志模板".encode("utf-8")
    old_batch.append(1)
    old_batch += varint_enc(len(old_key)); old_batch += old_key
    old_batch += varint_enc(1); old_batch += bytes([9])
    Path(db, "000001.log").write_bytes(log_record(bytes(old_batch)))

    info = scan_db(db)
    check("mapart:日志模板" in info["templateNames"],
          "scanDb 读到 .log 里的模板名")
    check("mapart:旧日志模板" not in info["templateNames"],
          "scanDb 忽略旧日志（编号<log_number）")
    check(info["recordCount"] == 2, "scanDb recordCount 含 .log 条目=2")

    tiles = [solid_tile(1), solid_tile(2), solid_tile(1), solid_tile(2)]
    r1 = import_tiles(db, tiles, Options(2, 2, 8, "mapart:合成1", "合成1", "none"))
    check(r1["newMapCount"] == 2 and r1["reusedMapCount"] == 2,
          "块内去重 new=2 reused=2（实际 %d/%d）"
          % (r1["newMapCount"], r1["reusedMapCount"]))
    check(os.path.isfile(os.path.join(db, "000003.ldb")),
          "新表号=max(next_file,现有+1)=3")
    man, _ = manifest_info(db)
    check(man.next_file == 4, "padding 后 MANIFEST 可解析 next_file=4")
    check(man.last_sequence == 5004,
          "seq 取 .log 基线 5001 起：last_sequence=5004（实际 %d）"
          % man.last_sequence)
    check(os.path.getsize(os.path.join(db, "MANIFEST-000001")) > 32768,
          "MANIFEST 已越过 32KB 块界（padding 生效）")

    r2 = import_tiles(db, tiles,
                      Options(2, 2, 8, "mapart:合成2", "合成2", "smoothStone"))
    check(r2["newMapCount"] == 0 and r2["reusedMapCount"] == 4,
          "复用存档已有地图 new=0 reused=4（实际 %d/%d）"
          % (r2["newMapCount"], r2["reusedMapCount"]))
    man, _ = manifest_info(db)
    check(man.next_file == 5 and man.last_sequence == 5005,
          "仅模板一条：next_file=5 last_sequence=5005")

    snap = file_sizes(db)
    cancelled = False
    try:
        import_tiles(db, tiles, Options(2, 2, 8, "mapart:合成3", "合成3", "none"),
                     CancelProgress())
    except EngineException as e:
        cancelled = str(e) == "已取消"
    check(cancelled, "取消抛 EngineException(已取消)")
    check(file_sizes(db) == snap, "取消后 db 文件不变")

    huge_name = "mapart:" + "a" * 40000
    r3 = import_tiles(db, [solid_tile(3)],
                      Options(1, 1, 5, huge_name, "长名", "none"))
    check(r3["newMapCount"] == 1, "超长模板名导入成功 new=1")
    man, _ = manifest_info(db)
    check(man.next_file == 6 and man.last_sequence == 5007,
          "分片 MANIFEST 可解析 next_file=6 last_sequence=5007（实际 %d/%d）"
          % (man.next_file, man.last_sequence))
    check(huge_name in scan_db(db)["templateNames"], "scanDb 读回超长模板名")

    # 孤儿表：导入后恢复 MANIFEST（模拟新表已写、MANIFEST 未追加
    # 时崩溃）。孤儿表游戏看不见，扫描须忽略：不假撞名、不复用
    # 孤儿地图、recordCount 不虚高；重试同名应成功且新建地图。
    records_before_orphan = scan_db(db)["recordCount"]
    manifest_before_orphan = Path(db, "MANIFEST-000001").read_bytes()
    r_orphan = import_tiles(db, [solid_tile(9)],
                            Options(1, 1, 5, "mapart:孤儿", "孤儿", "none"))
    check(r_orphan["newMapCount"] == 1, "孤儿场景首次导入 new=1")
    Path(db, "MANIFEST-000001").write_bytes(manifest_before_orphan)
    orphan_info = scan_db(db)
    check("mapart:孤儿" not in orphan_info["templateNames"],
          "scanDb 忽略孤儿表模板（不假撞名）")
    check(orphan_info["recordCount"] == records_before_orphan,
          "scanDb recordCount 不含孤儿表条目=%d" % records_before_orphan)
    r_retry = import_tiles(db, [solid_tile(9)],
                           Options(1, 1, 5, "mapart:孤儿", "孤儿", "none"))
    check(r_retry["newMapCount"] == 1 and r_retry["reusedMapCount"] == 0,
          "孤儿同名重试成功且新建地图 new=1 reused=0（实际 %d/%d）"
          % (r_retry["newMapCount"], r_retry["reusedMapCount"]))
    check(os.path.isfile(os.path.join(db, "000007.ldb")),
          "重试新表号避开孤儿文件=7")
    man, _ = manifest_info(db)
    check(man.next_file == 8 and man.last_sequence == 5009,
          "重试后 MANIFEST next_file=8 last_sequence=5009（实际 %d/%d）"
          % (man.next_file, man.last_sequence))


# ================= 网易加解密往返（镜像 SaveCrypto.swift） =================
# 核心移植自存档解密 DecryptEngine：db 文件 4 字节魔数 0x801D3001 +
# 8 字节密钥循环 XOR，默认密钥 "88329851"，自定义密钥用 CURRENT
# 已知明文 "MANIFEST" 反推。*.log/LOCK 加密时不加魔数（LOCK 只判魔数）。

CRYPTO_MAGIC = bytes([0x80, 0x1D, 0x30, 0x01])
CRYPTO_OLD_MAGIC = bytes([0x90, 0x1D, 0x30, 0x01])
CRYPTO_DEFAULT_KEY = b"88329851"


def crypto_xor(data, key):
    return bytes(b ^ key[i % len(key)] for i, b in enumerate(data))


def crypto_is_manifest_name(name):
    lower = name.lower()
    if not lower.startswith("manifest-"):
        return False
    digits = lower[len("manifest-"):]
    return bool(digits) and digits.isdigit()


def crypto_is_magic_checked(name):
    lower = name.lower()
    return (lower in ("current", "lock")
            or crypto_is_manifest_name(name)
            or (lower.endswith(".ldb") and len(lower) > 4)
            or (lower.endswith(".sst") and len(lower) > 4))


def crypto_should_encrypt(name):
    lower = name.lower()
    return (lower == "current"
            or crypto_is_manifest_name(name)
            or (lower.endswith(".ldb") and len(lower) > 4)
            or (lower.endswith(".sst") and len(lower) > 4))


def crypto_validated_manifest_name(data):
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError:
        return None
    body = text
    if body.endswith("\r\n"):
        body = body[:-2]
    elif body.endswith("\n"):
        body = body[:-1]
    if crypto_is_manifest_name(body) and body.startswith("MANIFEST-"):
        return body
    return None


def crypto_resolve_key(current_data):
    if not current_data or not current_data.startswith(CRYPTO_MAGIC):
        raise EngineException("无法识别这个存档的加密密钥")
    payload = current_data[len(CRYPTO_MAGIC):]
    if crypto_xor(payload, CRYPTO_DEFAULT_KEY).startswith(b"MANIFEST-"):
        return CRYPTO_DEFAULT_KEY
    if len(payload) < 9:
        raise EngineException("无法识别这个存档的加密密钥")
    derived = bytes(p ^ k for p, k in zip(payload[:8], b"MANIFEST"))
    if not crypto_xor(payload, derived).startswith(b"MANIFEST-"):
        raise EngineException("无法识别这个存档的加密密钥")
    return derived


def crypto_inspect(files, level_dat_size):
    """files: {db 直接子文件名: bytes}。镜像 SaveCrypto.inspect。"""
    encrypted_names = []
    current_data = None
    for name, data in files.items():
        if not crypto_is_magic_checked(name):
            continue
        if name.lower() == "current" and len(data) > 64 * 1024:
            raise EngineException("db/CURRENT 文件异常过大")
        if data.startswith(CRYPTO_OLD_MAGIC):
            raise EngineException("检测到旧版加密（AES）")
        if data.startswith(CRYPTO_MAGIC):
            encrypted_names.append(name)
            if name.lower() == "current":
                current_data = data
    if not encrypted_names:
        return False, None, []
    if level_dat_size <= 0:
        raise EngineException("没有找到完整的 level.dat")
    if all(len(files[n]) <= len(CRYPTO_MAGIC) for n in encrypted_names):
        return True, CRYPTO_DEFAULT_KEY, encrypted_names
    key = crypto_resolve_key(current_data)
    plain_current = crypto_xor(current_data[len(CRYPTO_MAGIC):], key)
    manifest_name = crypto_validated_manifest_name(plain_current)
    if manifest_name is None:
        raise EngineException("db/CURRENT 指向的 MANIFEST 不合法")
    manifest = next((files[n] for n in files
                     if n.lower() == manifest_name.lower()), None)
    manifest_size = 0
    if manifest is not None:
        manifest_size = len(manifest) - (
            len(CRYPTO_MAGIC)
            if any(n.lower() == manifest_name.lower()
                   for n in encrypted_names) else 0)
    if manifest is None or manifest_size <= 0:
        raise EngineException("db/CURRENT 指向的 MANIFEST 不存在")
    return True, key, encrypted_names


def crypto_encrypt_files(files, key):
    return {name: (CRYPTO_MAGIC + crypto_xor(data, key)
                   if crypto_should_encrypt(name) else data)
            for name, data in files.items()}


def crypto_decrypt_files(files, key, encrypted_names):
    out = {}
    for name, data in files.items():
        if name in encrypted_names:
            assert data.startswith(CRYPTO_MAGIC)
            out[name] = crypto_xor(data[len(CRYPTO_MAGIC):], key)
        else:
            out[name] = data
    return out


def crypto_tests(work_root):
    print("[6] 网易加解密往返：默认/自定义密钥、旧魔数、混合、空正文、"
          "三格式 zip、注入备份/回滚/恢复")
    import io
    import zipfile

    plain = {
        "CURRENT": b"MANIFEST-000001\n",
        "MANIFEST-000001": bytes(range(256)) * 3,
        "000003.ldb": bytes((i * 37 + 11) % 256 for i in range(5000)),
        "000004.sst": b"sst-payload" * 40,
        # .log 明文且前 4 字节恰好撞魔数：不能被判加密/XOR 损坏
        "000005.log": CRYPTO_MAGIC + b"log-plain-payload",
        "LOCK": b"",
    }
    level_size = 128

    # 明文识别
    enc, key, names = crypto_inspect(plain, level_size)
    check(not enc and key is None and names == [],
          "明文 db 识别为未加密（.log 撞魔数不误判）")

    # 默认密钥往返
    encrypted = crypto_encrypt_files(plain, CRYPTO_DEFAULT_KEY)
    check(encrypted["CURRENT"].startswith(CRYPTO_MAGIC),
          "加密后 CURRENT 带魔数头 0x801D3001")
    check(encrypted["000005.log"] == plain["000005.log"]
          and encrypted["LOCK"] == plain["LOCK"],
          "加密不碰 .log / LOCK（与存档解密口径一致）")
    enc, key, names = crypto_inspect(encrypted, level_size)
    check(enc and key == CRYPTO_DEFAULT_KEY,
          "默认密钥存档识别加密且密钥=88329851")
    check(crypto_decrypt_files(encrypted, key, names) == plain,
          "默认密钥解密往返逐字节还原")

    # 自定义密钥往返（CURRENT 明文反推）
    custom_key = b"Kotiya!!"
    encrypted_custom = crypto_encrypt_files(plain, custom_key)
    enc, key, names = crypto_inspect(encrypted_custom, level_size)
    check(enc and key == custom_key,
          "自定义密钥由 CURRENT 已知明文反推出（实际 %r）" % (key,))
    check(crypto_decrypt_files(encrypted_custom, key, names) == plain,
          "自定义密钥解密往返逐字节还原")
    # 回加密用同一把自定义密钥，往返闭合
    re_encrypted = crypto_encrypt_files(
        crypto_decrypt_files(encrypted_custom, key, names), key)
    check(re_encrypted == encrypted_custom,
          "自定义密钥回加密与原加密包逐字节一致")

    # 长 MANIFEST 号（payload 超 8 字节循环校验）
    plain_long = dict(plain)
    plain_long["CURRENT"] = b"MANIFEST-000123\n"
    plain_long["MANIFEST-000123"] = plain_long.pop("MANIFEST-000001")
    enc_long = crypto_encrypt_files(plain_long, custom_key)
    enc, key, names = crypto_inspect(enc_long, level_size)
    check(key == custom_key
          and crypto_decrypt_files(enc_long, key, names) == plain_long,
          "长 MANIFEST 号自定义密钥反推+往返")

    # 旧版 AES 魔数明确报错
    old = dict(encrypted)
    old["000003.ldb"] = CRYPTO_OLD_MAGIC + old["000003.ldb"][4:]
    try:
        crypto_inspect(old, level_size)
        check(False, "旧版加密应报错")
    except EngineException as e:
        check("旧版加密" in str(e), "旧版 AES 魔数明确报错")

    # 混合状态：CURRENT 明文、ldb 加密 -> 密钥识别不了，不盲用默认密钥
    mixed = dict(plain)
    mixed["000003.ldb"] = encrypted["000003.ldb"]
    try:
        crypto_inspect(mixed, level_size)
        check(False, "混合状态应报错")
    except EngineException as e:
        check("密钥" in str(e), "混合状态（CURRENT 明文）报未知密钥")

    # CURRENT 正文不是 MANIFEST：默认/反推都解不出 -> 未知密钥
    garbage = dict(encrypted)
    garbage["CURRENT"] = CRYPTO_MAGIC + crypto_xor(
        b"GARBAGE!!\n", CRYPTO_DEFAULT_KEY)
    try:
        crypto_inspect(garbage, level_size)
        check(False, "坏 CURRENT 应报错")
    except EngineException as e:
        check("密钥" in str(e), "坏 CURRENT 报未知密钥不产出垃圾")

    # CURRENT 指向不存在的 MANIFEST -> 明确报错
    missing = crypto_encrypt_files(
        {**plain, "CURRENT": b"MANIFEST-000099\n"}, CRYPTO_DEFAULT_KEY)
    try:
        crypto_inspect(missing, level_size)
        check(False, "MANIFEST 缺失应报错")
    except EngineException as e:
        check("MANIFEST" in str(e), "CURRENT 指向缺失 MANIFEST 明确报错")

    # 全空正文（只有魔数头）：默认密钥往返闭合
    empty_enc = {name: CRYPTO_MAGIC for name in
                 ("CURRENT", "MANIFEST-000001", "000003.ldb")}
    enc, key, names = crypto_inspect(empty_enc, level_size)
    check(enc and key == CRYPTO_DEFAULT_KEY
          and crypto_decrypt_files(empty_enc, key, names)
          == {name: b"" for name in empty_enc},
          "全空正文加密文件默认密钥往返闭合")

    # 三格式 zip 往返：加密 zip / 解密 zip / .mcworld 内容口径
    def pack_world(db_files):
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as zf:
            zf.writestr("level.dat", b"L" * level_size)
            zf.writestr("levelname.txt", "海报1")
            for name, data in db_files.items():
                zf.writestr("db/" + name, data)
        return buf.getvalue()

    def unpack_db(blob):
        with zipfile.ZipFile(io.BytesIO(blob)) as zf:
            return {n[3:]: zf.read(n) for n in zf.namelist()
                    if n.startswith("db/")}

    for label, db_files, expect_enc in (
            ("网易加密 zip", encrypted_custom, True),
            ("解密 zip", plain, False),
            (".mcworld", plain, False)):
        blob = pack_world(db_files)
        got = unpack_db(blob)
        enc, key, names = crypto_inspect(got, level_size)
        check(enc == expect_enc, "%s 按 db 魔数识别 encrypted=%s"
              % (label, expect_enc))
        if expect_enc:
            check(crypto_decrypt_files(got, key, names) == plain,
                  "%s 解密后与明文一致" % label)
        else:
            check(got == plain, "%s 明文直读一致" % label)

    # 直接注入镜像：备份 .bak -> 临时校验 -> 原子替换；校验失败回滚；
    # 恢复备份写回。镜像 SaveCrypto.inject/restoreBackup 顺序。
    inject_dir = os.path.join(work_root, "inject")
    os.makedirs(inject_dir)
    target = os.path.join(inject_dir, "海报1.zip")
    original_blob = pack_world(encrypted_custom)
    Path(target).write_bytes(original_blob)

    def verify_blob(blob, expect_encrypted):
        got = unpack_db(blob)
        enc, _k, _n = crypto_inspect(got, level_size)
        if enc != expect_encrypted:
            raise EngineException("打包结果格式与预期不一致")
        return enc

    def inject(produced_blob, expect_encrypted):
        backup = target + ".bak"
        # 1) 临时校验，失败不碰原文件、也不覆盖旧 .bak
        tmp_inj = os.path.join(inject_dir, ".注入中-test")
        Path(tmp_inj).write_bytes(produced_blob)
        try:
            verify_blob(Path(tmp_inj).read_bytes(), expect_encrypted)
        except Exception:
            os.remove(tmp_inj)
            raise
        # 2) 备份（只留最近一份）
        tmp_bak = os.path.join(inject_dir, ".备份中-test")
        Path(tmp_bak).write_bytes(Path(target).read_bytes())
        os.replace(tmp_bak, backup)
        # 3) 原子替换
        os.replace(tmp_inj, target)
        return backup

    new_blob = pack_world(crypto_encrypt_files(
        {**plain, "000003.ldb": b"new-map-art" * 100}, custom_key))
    backup = inject(new_blob, True)
    check(Path(target).read_bytes() == new_blob,
          "注入后原文件为新包")
    check(Path(backup).read_bytes() == original_blob,
          "注入前 .bak 备份为原文件（海报1.zip.bak）")

    # 校验失败（坏包/格式不符）回滚：原文件保持注入后状态不被坏包覆盖
    before = Path(target).read_bytes()
    for bad_blob, expect_enc, label in (
            (b"not a zip at all", True, "坏包"),
            (pack_world(plain), True, "明文包冒充加密格式")):
        try:
            inject(bad_blob, expect_enc)
            check(False, label + "注入应被校验拦下")
        except Exception:
            check(Path(target).read_bytes() == before,
                  label + "校验失败不碰原文件（回滚）")

    # 恢复备份：.bak 写回，.bak 保留
    tmp_restore = os.path.join(inject_dir, ".恢复中-test")
    Path(tmp_restore).write_bytes(Path(backup).read_bytes())
    verify_blob(Path(tmp_restore).read_bytes(), True)
    os.replace(tmp_restore, target)
    check(Path(target).read_bytes() == original_blob
          and os.path.isfile(backup),
          "恢复备份写回原文件且 .bak 保留")

    # 静态核对 Swift 侧：GPL 头、魔数/密钥、注入入口、默认另外导出、
    # 闪退回退项不加回、版本 0.2.5 (16)
    here = Path(__file__).resolve().parent
    crypto_swift = (here.parent / "App" / "SaveCrypto.swift").read_text(
        encoding="utf-8")
    content_swift = (here.parent / "App" / "ContentView.swift").read_text(
        encoding="utf-8")
    zip_swift = (here.parent / "App" / "ZipArchive.swift").read_text(
        encoding="utf-8")
    project_yml = (here.parent / "project.yml").read_text(encoding="utf-8")
    for needle, label in (
            ("GPL-3.0", "SaveCrypto 文件头 GPL-3.0 声明"),
            ("kotiyaNH/save-decrypt", "SaveCrypto 注明移植自存档解密"),
            ("0x80, 0x1D, 0x30, 0x01", "魔数 0x801D3001"),
            ('"88329851"', "默认密钥 88329851"),
            ("MANIFEST", "CURRENT 已知明文反推"),
            ("func inject(", "直接注入入口"),
            ("func restoreBackup(", "恢复备份入口"),
            ('+ ".bak"', ".bak 备份命名"),
            ("replaceItemAt", "原子替换"),
            ("verifyArchive", "注入前临时校验"),
            ("isInAppFiles", "仅应用文件区可注入判定"),
            ("-地图画-加密.zip", "加密导出命名"),
            ("-地图画.mcworld", ".mcworld 导出命名")):
        check(needle in crypto_swift, "静态: " + label)
    for needle, label in (
            ("writeMode: SaveWriteMode = .exportCopy", "默认另外导出"),
            ("exportFormat = format", "导出默认跟随导入格式"),
            ("canInject", "外部文件注入置灰判定"),
            ("confirmExportAction", "注入二次确认"),
            ("prepareOutput", "改格式重新打包"),
            ("decryptInPlace", "导入自动解密"),
            ("网易加密存档", "导入格式文案")):
        check(needle in content_swift, "静态: " + label)
    check("fileOverride" in zip_swift, "静态: 打包加密顶替钩子")
    check("存档解密导出" not in zip_swift
          and "解密后的存档" not in zip_swift,
          "静态: 旧错误文案已更新（不再要求先解密）")
    for banned in ("keyboardShortcut", "ViewThatFits",
                   "Picker(selection", ".pickerStyle(.segmented)"):
        check(banned not in content_swift
              and banned not in crypto_swift,
              "静态: 闪退回退项未加回 %s" % banned)
    check('MARKETING_VERSION: "0.2.5"' in project_yml
          and 'CURRENT_PROJECT_VERSION: "16"' in project_yml,
          "静态: 版本 v0.2.5 build 16")


# ================= 主流程 =================

def main():
    home = os.path.expanduser("~")
    src_db = sys.argv[1] if len(sys.argv) > 1 else os.path.join(
        home, "workspace/minecraft-map-art-import/prototype-db/db")
    here = Path(__file__).resolve().parent
    swift_path = here.parent / "App" / "MapArtEngine.swift"
    # 同仓整合后安卓引擎在 ../../android/；兼容旧的独立源码目录
    java_candidates = [
        here.parent.parent / "android/app/src/main/java/ci/kz/kotiya/mapart"
        "/engine/MapArtEngine.java",
        Path(home) / ("workspace/map-art-import-android-src/app/src/"
                      "main/java/ci/kz/kotiya/mapart/engine/"
                      "MapArtEngine.java"),
    ]
    java_path = next((c for c in java_candidates if c.exists()),
                     java_candidates[0])
    static_checks(swift_path, java_path)
    primitive_checks()

    src_snapshot = file_sizes(src_db)
    # 工作副本放脚本同目录（与源 db 同文件系统才能硬链接大表；
    # 本机 /tmp 仅 512M 且常被占满）。成功后整目录删除。
    work_root = str(here / ".verify-work")
    if os.path.exists(work_root):
        shutil.rmtree(work_root)
    db = os.path.join(work_root, "db")
    # 大表文件用硬链接省 /tmp 空间（引擎从不改写已有 .ldb，只新建表 +
    # 追加 MANIFEST）；MANIFEST 与其余小文件真复制，源本体不受影响。
    # 跨文件系统硬链接失败时退回真复制。
    os.makedirs(db)
    for name in os.listdir(src_db):
        src = os.path.join(src_db, name)
        dst = os.path.join(db, name)
        if not os.path.isfile(src):
            continue
        if name.endswith((".ldb", ".sst")):
            try:
                os.link(src, dst)
                continue
            except OSError:
                pass
        shutil.copy2(src, dst)
    print("源 db（只读）: " + src_db)
    print("临时副本: " + db)

    before = aggregate(db, set())
    man_before, edits_before = manifest_info(db)
    bytes_before = db_bytes(db)
    max_existing = max(file_number_of(n) for n in os.listdir(db))
    print("基线: records=%d maxSeq=%d manifest(next_file=%d last_seq=%d "
          "edits=%d) dbBytes=%d maxFileNum=%d 聚合哈希=%s"
          % (before["count"], before["maxSeq"], man_before.next_file,
             man_before.last_sequence, edits_before, bytes_before,
             max_existing, before["hash"]))
    seq_base = max(before["maxSeq"], man_before.last_sequence, log_max_seq(db))
    print("seq 基线(三者取 max) = %d" % seq_base)
    print("存档块压缩类型统计（type:块数）: %s" % BLOCK_TYPE_STATS)
    # 真实块喂给 inflate 镜像
    for ctype, raw, decoded in RAW_BLOCK_SAMPLES:
        payload = raw if ctype == 4 else raw[2:-4]
        check(inflate_pure(payload, "sample") == decoded,
              "inflatePure 镜像解 prototype-db 真实块 type=%d（%d->%d 字节）"
              % (ctype, len(raw), len(decoded)))

    info = scan_db(db)
    print("scanDb: templates=%d mapCount=%d recordCount=%d"
          % (len(info["templateNames"]), info["mapCount"], info["recordCount"]))
    check(info["recordCount"] == before["count"],
          "scanDb.recordCount 与独立扫描一致")
    check(info["mapCount"] == len(before["mapIds"]),
          "scanDb.mapCount 与独立扫描一致")
    check("mapart:海报1" not in info["templateNames"], "scanDb 无待导入模板名")

    all_new_keys = set()
    expected_last_seq = seq_base

    print("[1] 4x4 quantBits=5 smoothStone mapart:海报1")
    tiles4 = make_tiles(4, 4, 1)
    uniq = {sha256_hex(quantize(t, 5)) for t in tiles4}
    check(len(uniq) == 16, "4x4 量化后 16 块互不相同")
    o1 = Options(4, 4, 5, "mapart:海报1", "海报1", "smoothStone")
    estimate = estimate_delta(tiles4, o1)
    print("  estimateDelta = %d 字节" % estimate)
    check(estimate > 0, "estimateDelta > 0")
    b0 = db_bytes(db)
    r1 = import_tiles(db, tiles4, o1)
    expected_last_seq += 17
    delta1 = db_bytes(db) - b0
    check(r1["newMapCount"] == 16, "newMapCount=16（实际 %d）" % r1["newMapCount"])
    check(r1["reusedMapCount"] == 0, "reusedMapCount=0")
    verify_imported(db, r1, tiles4, 4, 4, 5, "mapart:海报1", "海报1",
                    "smoothStone", before, all_new_keys, expected_last_seq)
    check(len(all_new_keys) == 17, "新键 17 条（16 地图 + 1 模板）")
    print("  db 增量实测=%d Result.dbDeltaBytes=%d estimate=%d "
          "（安卓 AWT 测试图实测 26259，本测试图不同）"
          % (delta1, r1["dbDeltaBytes"], estimate))
    check(r1["dbDeltaBytes"] == delta1, "Result.dbDeltaBytes 与实测增量一致")

    print("[2] 同名再导入应报错且 db 不变")
    snap = file_sizes(db)
    man_hash = sha256_hex(Path(read_manifest(db).file).read_bytes())
    threw = False
    try:
        import_tiles(db, tiles4, o1)
    except EngineException as e:
        threw = True
        print("  收到 EngineException: " + str(e))
        check("模板名已存在" in str(e), "撞名报错信息正确")
    check(threw, "撞名导入抛 EngineException")
    check(file_sizes(db) == snap, "撞名后文件清单/大小不变")
    check(sha256_hex(Path(read_manifest(db).file).read_bytes()) == man_hash,
          "撞名后 MANIFEST 字节不变")

    print("[3] 2x2 quantBits=5 none mapart:无背板1（同一副本连续导入）")
    tiles2a = make_tiles(2, 2, 2)
    o2 = Options(2, 2, 5, "mapart:无背板1", "无背板1", "none")
    b0 = db_bytes(db)
    r2 = import_tiles(db, tiles2a, o2)
    expected_last_seq += 5
    check(r2["newMapCount"] == 4, "newMapCount=4")
    check(r2["_tableNumber"] == r1["_tableNumber"] + 1,
          "文件号递增 %d -> %d" % (r1["_tableNumber"], r2["_tableNumber"]))
    verify_imported(db, r2, tiles2a, 2, 2, 5, "mapart:无背板1", "无背板1",
                    "none", before, all_new_keys, expected_last_seq)
    print("  db 增量实测=%d" % (db_bytes(db) - b0))
    check(r2["dbDeltaBytes"] == db_bytes(db) - b0,
          "无背板 dbDeltaBytes 与实测一致")

    print("[4] 2x2 quantBits=4 quartz mapart:石英1")
    tiles2b = make_tiles(2, 2, 3)
    o3 = Options(2, 2, 4, "mapart:石英1", "石英1", "quartz")
    b0 = db_bytes(db)
    r3 = import_tiles(db, tiles2b, o3)
    expected_last_seq += 5
    check(r3["newMapCount"] == 4, "newMapCount=4")
    check(r3["_tableNumber"] == r2["_tableNumber"] + 1,
          "文件号递增 %d -> %d" % (r2["_tableNumber"], r3["_tableNumber"]))
    verify_imported(db, r3, tiles2b, 2, 2, 4, "mapart:石英1", "石英1",
                    "quartz", before, all_new_keys, expected_last_seq)
    print("  db 增量实测=%d" % (db_bytes(db) - b0))
    check(r3["dbDeltaBytes"] == db_bytes(db) - b0,
          "石英 dbDeltaBytes 与实测一致")

    synthetic_tests(work_root)
    crypto_tests(work_root)

    info_after = scan_db(db)
    print("导入后 scanDb: templates=%d mapCount=%d recordCount=%d"
          % (len(info_after["templateNames"]), info_after["mapCount"],
             info_after["recordCount"]))
    check({"mapart:海报1", "mapart:无背板1", "mapart:石英1"}
          <= info_after["templateNames"], "scanDb 含 3 个新模板")
    check(info_after["mapCount"] == info["mapCount"] + 24, "mapCount 增加 24")
    check(info_after["recordCount"] == before["count"] + 27,
          "recordCount 增加 27（17+5+5）")
    print("db 总增量: %d -> %d (+%d)"
          % (bytes_before, db_bytes(db), db_bytes(db) - bytes_before))
    check(file_sizes(src_db) == src_snapshot, "源 prototype-db 未被修改")
    shutil.rmtree(work_root)
    print("ALL PASS, checks=%d, 临时副本已清理（%s）" % (CHECKS, work_root))


if __name__ == "__main__":
    main()
