package ci.kz.kotiya.mapart.engine;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.OutputStream;
import java.io.RandomAccessFile;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.security.SecureRandom;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.Comparator;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.zip.Deflater;
import java.util.zip.Inflater;
import java.util.zip.DataFormatException;

/**
 * 地图画导入引擎（纯 Java，无 Android 依赖）。
 *
 * 写入方式：新增一张压缩 SSTable（level 0，含新地图记录 + 结构模板记录）
 * + 向 MANIFEST 追加一条 VersionEdit。先写表并自校验（回读 CRC、像素、
 * 模板字段），校验通过后才追加 MANIFEST；失败删除新表、不动 MANIFEST。
 *
 * 格式依据：幻想市存档实测 + prototype_inject.py / prototype_structure.py /
 * prototype_structure_backed.py 原型（2026-12-20 跑通）。
 */
public final class MapArtEngine {

    public enum Backing { NONE, SMOOTH_STONE, QUARTZ }

    public static final class Options {
        public int width, height;
        /** 量化档位 8/5/4，默认 5（均衡）；漏传也不会是 0。 */
        public int quantBits = 5;
        public String templateName;
        public String artName;
        /** null 时按默认带平滑石头背板处理。 */
        public Backing backing;
    }

    public interface Progress {
        void onProgress(String stage, long done, long total);
        boolean isCancelled();
    }

    public static final class Result {
        /** db 目录体积增量（新表 + MANIFEST 追加，含 padding）。 */
        public long dbDeltaBytes;
        /** 新建地图记录条数（去重/复用后）。 */
        public int newMapCount;
        /** 未新建记录的格子数（块内去重 + 复用存档已有地图）；newMapCount + reusedMapCount == width*height。 */
        public int reusedMapCount;
        public String templateName;
    }

    public static final class EngineException extends Exception {
        public EngineException(String m) { super(m); }
    }

    /** 扫描 db 目录：已有模板名集合、地图数。供 UI 撞名检查。 */
    public static final class DbInfo {
        public Set<String> templateNames;
        /** 现存 map_ 记录数（按 mapId 去重，删除墓碑不计）。 */
        public int mapCount;
        /** 扫描到的记录条数（.ldb 内部条目 + .log WriteBatch 条目）。 */
        public long recordCount;
    }

    private MapArtEngine() {}

    // ================= 公开 API =================

    public static DbInfo scanDb(File dbDir, Progress p) throws Exception {
        Scan s = scan(dbDir, p, false);
        DbInfo info = new DbInfo();
        info.templateNames = new HashSet<>(s.presentTemplates());
        info.mapCount = s.presentMaps.size();
        info.recordCount = s.recordCount;
        return info;
    }

    /**
     * tiles: width*height 个 byte[65536] RGBA，行优先左上起，未量化
     * （引擎内 alpha 压平 255 + 按 quantBits 量化：8=不量化，5=&amp;0xF8，4=&amp;0xF0）。
     * 写入 dbDir（调用方保证是副本目录）。
     */
    public static Result importTiles(File dbDir, List<byte[]> tiles, Options o, Progress p)
            throws Exception {
        validateImport(dbDir, tiles, o);
        Backing backing = o.backing == null ? Backing.SMOOTH_STONE : o.backing;
        // 模板名规范化：去首尾空白、命名空间转小写（游戏按小写命名空间找模板，
        // 键里写大写命名空间会查不到）。撞名检查、写入键、Result 全用规范化名，
        // 不能只靠 UI 规范化——引擎直调时同样成立。
        String templateName = normalizeTemplateName(o.templateName);
        String artName = (o.artName == null || o.artName.trim().isEmpty())
                ? stripNamespace(templateName) : o.artName.trim();
        checkCancelled(p);

        // 量化 + 块内去重（SHA-256）
        List<byte[]> quantized = new ArrayList<>(tiles.size());
        for (byte[] t : tiles) quantized.add(quantize(t, o.quantBits));
        Map<String, Integer> hashToUnique = new LinkedHashMap<>();
        List<byte[]> uniqueTiles = new ArrayList<>();
        List<String> uniqueHashes = new ArrayList<>();
        int[] tileUniqueIdx = new int[quantized.size()];
        for (int i = 0; i < quantized.size(); i++) {
            String h = sha256Hex(quantized.get(i), 0, quantized.get(i).length);
            Integer idx = hashToUnique.get(h);
            if (idx == null) {
                idx = uniqueTiles.size();
                hashToUnique.put(h, idx);
                uniqueTiles.add(quantized.get(i));
                uniqueHashes.add(h);
            }
            tileUniqueIdx[i] = idx;
        }

        // 全量扫描：模板名 / 已有 mapId 与 map_uuid 引用 / 中心 / 已有地图颜色哈希 / seq
        Scan s = scan(dbDir, p, true);
        // 撞名按规范化名比：存档里已有 MapArt:x 时再导 mapart:x 是同一个模板，
        // 原始字符串 contains 会漏检、写出两个键游戏只认一个。
        for (String existing : s.presentTemplates()) {
            if (normalizeTemplateName(existing).equals(templateName)) {
                throw new EngineException("模板名已存在：" + templateName + "，请换一个名字");
            }
        }
        checkCancelled(p);

        // 分配 mapId：优先复用存档已有相同画面（mapLocked=1 且 scale=0），否则随机新 ID
        long[] uniqueMapIds = new long[uniqueTiles.size()];
        List<Integer> needNew = new ArrayList<>();
        int reusedCells = 0;
        for (int u = 0; u < uniqueTiles.size(); u++) {
            Long existing = s.reusableMapId(uniqueHashes.get(u));
            if (existing != null) {
                uniqueMapIds[u] = existing;
            } else {
                needNew.add(u);
            }
        }
        Set<Long> usedIds = new HashSet<>(s.mapIds);
        usedIds.addAll(s.referencedIds);
        SecureRandom rnd = new SecureRandom();
        for (int u : needNew) {
            long id;
            do {
                id = rnd.nextLong();
            } while (id == 0 || id == -1 || usedIds.contains(id));
            usedIds.add(id);
            uniqueMapIds[u] = id;
        }
        // 格子级复用计数：新建记录数 = needNew.size()，其余格子都算复用
        reusedCells = tiles.size() - needNew.size();

        // 中心坐标：%128==0，避开已有中心，从 (200064,200064) 起按 128 步进
        Map<Integer, int[]> centers = new HashMap<>();
        Set<Long> usedCenters = new HashSet<>(s.centers);
        long cand = 0;
        for (int u : needNew) {
            int cx, cz;
            while (true) {
                long x = 200064L + 128L * cand;
                cand++;
                if (x > Integer.MAX_VALUE - 128) {
                    throw new EngineException("找不到可用的地图中心坐标");
                }
                cx = (int) x;
                cz = 200064;
                if (usedCenters.add(packCenter(cx, cz))) break;
            }
            centers.put(u, new int[]{cx, cz});
        }

        // 每格 mapId（行优先，左上起）
        long[] cellMapIds = new long[tiles.size()];
        for (int i = 0; i < tiles.size(); i++) cellMapIds[i] = uniqueMapIds[tileUniqueIdx[i]];

        // 组装待写条目：新地图记录 + 结构模板
        List<Entry> entries = new ArrayList<>();
        for (int u : needNew) {
            int[] c = centers.get(u);
            byte[] value = buildMapRecord(uniqueTiles.get(u), uniqueMapIds[u], c[0], c[1]);
            entries.add(new Entry(("map_" + uniqueMapIds[u]).getBytes(StandardCharsets.UTF_8), value));
        }
        byte[] templateValue = buildTemplate(o.width, o.height, backing, cellMapIds, artName);
        byte[] templateKey = ("structuretemplate_" + templateName).getBytes(StandardCharsets.UTF_8);
        entries.add(new Entry(templateKey, templateValue));
        entries.sort((a, b) -> compareUnsigned(a.userKey, b.userKey));

        long seq0 = s.maxSeq + 1;
        if (seq0 < 1 || seq0 + entries.size() >= (1L << 56)) {
            throw new EngineException("存档序列号异常，无法安全写入");
        }
        long newFileNum = Math.max(s.manifest.nextFile, s.maxExistingFileNum + 1);
        File tableFile;
        while (true) {
            tableFile = new File(dbDir, String.format(Locale.ROOT, "%06d.ldb", newFileNum));
            if (!tableFile.exists()) break;
            newFileNum++;
        }

        checkCancelled(p);
        progress(p, "写入地图画", 0, entries.size());
        long manifestSizeBefore = s.manifest.file.length();
        boolean manifestAppended = false;
        try {
            TableWriter writer = new TableWriter(tableFile);
            long tableSize;
            try {
                for (int i = 0; i < entries.size(); i++) {
                    checkCancelled(p);
                    Entry e = entries.get(i);
                    e.ikey = internalKey(e.userKey, seq0 + i, 1);
                    writer.add(e.ikey, e.value);
                    progress(p, "写入地图画", i + 1, entries.size());
                }
                tableSize = writer.finish();
            } catch (Exception ex) {
                writer.abort();
                throw ex;
            }

            // 自校验：回读新表 CRC、条目逐字节、像素、模板关键字段
            progress(p, "校验写入结果", 0, 1);
            verifyNewTable(tableFile, entries, o, templateName, backing, cellMapIds, artName,
                    uniqueTiles, tileUniqueIdx, needNew, uniqueMapIds);
            checkCancelled(p);

            // 追加 MANIFEST VersionEdit
            byte[] edit = buildVersionEdit(newFileNum + 1, seq0 + entries.size() - 1,
                    newFileNum, tableSize, writer.smallest, writer.largest);
            long appended = appendLogRecord(s.manifest.file, edit);
            manifestAppended = true;
            progress(p, "校验写入结果", 1, 1);

            Result r = new Result();
            r.dbDeltaBytes = tableSize + appended;
            r.newMapCount = needNew.size();
            r.reusedMapCount = reusedCells;
            r.templateName = templateName;
            return r;
        } catch (Exception ex) {
            if (!manifestAppended) {
                // 回滚：删新表，MANIFEST 若被部分追加则截回原长度
                try {
                    if (s.manifest.file.length() != manifestSizeBefore) {
                        RandomAccessFile raf = new RandomAccessFile(s.manifest.file, "rw");
                        try {
                            raf.setLength(manifestSizeBefore);
                            raf.getFD().sync();
                        } finally {
                            raf.close();
                        }
                    }
                } catch (Exception ignored) {
                    // 回滚失败不掩盖原始错误
                }
                if (tableFile.exists() && !tableFile.delete()) {
                    // 删除失败时在错误信息里说明，避免留下无主表文件却无人知晓
                    throw new EngineException(ex.getMessage()
                            + "（且新表文件 " + tableFile.getName() + " 删除失败，请手动删除）");
                }
            }
            throw ex;
        }
    }

    /** 预计增量估算：量化去重后 tile 逐块 deflate 求和 + 模板估算 + MANIFEST 估算。纯计算不写盘。 */
    public static long estimateDelta(List<byte[]> tiles, Options o) {
        return estimateDelta(tiles, o, null);
    }

    /**
     * 同上，可取消：逐块 deflate 是重活（16x16 全唯一块要算 256 次），
     * 设置连改时旧估算必须能停，否则堵住后台线程池、新预览也排队。
     * 取消时返回 -1。量化档位不合法（import 会抛错）时返回 0，
     * 不拿 8bit 冒充估算。
     */
    public static long estimateDelta(List<byte[]> tiles, Options o, Progress p) {
        if (tiles == null || tiles.isEmpty() || o == null) return 0;
        if (o.quantBits != 8 && o.quantBits != 5 && o.quantBits != 4) return 0;
        int bits = o.quantBits;
        Set<String> seen = new HashSet<>();
        long sum = 0;
        for (byte[] t : tiles) {
            if (p != null && p.isCancelled()) return -1;
            if (t == null || t.length != 65536) continue;
            byte[] q = quantize(t, bits);
            if (seen.add(sha256Hex(q, 0, q.length))) {
                sum += deflateLength(q) + 80; // 记录键/索引等开销
            }
        }
        long templateEst;
        // width*height 用 long 算：int 乘法溢出会把 65536x65536 误判成与图块数相等，
        // 进而按假尺寸组装模板（挂死/OOM）。
        if (o.width >= 1 && o.height >= 1 && (long) o.width * o.height == tiles.size()) {
            long[] dummy = new long[tiles.size()];
            for (int i = 0; i < dummy.length; i++) dummy[i] = 1000000L + i;
            Backing backing = o.backing == null ? Backing.SMOOTH_STONE : o.backing;
            // 地图画名兜底与 import 一致（取模板名冒号后部分），它在模板里逐格重复，
            // 用固定短名估算会低估长名模板；估算截到 128 字防超长名拖慢组装。
            String art = (o.artName == null || o.artName.trim().isEmpty())
                    ? (o.templateName == null ? "地图画"
                            : stripNamespace(normalizeTemplateName(o.templateName)))
                    : o.artName.trim();
            if (art.length() > 128) art = art.substring(0, 128);
            byte[] tpl = buildTemplate(o.width, o.height, backing, dummy, art);
            templateEst = deflateLength(tpl) + 120;
        } else {
            templateEst = 200 + tiles.size() * 60L;
        }
        return sum + templateEst + 160; // MANIFEST 追加估算
    }

    // ================= 校验与小工具 =================

    private static void validateImport(File dbDir, List<byte[]> tiles, Options o)
            throws EngineException {
        if (dbDir == null || !dbDir.isDirectory()) {
            throw new EngineException("存档 db 目录不存在：" + dbDir);
        }
        if (o == null) throw new EngineException("导入参数为空");
        if (o.width < 1 || o.height < 1) throw new EngineException("拼图尺寸不合法");
        if (o.quantBits != 8 && o.quantBits != 5 && o.quantBits != 4) {
            throw new EngineException("量化档位只支持 8/5/4 bit（实际 " + o.quantBits + "）");
        }
        if (o.templateName == null || o.templateName.trim().isEmpty()) {
            throw new EngineException("模板名不能为空");
        }
        // 模板名基本校验（与 UI 同口径的下限版，不限长度——超长名引擎能写）：
        // 无命名空间/带空格的键写进存档游戏也查不到，不能默默写废模板。
        String tpl = normalizeTemplateName(o.templateName);
        int colon = tpl.indexOf(':');
        if (colon <= 0 || colon != tpl.lastIndexOf(':') || colon == tpl.length() - 1) {
            throw new EngineException("模板名要带命名空间，如 mapart:海报1");
        }
        String ns = tpl.substring(0, colon);
        String tplName = tpl.substring(colon + 1);
        for (int i = 0; i < ns.length(); i++) {
            char c = ns.charAt(i);
            boolean ok = (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')
                    || c == '_' || c == '.' || c == '-';
            if (!ok) throw new EngineException("模板名冒号前只能用字母、数字和 _ . -");
        }
        for (int i = 0; i < tplName.length(); i++) {
            char c = tplName.charAt(i);
            if (Character.isWhitespace(c) || Character.isISOControl(c) || c == '\\') {
                throw new EngineException("模板名不能有空格和反斜杠");
            }
        }
        if (tplName.startsWith("/") || tplName.endsWith("/") || tplName.contains("//")) {
            throw new EngineException("模板名里的斜杠位置不对");
        }
        // 地图画名进 NBT 字符串（2 字节长度前缀，逐格带 " 行-列" 后缀）：
        // 超长会把长度截断写坏 NBT，必须在写盘前拦下。
        String effectiveArt = (o.artName == null || o.artName.trim().isEmpty())
                ? stripNamespace(tpl) : o.artName.trim();
        if (effectiveArt.getBytes(StandardCharsets.UTF_8).length > 65520) {
            throw new EngineException("地图画名称太长了");
        }
        // long 乘积防 int 溢出：65536x65536 在 int 下等于 0，会与空图块列表误配。
        if (tiles == null || tiles.size() != (long) o.width * o.height) {
            throw new EngineException("图块数量与拼图尺寸不一致");
        }
        for (byte[] t : tiles) {
            if (t == null || t.length != 65536) {
                throw new EngineException("图块数据不完整（每块须为 128×128 RGBA）");
            }
        }
    }

    /** 模板名规范化：去首尾空白、命名空间转小写（名字部分大小写保留）。 */
    private static String normalizeTemplateName(String raw) {
        String t = raw.trim();
        int i = t.indexOf(':');
        return i >= 0 ? t.substring(0, i).toLowerCase(Locale.ROOT) + t.substring(i) : t;
    }

    private static String stripNamespace(String templateName) {
        int i = templateName.indexOf(':');
        return i >= 0 && i + 1 < templateName.length() ? templateName.substring(i + 1) : templateName;
    }

    private static void checkCancelled(Progress p) throws EngineException {
        if (p != null && p.isCancelled()) throw new EngineException("已取消");
    }

    private static void progress(Progress p, String stage, long done, long total) {
        if (p != null) p.onProgress(stage, done, total);
    }

    private static byte[] quantize(byte[] tile, int quantBits) {
        int mask = quantBits == 5 ? 0xF8 : quantBits == 4 ? 0xF0 : 0xFF;
        byte[] out = new byte[tile.length];
        for (int i = 0; i < tile.length; i += 4) {
            out[i] = (byte) (tile[i] & mask);
            out[i + 1] = (byte) (tile[i + 1] & mask);
            out[i + 2] = (byte) (tile[i + 2] & mask);
            out[i + 3] = (byte) 255;
        }
        return out;
    }

    private static String sha256Hex(byte[] data, int off, int len) {
        try {
            MessageDigest md = MessageDigest.getInstance("SHA-256");
            md.update(data, off, len);
            byte[] d = md.digest();
            StringBuilder sb = new StringBuilder(64);
            for (byte b : d) sb.append(String.format(Locale.ROOT, "%02x", b & 0xFF));
            return sb.toString();
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException("SHA-256 不可用", e);
        }
    }

    private static int deflateLength(byte[] data) {
        Deflater def = new Deflater(9, true);
        try {
            def.setInput(data);
            def.finish();
            byte[] buf = new byte[8192];
            int total = 0;
            while (!def.finished()) total += def.deflate(buf);
            return total;
        } finally {
            def.end();
        }
    }

    private static byte[] deflateRaw(byte[] data) {
        Deflater def = new Deflater(9, true);
        try {
            def.setInput(data);
            def.finish();
            ByteArrayOutputStream out = new ByteArrayOutputStream(data.length / 2 + 64);
            byte[] buf = new byte[16384];
            while (!def.finished()) {
                int n = def.deflate(buf);
                out.write(buf, 0, n);
            }
            return out.toByteArray();
        } finally {
            def.end();
        }
    }

    private static int compareUnsigned(byte[] a, byte[] b) {
        int n = Math.min(a.length, b.length);
        for (int i = 0; i < n; i++) {
            int d = (a[i] & 0xFF) - (b[i] & 0xFF);
            if (d != 0) return d;
        }
        return a.length - b.length;
    }

    private static long packCenter(int x, int z) {
        return ((long) x << 32) | (z & 0xFFFFFFFFL);
    }

    private static final class Entry {
        final byte[] userKey;
        final byte[] value;
        byte[] ikey;
        Entry(byte[] userKey, byte[] value) { this.userKey = userKey; this.value = value; }
    }

    // ================= 扫描 =================

    private static final byte[] MAP_PREFIX = "map_".getBytes(StandardCharsets.UTF_8);
    private static final byte[] TEMPLATE_PREFIX =
            "structuretemplate_".getBytes(StandardCharsets.UTF_8);
    // NBT long 标签 "map_uuid"：04 08 00 'map_uuid' + 8 字节小端值
    private static final byte[] MAP_UUID_PATTERN =
            {4, 8, 0, 'm', 'a', 'p', '_', 'u', 'u', 'i', 'd'};

    private static final class ManifestInfo {
        File file;
        long nextFile = 0;
        long lastSequence = 0;
        long logNumber = 0;
        long prevLogNumber = 0;
        // MANIFEST 中 new_file 加入、deleted_file 移除后的存活表编号集。
        // 不在集内的 .ldb 是孤儿表（崩溃残留/已淘汰未删），游戏打开
        // 存档时会忽略并删除，扫描必须同样忽略，否则会假撞名、还会
        // 复用孤儿表里的地图记录，写出引用不存在地图的模板。
        final Set<Long> liveTables = new HashSet<>();
    }

    private static final class TemplateState {
        long seq = -1;
        boolean present = false;
    }

    private static final class Scan {
        final Progress progress;
        final boolean full;
        long recordCount = 0;
        long maxSeq = 0;
        final Map<String, TemplateState> templates = new HashMap<>();
        final Set<Long> mapIds = new HashSet<>();          // 所有出现过的 map_ id（含已删）
        final Set<Long> presentMaps = new HashSet<>();
        final Map<Long, Long> mapVersionSeq = new HashMap<>();
        final Set<Long> referencedIds = new HashSet<>();   // map_uuid 引用
        final Set<Long> centers = new HashSet<>();         // packCenter
        final Map<String, LinkedHashSet<Long>> colorHashToIds = new HashMap<>();
        final Map<Long, String> mapColorHash = new HashMap<>();
        ManifestInfo manifest;
        long maxExistingFileNum = 0;

        Scan(Progress progress, boolean full) {
            this.progress = progress;
            this.full = full;
        }

        Set<String> presentTemplates() {
            Set<String> out = new HashSet<>();
            for (Map.Entry<String, TemplateState> e : templates.entrySet()) {
                if (e.getValue().present) out.add(e.getKey());
            }
            return out;
        }

        Long reusableMapId(String colorHash) {
            LinkedHashSet<Long> ids = colorHashToIds.get(colorHash);
            if (ids == null) return null;
            for (Long id : ids) if (presentMaps.contains(id)) return id;
            return null;
        }

        void onEntry(byte[] userKey, long seq, int type, byte[] value) throws EngineException {
            recordCount++;
            if (seq > maxSeq) maxSeq = seq;
            if ((recordCount & 0x1FFF) == 0) {
                checkCancelled(progress);
                progress(progress, "扫描存档", recordCount, -1);
            }
            boolean isPut = type == 1;
            if (startsWith(userKey, TEMPLATE_PREFIX)) {
                String name = new String(userKey, TEMPLATE_PREFIX.length,
                        userKey.length - TEMPLATE_PREFIX.length, StandardCharsets.UTF_8);
                TemplateState st = templates.get(name);
                if (st == null) {
                    st = new TemplateState();
                    templates.put(name, st);
                }
                if (seq >= st.seq) {
                    st.seq = seq;
                    st.present = isPut;
                }
            } else if (startsWith(userKey, MAP_PREFIX)) {
                Long id = parseMapId(userKey);
                if (id != null) {
                    mapIds.add(id);
                    long known = mapVersionSeq.containsKey(id) ? mapVersionSeq.get(id) : -1;
                    if (seq >= known) {
                        mapVersionSeq.put(id, seq);
                        if (isPut) {
                            presentMaps.add(id);
                            if (full && value != null) indexMapValue(id, value);
                        } else {
                            presentMaps.remove(id);
                            removeColorHash(id);
                        }
                    }
                }
            }
            if (full && isPut && value != null) scanMapUuidRefs(value);
        }

        private void indexMapValue(long id, byte[] value) {
            MapFields f = parseMapFields(value);
            if (f == null) {
                removeColorHash(id);
                return;
            }
            if (f.hasCenter) centers.add(packCenter(f.xCenter, f.zCenter));
            // 只复用主世界（dimension=0）的锁定成品图：下界/末地的地图记录
            // 画面相同也不能拿来挂主世界展示框。字段缺失（-1）同样不复用，
            // 宁可新建一条，不引用口径不明的记录。
            if (f.mapLocked == 1 && f.scale == 0 && f.dimension == 0
                    && f.colorsLen == 65536) {
                String h = sha256Hex(value, f.colorsOff, f.colorsLen);
                String old = mapColorHash.put(id, h);
                if (old != null && !old.equals(h)) removeFromColorIndex(old, id);
                LinkedHashSet<Long> ids = colorHashToIds.get(h);
                if (ids == null) {
                    ids = new LinkedHashSet<>();
                    colorHashToIds.put(h, ids);
                }
                ids.add(id);
            } else {
                removeColorHash(id);
            }
        }

        private void removeColorHash(long id) {
            String old = mapColorHash.remove(id);
            if (old != null) removeFromColorIndex(old, id);
        }

        private void removeFromColorIndex(String hash, long id) {
            LinkedHashSet<Long> ids = colorHashToIds.get(hash);
            if (ids != null) {
                ids.remove(id);
                if (ids.isEmpty()) colorHashToIds.remove(hash);
            }
        }

        private void scanMapUuidRefs(byte[] v) {
            int limit = v.length - MAP_UUID_PATTERN.length - 8;
            for (int i = 0; i <= limit; i++) {
                if (v[i] == 4 && v[i + 1] == 8 && v[i + 2] == 0 && v[i + 3] == 'm'
                        && matchesAt(v, i, MAP_UUID_PATTERN)) {
                    referencedIds.add(readLongLE(v, i + MAP_UUID_PATTERN.length));
                    i += MAP_UUID_PATTERN.length + 7;
                }
            }
        }
    }

    private static boolean startsWith(byte[] a, byte[] prefix) {
        if (a.length < prefix.length) return false;
        for (int i = 0; i < prefix.length; i++) if (a[i] != prefix[i]) return false;
        return true;
    }

    private static boolean matchesAt(byte[] a, int off, byte[] pat) {
        for (int i = 0; i < pat.length; i++) if (a[off + i] != pat[i]) return false;
        return true;
    }

    private static Long parseMapId(byte[] userKey) {
        try {
            String s = new String(userKey, MAP_PREFIX.length,
                    userKey.length - MAP_PREFIX.length, StandardCharsets.UTF_8);
            if (s.isEmpty()) return null;
            return Long.parseLong(s);
        } catch (NumberFormatException e) {
            return null;
        }
    }

    private static Scan scan(File dbDir, Progress p, boolean full) throws Exception {
        if (dbDir == null || !dbDir.isDirectory()) {
            throw new EngineException("存档 db 目录不存在：" + dbDir);
        }
        checkCancelled(p);
        File[] files = dbDir.listFiles();
        if (files == null) throw new EngineException("无法读取存档 db 目录：" + dbDir);
        List<File> tables = new ArrayList<>();
        List<File> logs = new ArrayList<>();
        Scan s = new Scan(p, full);
        for (File f : files) {
            if (!f.isFile()) continue;
            String name = f.getName();
            long num = fileNumberOf(name);
            if (num > s.maxExistingFileNum) s.maxExistingFileNum = num;
            if (name.endsWith(".ldb") || name.endsWith(".sst")) tables.add(f);
            else if (name.endsWith(".log")) logs.add(f);
        }
        Comparator<File> byNumber = (a, b) -> {
            long d = fileNumberOf(a.getName()) - fileNumberOf(b.getName());
            return d != 0 ? (d < 0 ? -1 : 1) : a.getName().compareTo(b.getName());
        };
        Collections.sort(tables, byNumber);
        Collections.sort(logs, byNumber);

        s.manifest = readManifest(dbDir);
        if (s.manifest.lastSequence > s.maxSeq) s.maxSeq = s.manifest.lastSequence;
        // 只扫 MANIFEST 认可的存活表与当前日志（编号 >= log_number，
        // 或等于 prev_log_number）；孤儿表/旧日志游戏看不见，扫进来
        // 会假撞名、复用不存在的地图、recordCount 虚高。
        // maxExistingFileNum 仍按全部文件算，避免新表号与孤儿文件重名。
        tables.removeIf(f -> !s.manifest.liveTables.contains(fileNumberOf(f.getName())));
        if (s.manifest.logNumber > 0) {
            logs.removeIf(f -> {
                long n = fileNumberOf(f.getName());
                return n < s.manifest.logNumber && n != s.manifest.prevLogNumber;
            });
        }

        progress(p, "扫描存档", 0, -1);
        for (File t : tables) {
            checkCancelled(p);
            readTable(t, false, (userKey, seq, type, value) -> s.onEntry(userKey, seq, type, value));
        }
        for (File log : logs) {
            checkCancelled(p);
            readLogFile(log, false, payload -> {
                // WriteBatch：8 字节小端 sequence + 4 字节 count + 条目
                if (payload.length < 12) return;
                long baseSeq = readLongLE(payload, 0);
                long count = readIntLE(payload, 8) & 0xFFFFFFFFL;
                if (count > 0 && baseSeq + count - 1 > s.maxSeq) {
                    s.maxSeq = baseSeq + count - 1;
                }
                Cursor c = new Cursor(payload);
                c.p = 12;
                long idx = 0;
                while (c.p < payload.length) {
                    int type = c.u8();
                    byte[] key = c.bytes((int) c.varint());
                    byte[] value = null;
                    if (type == 1) value = c.bytes((int) c.varint());
                    else if (type != 0) throw new EngineException("日志文件条目类型异常：" + log.getName());
                    s.onEntry(key, baseSeq + idx, type, value);
                    idx++;
                }
            });
        }
        progress(p, "扫描存档", s.recordCount, s.recordCount);
        return s;
    }

    /** 文件名中的编号：000123.ldb / MANIFEST-000017 等，无编号返回 0。 */
    private static long fileNumberOf(String name) {
        try {
            if (name.startsWith("MANIFEST-")) {
                return Long.parseLong(name.substring("MANIFEST-".length()));
            }
            int dot = name.indexOf('.');
            if (dot > 0) {
                String num = name.substring(0, dot);
                for (int i = 0; i < num.length(); i++) {
                    if (!Character.isDigit(num.charAt(i))) return 0;
                }
                return Long.parseLong(num);
            }
        } catch (NumberFormatException ignored) {
        }
        return 0;
    }

    // ================= MANIFEST / log 格式 =================

    private interface PayloadHandler {
        void onPayload(byte[] payload) throws Exception;
    }

    private static ManifestInfo readManifest(File dbDir) throws Exception {
        File current = new File(dbDir, "CURRENT");
        if (!current.isFile()) throw new EngineException("存档缺少 CURRENT 文件，不是完整的 LevelDB 目录");
        byte[] curBytes = readWholeFile(current);
        String manifestName = new String(curBytes, StandardCharsets.UTF_8).trim();
        if (manifestName.isEmpty() || manifestName.contains("/") || manifestName.contains("\\")) {
            throw new EngineException("CURRENT 内容异常：" + manifestName);
        }
        File manifestFile = new File(dbDir, manifestName);
        if (!manifestFile.isFile()) {
            throw new EngineException("MANIFEST 文件不存在：" + manifestName);
        }
        ManifestInfo info = new ManifestInfo();
        info.file = manifestFile;
        readLogFile(manifestFile, true, payload -> parseVersionEdit(payload, info));
        return info;
    }

    private static void parseVersionEdit(byte[] payload, ManifestInfo info) throws EngineException {
        Cursor c = new Cursor(payload);
        while (c.p < payload.length) {
            long tag = c.varint();
            switch ((int) tag) {
                case 1: // comparator 字符串
                    c.skip((int) c.varint());
                    break;
                case 2: // log_number
                    info.logNumber = c.varint();
                    break;
                case 3: // next_file
                    info.nextFile = c.varint();
                    break;
                case 4: // last_sequence
                    info.lastSequence = c.varint();
                    break;
                case 5: // compact_pointer: level + internal key
                    c.varint();
                    c.skip((int) c.varint());
                    break;
                case 6: // deleted_file: level + number
                    c.varint();
                    info.liveTables.remove(c.varint());
                    break;
                case 7: // new_file: level + number + size + smallest + largest
                    c.varint();
                    info.liveTables.add(c.varint());
                    c.varint();
                    c.skip((int) c.varint());
                    c.skip((int) c.varint());
                    break;
                case 9: // prev_log_number
                    info.prevLogNumber = c.varint();
                    break;
                default:
                    throw new EngineException("MANIFEST 含未知 VersionEdit 标签：" + tag);
            }
        }
    }

    /**
     * 读取 LevelDB log 格式文件（32KB 分块，记录头 7 字节：CRC32 + 长度 + 类型）。
     * strict=true（MANIFEST）：CRC 错误/截断/分片不完整都报错；
     * strict=false（.log）：尾部撕裂记录按崩溃恢复语义停止读取。
     */
    private static void readLogFile(File file, boolean strict, PayloadHandler handler)
            throws Exception {
        byte[] data = readWholeFile(file);
        ByteArrayOutputStream fragment = null;
        int pos = 0;
        while (pos < data.length) {
            int blockRemaining = 32768 - (pos % 32768);
            if (blockRemaining < 7) {
                // 块尾 padding，跳到下一块
                pos += blockRemaining;
                continue;
            }
            if (data.length - pos < 7) {
                // 尾部不足一个记录头：全零视为 padding，否则撕裂
                if (strict && !allZero(data, pos, data.length)) {
                    throw new EngineException(file.getName() + " 尾部记录不完整");
                }
                break;
            }
            long storedCrc = readIntLE(data, pos) & 0xFFFFFFFFL;
            int len = (data[pos + 4] & 0xFF) | ((data[pos + 5] & 0xFF) << 8);
            int type = data[pos + 6] & 0xFF;
            if (storedCrc == 0 && len == 0 && type == 0) {
                // 块尾全零 padding
                pos += blockRemaining;
                continue;
            }
            if (len > blockRemaining - 7 || pos + 7 + len > data.length) {
                if (strict) throw new EngineException(file.getName() + " 记录长度异常");
                break;
            }
            byte[] payload = Arrays.copyOfRange(data, pos + 7, pos + 7 + len);
            long crc = maskCrc(crc32c(type, payload));
            if (crc != storedCrc) {
                if (strict) throw new EngineException(file.getName() + " CRC 校验失败");
                break;
            }
            pos += 7 + len;
            // 分片拼装总量上限：损坏/恶意文件可让 fragment 无限涨到 OOM。
            // 合法 VersionEdit/WriteBatch 远小于此（超长模板名测试也只有 40KB）。
            if (fragment != null && fragment.size() + len > 64 * 1024 * 1024) {
                if (strict) throw new EngineException(file.getName() + " 记录过大");
                return;
            }
            switch (type) {
                case 1: // full
                    if (fragment != null && strict) {
                        throw new EngineException(file.getName() + " 分片记录未结束");
                    }
                    fragment = null;
                    handler.onPayload(payload);
                    break;
                case 2: // first
                    fragment = new ByteArrayOutputStream();
                    fragment.write(payload, 0, payload.length);
                    break;
                case 3: // middle
                    if (fragment == null) {
                        if (strict) throw new EngineException(file.getName() + " 分片记录缺少起始片");
                        break;
                    }
                    fragment.write(payload, 0, payload.length);
                    break;
                case 4: // last
                    if (fragment == null) {
                        if (strict) throw new EngineException(file.getName() + " 分片记录缺少起始片");
                        break;
                    }
                    fragment.write(payload, 0, payload.length);
                    handler.onPayload(fragment.toByteArray());
                    fragment = null;
                    break;
                default:
                    if (strict) throw new EngineException(file.getName() + " 记录类型异常：" + type);
                    return;
            }
        }
        if (fragment != null && strict) {
            throw new EngineException(file.getName() + " 分片记录不完整");
        }
    }

    private static boolean allZero(byte[] data, int from, int to) {
        for (int i = from; i < to; i++) if (data[i] != 0) return false;
        return true;
    }

    private static byte[] buildVersionEdit(long nextFile, long lastSequence, long fileNum,
                                           long fileSize, byte[] smallest, byte[] largest) {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        writeVarint(out, 3);
        writeVarint(out, nextFile);
        writeVarint(out, 4);
        writeVarint(out, lastSequence);
        writeVarint(out, 7);
        writeVarint(out, 0); // level 0
        writeVarint(out, fileNum);
        writeVarint(out, fileSize);
        writeVarint(out, smallest.length);
        out.write(smallest, 0, smallest.length);
        writeVarint(out, largest.length);
        out.write(largest, 0, largest.length);
        return out.toByteArray();
    }

    /**
     * 按 log 格式向文件追加一条记录（必要时补零 padding / 分片 first-middle-last），
     * 返回实际追加字节数（含 padding）。
     */
    private static long appendLogRecord(File file, byte[] payload) throws IOException {
        long fileLen = file.length();
        int blockOffset = (int) (fileLen % 32768);
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        int remaining = payload.length;
        int offset = 0;
        boolean first = true;
        while (true) {
            int blockRemaining = 32768 - blockOffset;
            if (blockRemaining < 7) {
                for (int i = 0; i < blockRemaining; i++) out.write(0);
                blockOffset = 0;
                blockRemaining = 32768;
            }
            int capacity = blockRemaining - 7;
            int fragmentLen = Math.min(remaining, capacity);
            boolean last = fragmentLen == remaining;
            int type = first && last ? 1 : first ? 2 : last ? 4 : 3;
            byte[] fragment = Arrays.copyOfRange(payload, offset, offset + fragmentLen);
            long crc = maskCrc(crc32c(type, fragment));
            writeIntLE(out, (int) crc);
            out.write(fragmentLen & 0xFF);
            out.write((fragmentLen >> 8) & 0xFF);
            out.write(type);
            out.write(fragment, 0, fragment.length);
            offset += fragmentLen;
            remaining -= fragmentLen;
            blockOffset += 7 + fragmentLen;
            first = false;
            if (last) break;
        }
        byte[] bytes = out.toByteArray();
        FileOutputStream fos = new FileOutputStream(file, true);
        try {
            fos.write(bytes);
            fos.flush();
            fos.getFD().sync();
        } finally {
            fos.close();
        }
        return bytes.length;
    }

    // ================= SSTable 读取（逐 block 流式） =================

    private interface TableEntryHandler {
        void onEntry(byte[] userKey, long seq, int type, byte[] value) throws Exception;
    }

    private interface BlockEntryHandler {
        void onEntry(byte[] key, byte[] value) throws Exception;
    }

    private static final long TABLE_MAGIC = 0xdb4775248b80fb57L;

    private static void readTable(File file, boolean verifyCrc, TableEntryHandler handler)
            throws Exception {
        RandomAccessFile raf = new RandomAccessFile(file, "r");
        try {
            long fileLen = raf.length();
            if (fileLen < 48) throw new EngineException("表文件过小：" + file.getName());
            byte[] footer = new byte[48];
            raf.seek(fileLen - 48);
            raf.readFully(footer);
            if (readLongLE(footer, 40) != TABLE_MAGIC) {
                throw new EngineException("表文件魔数不正确：" + file.getName());
            }
            Cursor fc = new Cursor(footer);
            long metaOff = fc.varint();
            long metaSize = fc.varint();
            long indexOff = fc.varint();
            long indexSize = fc.varint();
            if (verifyCrc) readBlock(raf, file, metaOff, metaSize, true); // 校验 metaindex CRC
            byte[] indexBlock = readBlock(raf, file, indexOff, indexSize, verifyCrc);
            List<long[]> handles = new ArrayList<>();
            parseBlock(indexBlock, file.getName(), (key, value) -> {
                Cursor hc = new Cursor(value);
                handles.add(new long[]{hc.varint(), hc.varint()});
            });
            for (long[] h : handles) {
                byte[] block = readBlock(raf, file, h[0], h[1], verifyCrc);
                parseBlock(block, file.getName(), (ikey, value) -> {
                    if (ikey.length < 8) {
                        throw new EngineException("内部键长度异常：" + file.getName());
                    }
                    long tag = readLongLE(ikey, ikey.length - 8);
                    byte[] userKey = Arrays.copyOf(ikey, ikey.length - 8);
                    handler.onEntry(userKey, tag >>> 8, (int) (tag & 0xFF), value);
                });
            }
        } finally {
            raf.close();
        }
    }

    private static byte[] readBlock(RandomAccessFile raf, File file, long offset, long size,
                                    boolean verifyCrc) throws Exception {
        if (offset < 0 || size < 0 || size > 256L * 1024 * 1024
                || offset + size + 5 > raf.length()) {
            throw new EngineException("表文件块范围异常：" + file.getName());
        }
        byte[] raw = new byte[(int) size];
        raf.seek(offset);
        raf.readFully(raw);
        int compressionType = raf.read();
        byte[] crcBytes = new byte[4];
        raf.readFully(crcBytes);
        if (verifyCrc) {
            long stored = readIntLE(crcBytes, 0) & 0xFFFFFFFFL;
            if (stored != maskCrc(crc32c(compressionType, raw))) {
                throw new EngineException("表文件块 CRC 校验失败：" + file.getName());
            }
        }
        if (compressionType == 0) return raw;
        // type 4 = raw deflate；其余按 zlib wrapper 试
        return inflate(raw, compressionType == 4, file.getName());
    }

    private static byte[] inflate(byte[] raw, boolean nowrap, String fileName)
            throws EngineException {
        Inflater inf = new Inflater(nowrap);
        try {
            inf.setInput(raw);
            ByteArrayOutputStream out = new ByteArrayOutputStream(raw.length * 3 + 64);
            byte[] buf = new byte[65536];
            while (!inf.finished()) {
                int n = inf.inflate(buf);
                if (n == 0) {
                    if (inf.needsInput() || inf.needsDictionary()) break;
                } else {
                    out.write(buf, 0, n);
                    if (out.size() > 128 * 1024 * 1024) {
                        throw new EngineException("表文件块解压后过大：" + fileName);
                    }
                }
            }
            return out.toByteArray();
        } catch (DataFormatException e) {
            throw new EngineException("表文件解压失败：" + fileName);
        } finally {
            inf.end();
        }
    }

    private static void parseBlock(byte[] data, String fileName, BlockEntryHandler handler)
            throws Exception {
        if (data.length < 4) throw new EngineException("表文件块过小：" + fileName);
        int restarts = readIntLE(data, data.length - 4);
        if (restarts < 0 || data.length < 4 + 4L * restarts) {
            throw new EngineException("表文件块重启点异常：" + fileName);
        }
        int end = data.length - 4 - 4 * restarts;
        Cursor c = new Cursor(data);
        byte[] lastKey = new byte[0];
        while (c.p < end) {
            int shared = (int) c.varint();
            int nonShared = (int) c.varint();
            int valueLen = (int) c.varint();
            if (shared > lastKey.length || c.p + nonShared + valueLen > end) {
                throw new EngineException("表文件块条目异常：" + fileName);
            }
            byte[] key = new byte[shared + nonShared];
            System.arraycopy(lastKey, 0, key, 0, shared);
            System.arraycopy(data, c.p, key, shared, nonShared);
            c.p += nonShared;
            byte[] value = Arrays.copyOfRange(data, c.p, c.p + valueLen);
            c.p += valueLen;
            lastKey = key;
            handler.onEntry(key, value);
        }
    }

    // ================= SSTable 写入（照原型 TableWriter） =================

    private static final class BlockBuilder {
        private static final int RESTART_INTERVAL = 16;
        final ByteArrayOutputStream buf = new ByteArrayOutputStream();
        final List<Integer> restarts = new ArrayList<>();
        int counter = 0;
        byte[] lastKey = new byte[0];
        int entries = 0;

        BlockBuilder() { restarts.add(0); }

        void add(byte[] key, byte[] value) {
            int shared = 0;
            if (counter < RESTART_INTERVAL) {
                int limit = Math.min(lastKey.length, key.length);
                while (shared < limit && lastKey[shared] == key[shared]) shared++;
            } else {
                restarts.add(buf.size());
                counter = 0;
            }
            writeVarint(buf, shared);
            writeVarint(buf, key.length - shared);
            writeVarint(buf, value.length);
            buf.write(key, shared, key.length - shared);
            buf.write(value, 0, value.length);
            lastKey = key;
            counter++;
            entries++;
        }

        byte[] finish() {
            ByteArrayOutputStream out = new ByteArrayOutputStream(buf.size() + 4 * (restarts.size() + 1));
            byte[] body = buf.toByteArray();
            out.write(body, 0, body.length);
            for (int r : restarts) writeIntLE(out, r);
            writeIntLE(out, restarts.size());
            return out.toByteArray();
        }

        int sizeEstimate() {
            return buf.size() + 4 * (restarts.size() + 1);
        }
    }

    private static final class TableWriter {
        private final FileOutputStream fos;
        private long offset = 0;
        private BlockBuilder dataBlock = new BlockBuilder();
        private final BlockBuilder indexBlock = new BlockBuilder();
        private long[] pendingHandle = null;
        private byte[] lastKey = null;
        byte[] smallest = null;
        byte[] largest = null;

        TableWriter(File file) throws IOException {
            this.fos = new FileOutputStream(file);
        }

        private long[] writeBlock(byte[] raw) throws IOException {
            byte[] comp = deflateRaw(raw);
            byte[] data;
            int type;
            if (comp.length < raw.length - raw.length / 8) {
                data = comp;
                type = 4;
            } else {
                data = raw;
                type = 0;
            }
            long[] handle = new long[]{offset, data.length};
            fos.write(data);
            fos.write(type);
            ByteArrayOutputStream crcOut = new ByteArrayOutputStream(4);
            writeIntLE(crcOut, (int) maskCrc(crc32c(type, data)));
            fos.write(crcOut.toByteArray());
            offset += data.length + 5;
            return handle;
        }

        private void flushData() throws IOException {
            if (dataBlock.entries == 0) return;
            pendingHandle = writeBlock(dataBlock.finish());
            dataBlock = new BlockBuilder();
        }

        void add(byte[] ikey, byte[] value) throws IOException {
            if (pendingHandle != null) {
                ByteArrayOutputStream h = new ByteArrayOutputStream();
                writeVarint(h, pendingHandle[0]);
                writeVarint(h, pendingHandle[1]);
                indexBlock.add(lastKey, h.toByteArray());
                pendingHandle = null;
            }
            if (smallest == null) smallest = ikey;
            largest = ikey;
            lastKey = ikey;
            dataBlock.add(ikey, value);
            if (dataBlock.sizeEstimate() >= 262144) flushData();
        }

        long finish() throws IOException {
            flushData();
            if (pendingHandle != null) {
                ByteArrayOutputStream h = new ByteArrayOutputStream();
                writeVarint(h, pendingHandle[0]);
                writeVarint(h, pendingHandle[1]);
                indexBlock.add(lastKey, h.toByteArray());
                pendingHandle = null;
            }
            long[] meta = writeBlock(new BlockBuilder().finish());
            long[] index = writeBlock(indexBlock.finish());
            ByteArrayOutputStream footer = new ByteArrayOutputStream(48);
            writeVarint(footer, meta[0]);
            writeVarint(footer, meta[1]);
            writeVarint(footer, index[0]);
            writeVarint(footer, index[1]);
            while (footer.size() < 40) footer.write(0);
            writeLongLE(footer, TABLE_MAGIC);
            fos.write(footer.toByteArray());
            offset += 48;
            fos.flush();
            fos.getFD().sync();
            fos.close();
            return offset;
        }

        void abort() {
            try { fos.close(); } catch (IOException ignored) {}
        }
    }

    private static byte[] internalKey(byte[] userKey, long seq, int type) {
        byte[] ikey = Arrays.copyOf(userKey, userKey.length + 8);
        long tag = (seq << 8) | (type & 0xFF);
        for (int i = 0; i < 8; i++) ikey[userKey.length + i] = (byte) (tag >> (8 * i));
        return ikey;
    }

    // ================= CRC32C / varint / 字节序 =================

    private static final int[] CRC_TABLE = buildCrcTable();

    private static int[] buildCrcTable() {
        int[] table = new int[256];
        for (int i = 0; i < 256; i++) {
            int crc = i;
            for (int j = 0; j < 8; j++) {
                crc = (crc >>> 1) ^ ((crc & 1) != 0 ? 0x82F63B78 : 0);
            }
            table[i] = crc;
        }
        return table;
    }

    /** crc32c(typeByte + data)，与 LevelDB 块/MANIFEST 记录的 CRC 口径一致。 */
    private static long crc32c(int typeByte, byte[] data) {
        int crc = 0xFFFFFFFF;
        crc = CRC_TABLE[(crc ^ typeByte) & 0xFF] ^ (crc >>> 8);
        for (byte b : data) {
            crc = CRC_TABLE[(crc ^ b) & 0xFF] ^ (crc >>> 8);
        }
        return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFFL;
    }

    private static long maskCrc(long crc) {
        return (((crc >>> 15) | ((crc << 17) & 0xFFFFFFFFL)) + 0xa282ead8L) & 0xFFFFFFFFL;
    }

    private static void writeVarint(ByteArrayOutputStream out, long v) {
        while ((v & ~0x7FL) != 0) {
            out.write((int) ((v & 0x7F) | 0x80));
            v >>>= 7;
        }
        out.write((int) v);
    }

    private static void writeIntLE(ByteArrayOutputStream out, int v) {
        out.write(v & 0xFF);
        out.write((v >> 8) & 0xFF);
        out.write((v >> 16) & 0xFF);
        out.write((v >> 24) & 0xFF);
    }

    private static void writeLongLE(ByteArrayOutputStream out, long v) {
        for (int i = 0; i < 8; i++) out.write((int) ((v >> (8 * i)) & 0xFF));
    }

    private static int readIntLE(byte[] b, int off) {
        return (b[off] & 0xFF) | ((b[off + 1] & 0xFF) << 8)
                | ((b[off + 2] & 0xFF) << 16) | ((b[off + 3] & 0xFF) << 24);
    }

    private static long readLongLE(byte[] b, int off) {
        long v = 0;
        for (int i = 7; i >= 0; i--) v = (v << 8) | (b[off + i] & 0xFF);
        return v;
    }

    private static byte[] readWholeFile(File file) throws Exception {
        // MANIFEST/.log 整文件读入：损坏存档里的巨型日志不能把内存吃光。
        if (file.length() > 512L * 1024 * 1024) {
            throw new EngineException("存档文件过大：" + file.getName());
        }
        FileInputStream in = new FileInputStream(file);
        try {
            ByteArrayOutputStream out = new ByteArrayOutputStream((int) Math.min(file.length(), 1 << 20));
            byte[] buf = new byte[65536];
            int n;
            while ((n = in.read(buf)) >= 0) out.write(buf, 0, n);
            return out.toByteArray();
        } finally {
            in.close();
        }
    }

    private static final class Cursor {
        final byte[] b;
        int p = 0;

        Cursor(byte[] b) { this.b = b; }

        long varint() throws EngineException {
            long r = 0;
            int shift = 0;
            while (true) {
                if (p >= b.length) throw new EngineException("数据截断（varint）");
                int x = b[p++] & 0xFF;
                r |= (long) (x & 0x7F) << shift;
                if ((x & 0x80) == 0) break;
                shift += 7;
                if (shift > 63) throw new EngineException("varint 过长");
            }
            return r;
        }

        int u8() throws EngineException {
            if (p >= b.length) throw new EngineException("数据截断");
            return b[p++] & 0xFF;
        }

        byte[] bytes(int n) throws EngineException {
            if (n < 0 || p + n > b.length) throw new EngineException("数据截断");
            byte[] out = Arrays.copyOfRange(b, p, p + n);
            p += n;
            return out;
        }

        void skip(int n) throws EngineException {
            if (n < 0 || p + n > b.length) throw new EngineException("数据截断");
            p += n;
        }
    }

    // ================= NBT 写入（小端） =================

    private static void nbtName(ByteArrayOutputStream out, String name) {
        byte[] b = name.getBytes(StandardCharsets.UTF_8);
        out.write(b.length & 0xFF);
        out.write((b.length >> 8) & 0xFF);
        out.write(b, 0, b.length);
    }

    private static void nbtByte(ByteArrayOutputStream out, String name, int v) {
        out.write(1);
        nbtName(out, name);
        out.write(v & 0xFF);
    }

    private static void nbtShort(ByteArrayOutputStream out, String name, int v) {
        out.write(2);
        nbtName(out, name);
        out.write(v & 0xFF);
        out.write((v >> 8) & 0xFF);
    }

    private static void nbtInt(ByteArrayOutputStream out, String name, int v) {
        out.write(3);
        nbtName(out, name);
        writeIntLE(out, v);
    }

    private static void nbtLong(ByteArrayOutputStream out, String name, long v) {
        out.write(4);
        nbtName(out, name);
        writeLongLE(out, v);
    }

    private static void nbtString(ByteArrayOutputStream out, String name, String v) {
        out.write(8);
        nbtName(out, name);
        nbtName(out, v);
    }

    private static void nbtCompound(ByteArrayOutputStream out, String name, byte[] body) {
        out.write(10);
        nbtName(out, name);
        out.write(body, 0, body.length);
        out.write(0);
    }

    private static void nbtListInt(ByteArrayOutputStream out, String name, int[] vals) {
        out.write(9);
        nbtName(out, name);
        out.write(3);
        writeIntLE(out, vals.length);
        for (int v : vals) writeIntLE(out, v);
    }

    /** 地图记录：字段顺序/取值照存档实测，总长 65732 字节。 */
    private static byte[] buildMapRecord(byte[] quantizedTile, long mapId, int xCenter, int zCenter) {
        ByteArrayOutputStream out = new ByteArrayOutputStream(65732);
        out.write(10);
        nbtName(out, "");
        // colors: byte array, 128x128 RGBA
        out.write(7);
        nbtName(out, "colors");
        writeIntLE(out, quantizedTile.length);
        out.write(quantizedTile, 0, quantizedTile.length);
        // decorations: 空列表（元素类型 0）
        out.write(9);
        nbtName(out, "decorations");
        out.write(0);
        writeIntLE(out, 0);
        nbtByte(out, "dimension", 0);
        nbtByte(out, "fullyExplored", 0);
        nbtShort(out, "height", 128);
        nbtLong(out, "mapId", mapId);
        nbtByte(out, "mapLocked", 1);
        nbtLong(out, "parentMapId", -1);
        nbtByte(out, "scale", 0);
        nbtByte(out, "unlimitedTracking", 0);
        nbtShort(out, "width", 128);
        nbtInt(out, "xCenter", xCenter);
        nbtInt(out, "zCenter", zCenter);
        out.write(0);
        return out.toByteArray();
    }

    /**
     * 结构模板。size=[sx,高,宽]，sx=带背板 2 / 无背板 1；
     * 索引 index=x*sy*sz+y*sz+z，y=0 底行、z=列，tile 行（顶=0）=高-1-y、列=z。
     * x=0 展示框层（facing_direction=4），x=1 背板层。
     */
    private static byte[] buildTemplate(int width, int height, Backing backing,
                                        long[] cellMapIds, String artName) {
        int sx = backing == Backing.NONE ? 1 : 2;
        int cellsPerLayer = width * height;

        // block_position_data：仅展示框格
        ByteArrayOutputStream bpd = new ByteArrayOutputStream();
        for (int y = 0; y < height; y++) {
            for (int z = 0; z < width; z++) {
                int index = y * width + z;
                int row = height - 1 - y;
                int col = z;
                long mapId = cellMapIds[row * width + col];
                ByteArrayOutputStream display = new ByteArrayOutputStream();
                nbtString(display, "Name", artName + " " + (row + 1) + "-" + (col + 1));
                ByteArrayOutputStream tag = new ByteArrayOutputStream();
                nbtLong(tag, "map_uuid", mapId);
                nbtCompound(tag, "display", display.toByteArray());
                ByteArrayOutputStream item = new ByteArrayOutputStream();
                nbtString(item, "Name", "minecraft:filled_map");
                nbtByte(item, "Count", 1);
                nbtCompound(item, "tag", tag.toByteArray());
                ByteArrayOutputStream be = new ByteArrayOutputStream();
                nbtString(be, "id", "ItemFrame");
                nbtCompound(be, "Item", item.toByteArray());
                ByteArrayOutputStream cell = new ByteArrayOutputStream();
                nbtCompound(cell, "block_entity_data", be.toByteArray());
                nbtCompound(bpd, Integer.toString(index), cell.toByteArray());
            }
        }

        // palette
        ByteArrayOutputStream paletteList = new ByteArrayOutputStream();
        paletteList.write(9);
        nbtName(paletteList, "block_palette");
        paletteList.write(10);
        writeIntLE(paletteList, sx);
        // [0] 展示框（照 imagemap 模板：无 val/version）
        ByteArrayOutputStream frameStates = new ByteArrayOutputStream();
        nbtInt(frameStates, "facing_direction", 4);
        nbtByte(frameStates, "item_frame_map_bit", 1);
        nbtString(paletteList, "name", "minecraft:frame");
        nbtCompound(paletteList, "states", frameStates.toByteArray());
        paletteList.write(0);
        // [1] 背板
        if (backing == Backing.SMOOTH_STONE) {
            nbtString(paletteList, "name", "minecraft:smooth_stone");
            nbtCompound(paletteList, "states", new byte[0]);
            nbtShort(paletteList, "val", 0);
            nbtInt(paletteList, "version", 18090528);
            paletteList.write(0);
        } else if (backing == Backing.QUARTZ) {
            ByteArrayOutputStream states = new ByteArrayOutputStream();
            nbtString(states, "chisel_type", "default");
            nbtString(states, "pillar_axis", "y");
            nbtString(paletteList, "name", "minecraft:quartz_block");
            nbtCompound(paletteList, "states", states.toByteArray());
            nbtShort(paletteList, "val", 0);
            nbtInt(paletteList, "version", 17959425);
            paletteList.write(0);
        }

        ByteArrayOutputStream def = new ByteArrayOutputStream();
        byte[] paletteBytes = paletteList.toByteArray();
        def.write(paletteBytes, 0, paletteBytes.length);
        nbtCompound(def, "block_position_data", bpd.toByteArray());
        ByteArrayOutputStream palette = new ByteArrayOutputStream();
        nbtCompound(palette, "default", def.toByteArray());

        // structure
        ByteArrayOutputStream structure = new ByteArrayOutputStream();
        structure.write(9);
        nbtName(structure, "block_indices");
        structure.write(9);
        writeIntLE(structure, 2);
        // layer0
        structure.write(3);
        writeIntLE(structure, sx * cellsPerLayer);
        for (int i = 0; i < cellsPerLayer; i++) writeIntLE(structure, 0);
        if (sx == 2) {
            for (int i = 0; i < cellsPerLayer; i++) writeIntLE(structure, 1);
        }
        // layer1 全 -1
        structure.write(3);
        writeIntLE(structure, sx * cellsPerLayer);
        for (int i = 0; i < sx * cellsPerLayer; i++) writeIntLE(structure, -1);
        // entities 空列表（元素类型 compound）
        structure.write(9);
        nbtName(structure, "entities");
        structure.write(10);
        writeIntLE(structure, 0);
        nbtCompound(structure, "palette", palette.toByteArray());

        ByteArrayOutputStream root = new ByteArrayOutputStream();
        root.write(10);
        nbtName(root, "");
        nbtInt(root, "format_version", 1);
        nbtListInt(root, "size", new int[]{sx, height, width});
        nbtCompound(root, "structure", structure.toByteArray());
        nbtListInt(root, "structure_world_origin", new int[]{0, 0, 0});
        root.write(0);
        return root.toByteArray();
    }

    // ================= NBT 解析 =================

    private static final class MapFields {
        int colorsOff = -1;
        int colorsLen = -1;
        int mapLocked = -1;
        int scale = -1;
        int dimension = -1;
        boolean hasCenter = false;
        int xCenter;
        int zCenter;
    }

    /** 只提取地图记录需要的字段（跳过 colors 本体，只记偏移），解析失败返回 null。 */
    private static MapFields parseMapFields(byte[] v) {
        try {
            NbtCursor c = new NbtCursor(v);
            if (c.u8() != 10) return null;
            c.name();
            MapFields f = new MapFields();
            boolean hasX = false, hasZ = false;
            while (true) {
                int type = c.u8();
                if (type == 0) break;
                String name = c.name();
                if (type == 7 && name.equals("colors")) {
                    int len = c.i32();
                    if (len < 0 || c.p + len > v.length) return null;
                    f.colorsOff = c.p;
                    f.colorsLen = len;
                    c.p += len;
                } else if (type == 1 && name.equals("mapLocked")) {
                    f.mapLocked = c.i8();
                } else if (type == 1 && name.equals("scale")) {
                    f.scale = c.i8();
                } else if (type == 1 && name.equals("dimension")) {
                    f.dimension = c.i8();
                } else if (type == 3 && name.equals("xCenter")) {
                    f.xCenter = c.i32();
                    hasX = true;
                } else if (type == 3 && name.equals("zCenter")) {
                    f.zCenter = c.i32();
                    hasZ = true;
                } else {
                    c.skipPayload(type);
                }
            }
            f.hasCenter = hasX && hasZ;
            return f;
        } catch (Exception e) {
            return null;
        }
    }

    private static final class NbtCursor {
        final byte[] b;
        int p = 0;

        NbtCursor(byte[] b) { this.b = b; }

        int u8() throws EngineException {
            if (p >= b.length) throw new EngineException("NBT 数据截断");
            return b[p++] & 0xFF;
        }

        int i8() throws EngineException {
            return (byte) u8();
        }

        int i16() throws EngineException {
            if (p + 2 > b.length) throw new EngineException("NBT 数据截断");
            int v = (b[p] & 0xFF) | ((b[p + 1] & 0xFF) << 8);
            p += 2;
            return (short) v;
        }

        int i32() throws EngineException {
            if (p + 4 > b.length) throw new EngineException("NBT 数据截断");
            int v = readIntLE(b, p);
            p += 4;
            return v;
        }

        long i64() throws EngineException {
            if (p + 8 > b.length) throw new EngineException("NBT 数据截断");
            long v = readLongLE(b, p);
            p += 8;
            return v;
        }

        String name() throws EngineException {
            int len = i16() & 0xFFFF;
            if (p + len > b.length) throw new EngineException("NBT 数据截断");
            String s = new String(b, p, len, StandardCharsets.UTF_8);
            p += len;
            return s;
        }

        void skipPayload(int type) throws EngineException {
            skipPayload(type, 0);
        }

        // 深度上限防恶意嵌套把栈打爆（StackOverflow 不是 Exception，
        // parseMapFields 的 catch 接不住会直接崩）；负长度必须拦，
        // 否则 p 倒退会在 compound 循环里打转/越界。
        void skipPayload(int type, int depth) throws EngineException {
            if (depth > 64) throw new EngineException("NBT 嵌套过深");
            switch (type) {
                case 1: p += 1; break;
                case 2: p += 2; break;
                case 3: case 5: p += 4; break;
                case 4: case 6: p += 8; break;
                case 7: {
                    int len = i32();
                    if (len < 0 || p + len > b.length) {
                        throw new EngineException("NBT 数据截断");
                    }
                    p += len;
                    break;
                }
                case 8: name(); break;
                case 9: {
                    int elem = u8();
                    int len = i32();
                    if (len < 0) throw new EngineException("NBT 列表长度异常");
                    for (int i = 0; i < len; i++) skipPayload(elem, depth + 1);
                    break;
                }
                case 10:
                    while (true) {
                        int t = u8();
                        if (t == 0) break;
                        name();
                        skipPayload(t, depth + 1);
                    }
                    break;
                case 11: {
                    int len = i32();
                    if (len < 0 || p + 4L * len > b.length) {
                        throw new EngineException("NBT 数据截断");
                    }
                    p += 4 * len;
                    break;
                }
                case 12: {
                    int len = i32();
                    if (len < 0 || p + 8L * len > b.length) {
                        throw new EngineException("NBT 数据截断");
                    }
                    p += 8 * len;
                    break;
                }
                default: throw new EngineException("NBT 标签类型异常：" + type);
            }
            if (p > b.length) throw new EngineException("NBT 数据截断");
        }

        Object parsePayload(int type) throws EngineException {
            return parsePayload(type, 0);
        }

        Object parsePayload(int type, int depth) throws EngineException {
            if (depth > 64) throw new EngineException("NBT 嵌套过深");
            switch (type) {
                case 1: return (byte) i8();
                case 2: return (short) i16();
                case 3: return i32();
                case 4: return i64();
                case 5: return Float.intBitsToFloat(i32());
                case 6: return Double.longBitsToDouble(i64());
                case 7: {
                    int len = i32();
                    if (len < 0 || p + len > b.length) throw new EngineException("NBT 数据截断");
                    byte[] out = Arrays.copyOfRange(b, p, p + len);
                    p += len;
                    return out;
                }
                case 8: return name();
                case 9: {
                    int elem = u8();
                    int len = i32();
                    if (len < 0 || len > b.length) {
                        throw new EngineException("NBT 列表长度异常");
                    }
                    List<Object> list = new ArrayList<>(Math.min(len, 1024));
                    for (int i = 0; i < len; i++) list.add(parsePayload(elem, depth + 1));
                    return list;
                }
                case 10: return parseCompoundBody(depth + 1);
                case 11: {
                    int len = i32();
                    if (len < 0 || p + 4L * len > b.length) {
                        throw new EngineException("NBT 数据截断");
                    }
                    int[] arr = new int[len];
                    for (int i = 0; i < len; i++) arr[i] = i32();
                    return arr;
                }
                case 12: {
                    int len = i32();
                    if (len < 0 || p + 8L * len > b.length) {
                        throw new EngineException("NBT 数据截断");
                    }
                    long[] arr = new long[len];
                    for (int i = 0; i < len; i++) arr[i] = i64();
                    return arr;
                }
                default: throw new EngineException("NBT 标签类型异常：" + type);
            }
        }

        Map<String, Object> parseCompoundBody() throws EngineException {
            return parseCompoundBody(0);
        }

        Map<String, Object> parseCompoundBody(int depth) throws EngineException {
            if (depth > 64) throw new EngineException("NBT 嵌套过深");
            Map<String, Object> map = new LinkedHashMap<>();
            while (true) {
                int type = u8();
                if (type == 0) break;
                String name = name();
                map.put(name, parsePayload(type, depth));
            }
            return map;
        }
    }

    private static Map<String, Object> parseNbtRoot(byte[] v) throws EngineException {
        NbtCursor c = new NbtCursor(v);
        if (c.u8() != 10) throw new EngineException("NBT 根节点不是 compound");
        c.name();
        return c.parseCompoundBody();
    }

    // ================= 自校验 =================

    private static void verifyNewTable(File tableFile, List<Entry> entries, Options o,
                                       String templateName, Backing backing,
                                       long[] cellMapIds, String artName,
                                       List<byte[]> uniqueTiles, int[] tileUniqueIdx,
                                       List<Integer> needNew, long[] uniqueMapIds)
            throws Exception {
        Map<String, byte[]> back = new HashMap<>();
        readTable(tableFile, true, (userKey, seq, type, value) -> {
            if (type != 1) throw new EngineException("自校验失败：新表含非写入条目");
            back.put(new String(userKey, StandardCharsets.UTF_8), value);
        });
        if (back.size() != entries.size()) {
            throw new EngineException("自校验失败：新表条目数不一致");
        }
        for (Entry e : entries) {
            byte[] v = back.get(new String(e.userKey, StandardCharsets.UTF_8));
            if (v == null || !Arrays.equals(v, e.value)) {
                throw new EngineException("自校验失败：新表回读内容不一致");
            }
        }
        // 新地图像素与量化 tile 一致 + 关键字段
        for (int u : needNew) {
            byte[] v = back.get("map_" + uniqueMapIds[u]);
            if (v == null || v.length != 65732) {
                throw new EngineException("自校验失败：新地图记录长度异常");
            }
            MapFields f = parseMapFields(v);
            if (f == null || f.mapLocked != 1 || f.scale != 0 || f.colorsLen != 65536
                    || !Arrays.equals(Arrays.copyOfRange(v, f.colorsOff, f.colorsOff + 65536),
                                       uniqueTiles.get(u))) {
                throw new EngineException("自校验失败：新地图像素不一致");
            }
        }
        // 模板关键字段
        byte[] tpl = back.get("structuretemplate_" + templateName);
        if (tpl == null) throw new EngineException("自校验失败：模板记录缺失");
        verifyTemplate(tpl, o.width, o.height, backing, cellMapIds, artName);
    }

    @SuppressWarnings("unchecked")
    private static void verifyTemplate(byte[] tpl, int width, int height, Backing backing,
                                       long[] cellMapIds, String artName) throws EngineException {
        int sx = backing == Backing.NONE ? 1 : 2;
        Map<String, Object> root = parseNbtRoot(tpl);
        if (asLong(root.get("format_version")) != 1) fail("format_version");
        List<Object> size = (List<Object>) root.get("size");
        if (size == null || size.size() != 3
                || asLong(size.get(0)) != sx || asLong(size.get(1)) != height
                || asLong(size.get(2)) != width) fail("size");
        List<Object> origin = (List<Object>) root.get("structure_world_origin");
        if (origin == null || origin.size() != 3
                || asLong(origin.get(0)) != 0 || asLong(origin.get(1)) != 0
                || asLong(origin.get(2)) != 0) fail("structure_world_origin");
        Map<String, Object> structure = (Map<String, Object>) root.get("structure");
        if (structure == null) fail("structure");
        List<Object> entities = (List<Object>) structure.get("entities");
        if (entities == null || !entities.isEmpty()) fail("entities");
        List<Object> indices = (List<Object>) structure.get("block_indices");
        if (indices == null || indices.size() != 2) fail("block_indices");
        List<Object> layer0 = (List<Object>) indices.get(0);
        List<Object> layer1 = (List<Object>) indices.get(1);
        int cells = sx * width * height;
        if (layer0.size() != cells || layer1.size() != cells) fail("block_indices 长度");
        for (int i = 0; i < cells; i++) {
            int expect0 = i < width * height ? 0 : 1;
            if (asLong(layer0.get(i)) != expect0) fail("block_indices layer0");
            if (asLong(layer1.get(i)) != -1) fail("block_indices layer1");
        }
        Map<String, Object> palette = (Map<String, Object>) structure.get("palette");
        Map<String, Object> def = palette == null ? null
                : (Map<String, Object>) palette.get("default");
        if (def == null) fail("palette.default");
        List<Object> blockPalette = (List<Object>) def.get("block_palette");
        if (blockPalette == null || blockPalette.size() != sx) fail("block_palette");
        Map<String, Object> frame = (Map<String, Object>) blockPalette.get(0);
        if (!"minecraft:frame".equals(frame.get("name"))) fail("palette 展示框");
        Map<String, Object> frameStates = (Map<String, Object>) frame.get("states");
        if (frameStates == null || asLong(frameStates.get("facing_direction")) != 4
                || asLong(frameStates.get("item_frame_map_bit")) != 1) fail("展示框 states");
        if (backing != Backing.NONE) {
            Map<String, Object> backEntry = (Map<String, Object>) blockPalette.get(1);
            String expectName = backing == Backing.SMOOTH_STONE
                    ? "minecraft:smooth_stone" : "minecraft:quartz_block";
            int expectVersion = backing == Backing.SMOOTH_STONE ? 18090528 : 17959425;
            if (!expectName.equals(backEntry.get("name"))
                    || asLong(backEntry.get("val")) != 0
                    || asLong(backEntry.get("version")) != expectVersion) fail("背板 palette");
            Map<String, Object> states = (Map<String, Object>) backEntry.get("states");
            if (states == null) fail("背板 states");
            if (backing == Backing.QUARTZ
                    && (!"default".equals(states.get("chisel_type"))
                        || !"y".equals(states.get("pillar_axis")))) fail("石英 states");
            if (backing == Backing.SMOOTH_STONE && !states.isEmpty()) fail("平滑石头 states");
        }
        Map<String, Object> bpd = (Map<String, Object>) def.get("block_position_data");
        if (bpd == null || bpd.size() != width * height) fail("block_position_data");
        for (int y = 0; y < height; y++) {
            for (int z = 0; z < width; z++) {
                int index = y * width + z;
                int row = height - 1 - y;
                Map<String, Object> cell = (Map<String, Object>) bpd.get(Integer.toString(index));
                Map<String, Object> be = cell == null ? null
                        : (Map<String, Object>) cell.get("block_entity_data");
                if (be == null || !"ItemFrame".equals(be.get("id"))) fail("ItemFrame");
                Map<String, Object> item = (Map<String, Object>) be.get("Item");
                if (item == null || !"minecraft:filled_map".equals(item.get("Name"))
                        || asLong(item.get("Count")) != 1) fail("filled_map 物品");
                Map<String, Object> tag = (Map<String, Object>) item.get("tag");
                if (tag == null || asLong(tag.get("map_uuid")) != cellMapIds[row * width + z]) {
                    fail("map_uuid");
                }
                Map<String, Object> display = (Map<String, Object>) tag.get("display");
                String expectName = artName + " " + (row + 1) + "-" + (z + 1);
                if (display == null || !expectName.equals(display.get("Name"))) {
                    fail("display.Name");
                }
            }
        }
    }

    private static void fail(String what) throws EngineException {
        throw new EngineException("自校验失败：模板字段异常（" + what + "）");
    }

    private static long asLong(Object o) {
        return o instanceof Number ? ((Number) o).longValue() : Long.MIN_VALUE;
    }
}
