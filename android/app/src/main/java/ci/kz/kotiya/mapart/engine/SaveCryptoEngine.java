/*
 * Copyright (C) 2026 kotiya
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 *
 * 移植自公开仓 kotiyaNH/save-decrypt 安卓引擎核心（SaveDecryptEngine，
 * GPL-3.0），改包名并适配地图画导入：只做 db 目录的魔数识别、
 * 解密/加密变换与 zip 结构校验，不做整包重排（顶层文件夹、额外
 * 文件由地图画的解压/打包流程原样保留）。
 */
package ci.kz.kotiya.mapart.engine;

import java.io.BufferedInputStream;
import java.io.BufferedOutputStream;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.util.ArrayList;
import java.util.Enumeration;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.function.BooleanSupplier;
import java.util.zip.ZipEntry;
import java.util.zip.ZipException;
import java.util.zip.ZipFile;

/**
 * 网易存档加解密核心。
 *
 * 网易版在标准基岩版 LevelDB 文件（db/CURRENT、MANIFEST-*、*.ldb、
 * *.sst、LOCK）前加 4 字节魔数头 0x801D3001，正文用 8 字节密钥
 * 循环 XOR。默认密钥 ASCII "88329851"；解不出 CURRENT 时用已知
 * 明文 "MANIFEST" 反推自定义密钥。旧版加密头 0x901D3001（AES）
 * 只识别报错，不解密。
 *
 * 加密范围与存档解密样本一致：CURRENT / MANIFEST-* / *.ldb / *.sst
 * （不含 LOCK/.log）；解密范围含 LOCK（带魔数就解）。
 */
public final class SaveCryptoEngine {

    public static final byte[] MAGIC = {(byte) 0x80, 0x1D, 0x30, 0x01};
    public static final byte[] OLD_MAGIC = {(byte) 0x90, 0x1D, 0x30, 0x01};
    public static final byte[] DEFAULT_KEY =
            "88329851".getBytes(StandardCharsets.US_ASCII);

    static final int MAX_CURRENT_SIZE = 64 * 1024;
    private static final int BUFFER = 128 * 1024;

    public static final class EngineException extends IOException {
        public EngineException(String message) { super(message); }
    }

    /** db 魔数识别结果：encrypted=false 即解密 zip/.mcworld。 */
    public static final class Detection {
        public boolean encrypted;
        public int encryptedCount;
        /** 密钥文本（可打印 ASCII 原样，否则 16 位十六进制）；明文为空串。 */
        public String keyText = "";
    }

    private SaveCryptoEngine() {}

    // ---------- 文件名分类（与存档解密引擎同口径） ----------

    private static boolean isManifestName(String name) {
        String lower = name.toLowerCase(Locale.ROOT);
        if (!lower.startsWith("manifest-")) return false;
        String digits = lower.substring("manifest-".length());
        if (digits.isEmpty()) return false;
        for (int i = 0; i < digits.length(); i++) {
            char c = digits.charAt(i);
            if (c < '0' || c > '9') return false;
        }
        return true;
    }

    /** 判魔数/解密范围：CURRENT / MANIFEST-* / LOCK / *.ldb / *.sst（.log 明文除外）。 */
    public static boolean isMagicCheckedDbFile(String name) {
        String lower = name.toLowerCase(Locale.ROOT);
        return lower.equals("current") || lower.equals("lock")
                || isManifestName(name)
                || (lower.endsWith(".ldb") && lower.length() > 4)
                || (lower.endsWith(".sst") && lower.length() > 4);
    }

    /** 加密范围：CURRENT / MANIFEST-* / *.ldb / *.sst（不含 LOCK/.log，与样本一致）。 */
    public static boolean shouldEncryptDbFile(String name) {
        String lower = name.toLowerCase(Locale.ROOT);
        return lower.equals("current") || isManifestName(name)
                || (lower.endsWith(".ldb") && lower.length() > 4)
                || (lower.endsWith(".sst") && lower.length() > 4);
    }

    // ---------- 密钥 ----------

    public static byte[] parseKey(String keyText) throws EngineException {
        if (keyText == null) return DEFAULT_KEY.clone();
        byte[] raw = keyText.getBytes(StandardCharsets.UTF_8);
        if (raw.length == 8) return raw;
        String trimmed = keyText.trim();
        if (trimmed.isEmpty()) return DEFAULT_KEY.clone();
        byte[] trimmedBytes = trimmed.getBytes(StandardCharsets.UTF_8);
        if (trimmedBytes.length == 8) return trimmedBytes;
        if (trimmed.length() == 16 && isHex(trimmed)) {
            byte[] bytes = new byte[8];
            for (int i = 0; i < 8; i++) {
                bytes[i] = (byte) Integer.parseInt(
                        trimmed.substring(i * 2, i * 2 + 2), 16);
            }
            return bytes;
        }
        throw new EngineException(
                "密钥需要是 8 个字节（英文字符）或扫描出的 16 位十六进制，留空使用默认密钥。");
    }

    private static boolean isHex(String s) {
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            boolean ok = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')
                    || (c >= 'A' && c <= 'F');
            if (!ok) return false;
        }
        return true;
    }

    public static String keyDescription(byte[] key) {
        boolean printable = true;
        for (byte b : key) {
            if (b < 0x20 || b >= 0x7F) printable = false;
        }
        if (printable) return new String(key, StandardCharsets.US_ASCII);
        StringBuilder sb = new StringBuilder();
        for (byte b : key) sb.append(String.format(Locale.ROOT, "%02X", b));
        return sb.toString();
    }

    private static boolean startsWith(byte[] data, byte[] prefix) {
        if (data.length < prefix.length) return false;
        for (int i = 0; i < prefix.length; i++) {
            if (data[i] != prefix[i]) return false;
        }
        return true;
    }

    private static byte[] xorCopy(byte[] data, int offset, byte[] key) {
        byte[] out = new byte[data.length - offset];
        for (int i = 0; i < out.length; i++) {
            out[i] = (byte) (data[offset + i] ^ key[i % key.length]);
        }
        return out;
    }

    /** 流式 XOR：position 是正文内偏移（周期对齐），buf 原地变换。 */
    public static void xorInto(byte[] buf, int offset, int length,
                               long position, byte[] key) {
        for (int i = 0; i < length; i++) {
            buf[offset + i] = (byte) (buf[offset + i]
                    ^ key[(int) ((position + i) % key.length)]);
        }
    }

    /**
     * 由加密 CURRENT 反推密钥：先试默认密钥，解不出再用已知明文
     * "MANIFEST" 逐字节反推 8 字节自定义密钥，并验证第 9 字节为 '-'。
     */
    private static byte[] resolveKey(byte[] currentData) throws EngineException {
        if (currentData == null || !startsWith(currentData, MAGIC)) {
            throw new EngineException(
                    "无法识别这个存档的加密密钥，可能不是网易版存档，或格式已更新。");
        }
        byte[] plain = xorCopy(currentData, MAGIC.length, DEFAULT_KEY);
        if (startsWith(plain, "MANIFEST-".getBytes(StandardCharsets.US_ASCII))) {
            return DEFAULT_KEY.clone();
        }
        int payload = currentData.length - MAGIC.length;
        if (payload < 9) {
            throw new EngineException(
                    "无法识别这个存档的加密密钥，可能不是网易版存档，或格式已更新。");
        }
        byte[] known = "MANIFEST".getBytes(StandardCharsets.US_ASCII);
        byte[] derived = new byte[8];
        for (int i = 0; i < 8; i++) {
            derived[i] = (byte) (currentData[MAGIC.length + i] ^ known[i]);
        }
        byte[] check = xorCopy(currentData, MAGIC.length, derived);
        if (!startsWith(check, "MANIFEST-".getBytes(StandardCharsets.US_ASCII))) {
            throw new EngineException(
                    "无法识别这个存档的加密密钥，可能不是网易版存档，或格式已更新。");
        }
        return derived;
    }

    /** CURRENT 全文恰好 MANIFEST-<数字> 加可选单个换行时返回所指 MANIFEST 名。 */
    private static String validatedManifestName(byte[] data) {
        String text = new String(data, StandardCharsets.UTF_8);
        String body = text;
        if (body.endsWith("\r\n")) body = body.substring(0, body.length() - 2);
        else if (body.endsWith("\n")) body = body.substring(0, body.length() - 1);
        if (isManifestName(body) && body.startsWith("MANIFEST-")) return body;
        return null;
    }

    // ---------- db 目录识别 / 解密 / 加密 ----------

    private static byte[] readUpTo(File file, int maxBytes) throws IOException {
        try (InputStream in = new BufferedInputStream(new FileInputStream(file))) {
            ByteArrayOutputStream out = new ByteArrayOutputStream();
            byte[] buf = new byte[8192];
            int n;
            while (out.size() < maxBytes && (n = in.read(buf)) > 0) {
                int take = Math.min(n, maxBytes - out.size());
                out.write(buf, 0, take);
            }
            return out.toByteArray();
        }
    }

    private static List<File> dbFiles(File dbDir) {
        List<File> files = new ArrayList<>();
        File[] children = dbDir.listFiles();
        if (children != null) {
            for (File child : children) {
                if (child.isFile()) files.add(child);
            }
        }
        return files;
    }

    /**
     * 按 db 文件魔数识别格式（不看后缀）：任一魔数范围文件带新魔数
     * 即网易加密，并反推密钥、校验 CURRENT 指向的 MANIFEST 存在；
     * 带旧魔数直接报旧版加密（不冒充损坏）；全明文即解密存档。
     */
    public static Detection detectDb(File dbDir) throws IOException {
        File current = new File(dbDir, "CURRENT");
        if (!current.isFile()) {
            throw new EngineException("存档缺少 db/CURRENT 文件，不是完整的 LevelDB 目录");
        }
        if (current.length() > MAX_CURRENT_SIZE) {
            throw new EngineException(
                    "db/CURRENT 文件异常过大（超过 64KB），存档可能已损坏，无法可靠处理。");
        }
        byte[] currentData = readUpTo(current, MAX_CURRENT_SIZE);
        Detection result = new Detection();
        boolean hasNonEmptyPayload = false;
        for (File file : dbFiles(dbDir)) {
            if (!isMagicCheckedDbFile(file.getName())) continue;
            byte[] head = file.getName().equals("CURRENT")
                    ? currentData : readUpTo(file, MAGIC.length);
            if (startsWith(head, OLD_MAGIC)) {
                throw new EngineException(
                        "检测到旧版网易加密（AES 头），这种存档目前无法解密，换一份新版网易存档再试。");
            }
            if (startsWith(head, MAGIC)) {
                result.encryptedCount++;
                if (file.length() > MAGIC.length) hasNonEmptyPayload = true;
            }
        }
        result.encrypted = result.encryptedCount > 0;
        if (!result.encrypted) return result;
        if (!startsWith(currentData, MAGIC)) {
            // 部分文件加密但 CURRENT 明文：反推不出密钥，不能瞎解
            throw new EngineException(
                    "无法识别这个存档的加密密钥，可能不是网易版存档，或格式已更新。");
        }
        if (!hasNonEmptyPayload) {
            result.keyText = keyDescription(DEFAULT_KEY);
            return result;
        }
        byte[] key = resolveKey(currentData);
        String manifestName = validatedManifestName(
                xorCopy(currentData, MAGIC.length, key));
        File manifest = manifestName == null ? null : new File(dbDir, manifestName);
        long manifestEffective = manifest == null ? 0 : manifest.length()
                - (startsWith(readUpTo(manifest, MAGIC.length), MAGIC)
                        ? MAGIC.length : 0);
        if (manifestName == null || !manifest.isFile() || manifestEffective <= 0) {
            throw new EngineException(
                    "db/CURRENT 指向的 MANIFEST 不存在或内容不合法，存档可能已损坏，无法可靠处理。");
        }
        result.keyText = keyDescription(key);
        return result;
    }

    private static void checkCancelled(BooleanSupplier cancelled) {
        if (cancelled != null && cancelled.getAsBoolean()) {
            throw new java.util.concurrent.CancellationException("已取消");
        }
    }

    /**
     * 单文件变换落盘：写同目录临时文件、fsync 后原子改名替换。
     * decrypt=true 跳过魔数头并 XOR；false 写魔数头再 XOR。
     */
    private static void transformFile(File file, boolean decrypt, byte[] key,
                                      BooleanSupplier cancelled) throws IOException {
        File tmp = new File(file.getParentFile(),
                ".地图画变换中-" + file.getName() + ".tmp");
        try {
            try (InputStream in = new BufferedInputStream(new FileInputStream(file));
                 FileOutputStream fos = new FileOutputStream(tmp);
                 OutputStream out = new BufferedOutputStream(fos)) {
                if (!decrypt) out.write(MAGIC);
                byte[] buf = new byte[BUFFER];
                long skip = decrypt ? MAGIC.length : 0;
                long position = 0;
                int n;
                while ((n = in.read(buf)) > 0) {
                    checkCancelled(cancelled);
                    int start = 0;
                    if (skip > 0) {
                        int skipped = (int) Math.min(skip, n);
                        start = skipped;
                        skip -= skipped;
                    }
                    if (start >= n) continue;
                    int length = n - start;
                    xorInto(buf, start, length, position, key);
                    position += length;
                    out.write(buf, start, length);
                }
                out.flush();
                fos.getChannel().force(true);
            }
            Files.move(tmp.toPath(), file.toPath(),
                    StandardCopyOption.REPLACE_EXISTING);
        } catch (IOException | RuntimeException e) {
            //noinspection ResultOfMethodCallIgnored
            tmp.delete();
            throw e;
        }
    }

    /** 把解压副本里的网易加密 db 文件就地解密（只动带魔数的文件）。 */
    public static void decryptDbInPlace(File dbDir, Detection detection,
                                        BooleanSupplier cancelled)
            throws IOException {
        byte[] key = parseKey(detection.keyText);
        for (File file : dbFiles(dbDir)) {
            checkCancelled(cancelled);
            if (!isMagicCheckedDbFile(file.getName())) continue;
            if (!startsWith(readUpTo(file, MAGIC.length), MAGIC)) continue;
            transformFile(file, true, key, cancelled);
        }
    }

    /** 把明文 db 目录就地加密回网易格式（LOCK/.log 不动，与样本一致）。 */
    public static void encryptDbInPlace(File dbDir, byte[] key,
                                        BooleanSupplier cancelled)
            throws IOException {
        for (File file : dbFiles(dbDir)) {
            checkCancelled(cancelled);
            if (!shouldEncryptDbFile(file.getName())) continue;
            if (startsWith(readUpTo(file, MAGIC.length), MAGIC)) {
                throw new EngineException("这个存档已经是加密状态了，不需要再次加密。");
            }
            transformFile(file, false, key, cancelled);
        }
    }

    // ---------- zip 结构校验（注入/导出落盘前） ----------

    /**
     * 校验一个存档 zip：能打开、只有一个世界根、level.dat 非空、
     * db/CURRENT 指向的 MANIFEST 存在非空，且 CURRENT 魔数与
     * expectEncrypted 一致（null 表示任意）。fullCrc=true 时逐条目
     * 读到尾校验 CRC（注入临时文件用，慢但稳）。
     */
    public static void validateWorldZip(File file, Boolean expectEncrypted,
                                        boolean fullCrc) throws IOException {
        try (ZipFile zip = new ZipFile(file)) {
            Map<String, ZipEntry> byName = new LinkedHashMap<>();
            Enumeration<? extends ZipEntry> entries = zip.entries();
            while (entries.hasMoreElements()) {
                ZipEntry entry = entries.nextElement();
                if (entry.isDirectory()) continue;
                byName.put(entry.getName().replace('\\', '/'), entry);
            }
            String prefix = null;
            int bestDepth = Integer.MAX_VALUE;
            boolean ambiguous = false;
            for (String name : byName.keySet()) {
                if (!name.equals("level.dat") && !name.endsWith("/level.dat")) {
                    continue;
                }
                String candidate = name.substring(
                        0, name.length() - "level.dat".length());
                int depth = 0;
                for (int i = 0; i < candidate.length(); i++) {
                    if (candidate.charAt(i) == '/') depth++;
                }
                if (depth < bestDepth) {
                    prefix = candidate;
                    bestDepth = depth;
                    ambiguous = false;
                } else if (depth == bestDepth && !candidate.equals(prefix)) {
                    ambiguous = true;
                }
            }
            if (prefix == null) {
                throw new EngineException(
                        "校验失败：压缩包里没有 level.dat，不是完整的世界存档。");
            }
            if (ambiguous) {
                throw new EngineException(
                        "校验失败：压缩包里有多个同层级的世界存档。");
            }
            ZipEntry levelDat = byName.get(prefix + "level.dat");
            if (levelDat == null || readEntryUpTo(zip, levelDat, 1).length == 0) {
                throw new EngineException("校验失败：level.dat 为空，存档不完整。");
            }
            ZipEntry currentEntry = byName.get(prefix + "db/CURRENT");
            if (currentEntry == null) {
                throw new EngineException(
                        "校验失败：压缩包里没有 db/CURRENT，不是完整的 LevelDB 存档。");
            }
            byte[] currentData = readEntryUpTo(
                    zip, currentEntry, MAX_CURRENT_SIZE + 1);
            if (currentData.length > MAX_CURRENT_SIZE) {
                throw new EngineException(
                        "校验失败：db/CURRENT 文件异常过大（超过 64KB）。");
            }
            if (startsWith(currentData, OLD_MAGIC)) {
                throw new EngineException(
                        "校验失败：检测到旧版网易加密（AES 头），无法处理。");
            }
            boolean encrypted = startsWith(currentData, MAGIC);
            if (expectEncrypted != null && encrypted != expectEncrypted) {
                throw new EngineException(encrypted
                        ? "校验失败：db 仍是网易加密状态，与所选导出格式不一致。"
                        : "校验失败：db 是明文，与所选网易加密格式不一致。");
            }
            byte[] plainCurrent = encrypted
                    ? xorCopy(currentData, MAGIC.length, resolveKey(currentData))
                    : currentData;
            String manifestName = validatedManifestName(plainCurrent);
            ZipEntry manifest = manifestName == null
                    ? null : byName.get(prefix + "db/" + manifestName);
            long manifestEffective = manifest == null ? 0
                    : Math.max(manifest.getSize(), 0)
                            - (entryStartsWithMagic(zip, manifest)
                                    ? MAGIC.length : 0);
            if (manifestName == null || manifest == null
                    || manifestEffective <= 0) {
                throw new EngineException(
                        "校验失败：db/CURRENT 指向的 MANIFEST 不存在或为空。");
            }
            if (fullCrc) {
                byte[] buf = new byte[BUFFER];
                for (ZipEntry entry : byName.values()) {
                    try (InputStream in = new BufferedInputStream(
                            zip.getInputStream(entry))) {
                        while (in.read(buf) > 0) {
                            // 读到尾触发 ZipFile 的 CRC 校验
                        }
                    }
                }
            }
        } catch (ZipException e) {
            throw new EngineException(
                    "校验失败：这个文件不是完整的 zip/.mcworld 压缩包。");
        }
    }

    private static boolean entryStartsWithMagic(ZipFile zip, ZipEntry entry)
            throws IOException {
        return startsWith(readEntryUpTo(zip, entry, MAGIC.length), MAGIC);
    }

    private static byte[] readEntryUpTo(ZipFile zip, ZipEntry entry, int maxBytes)
            throws IOException {
        try (InputStream in = new BufferedInputStream(zip.getInputStream(entry))) {
            ByteArrayOutputStream out = new ByteArrayOutputStream();
            byte[] buf = new byte[8192];
            int n;
            while (out.size() < maxBytes && (n = in.read(buf)) > 0) {
                int take = Math.min(n, maxBytes - out.size());
                out.write(buf, 0, take);
            }
            return out.toByteArray();
        }
    }
}
