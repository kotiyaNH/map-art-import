import ci.kz.kotiya.mapart.engine.MapArtEngine;
import ci.kz.kotiya.mapart.engine.SaveCryptoEngine;

import java.awt.Color;
import java.awt.Font;
import java.awt.Graphics2D;
import java.awt.image.BufferedImage;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.Comparator;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.zip.Inflater;
import java.util.zip.ZipEntry;
import java.util.zip.ZipOutputStream;

/**
 * 引擎本地实测：把 prototype-db/db 复制到 /tmp 临时目录（不动本体），
 * 程序生成测试图 tiles（渐变+图形+文字，非 prototype-test-512.png，
 * 因为那张图已注入 prototype-db、会被引擎全部复用，测不到新写入），
 * 独立校验（自带 LevelDB/NBT/MANIFEST 解析，不用引擎内部代码）：
 * 原有记录聚合哈希不变、新地图像素、模板逐格、MANIFEST、撞名、多次导入。
 */
public class EngineTest {

    static int checks = 0;

    static void check(boolean cond, String msg) {
        checks++;
        if (!cond) throw new AssertionError("校验失败：" + msg);
        System.out.println("  PASS " + msg);
    }

    public static void main(String[] args) throws Exception {
        String home = System.getenv("HOME") != null ? System.getenv("HOME")
                : System.getProperty("user.home");
        File srcDb = new File(args.length > 0 ? args[0]
                : home + "/workspace/minecraft-map-art-import/prototype-db/db");
        File workRoot = new File("/tmp/mapart-engine-test-" + System.currentTimeMillis());
        File db = new File(workRoot, "db");
        copyDir(srcDb, db);
        System.out.println("源 db（只读）: " + srcDb);
        System.out.println("临时副本: " + db);

        // ---------- 基线 ----------
        long t0 = System.currentTimeMillis();
        Aggregate before = aggregate(db, Collections.emptySet());
        ManifestInfo manBefore = parseManifest(db);
        long bytesBefore = dbBytes(db);
        long maxExistingBefore = maxFileNumber(db);
        System.out.printf("基线: records=%d maxSeq=%d manifest(next_file=%d last_seq=%d edits=%d) "
                        + "dbBytes=%d maxFileNum=%d 聚合哈希=%s (%dms)%n",
                before.count, before.maxSeq, manBefore.nextFile, manBefore.lastSequence,
                manBefore.edits, bytesBefore, maxExistingBefore, before.hash,
                System.currentTimeMillis() - t0);
        long seqBase = Math.max(before.maxSeq,
                Math.max(manBefore.lastSequence, logMaxSeq(db)));
        System.out.println("seq 基线(三者取 max) = " + seqBase);

        MapArtEngine.DbInfo info = MapArtEngine.scanDb(db, null);
        System.out.printf("scanDb: templates=%d mapCount=%d recordCount=%d%n",
                info.templateNames.size(), info.mapCount, info.recordCount);
        check(info.recordCount == before.count, "scanDb.recordCount 与独立扫描一致");
        check(info.mapCount == before.mapIds.size(), "scanDb.mapCount 与独立扫描一致");
        check(!info.templateNames.contains("mapart:海报1"), "scanDb 无待导入模板名");

        Set<String> allNewKeys = new HashSet<>();
        long expectedLastSeq = seqBase;
        long expectedNextFile = manBefore.nextFile;

        // ---------- 1) 4x4 平滑石头背板 ----------
        System.out.println("[1] 4x4 quantBits=5 SMOOTH_STONE mapart:海报1");
        List<byte[]> tiles4 = makeTiles(4, 4, 1, "海报1");
        check(uniqueQuantized(tiles4, 5) == 16, "4x4 量化后 16 块互不相同");
        MapArtEngine.Options o1 = options(4, 4, 5, "mapart:海报1", "海报1",
                MapArtEngine.Backing.SMOOTH_STONE);
        long estimate = MapArtEngine.estimateDelta(tiles4, o1);
        System.out.println("  estimateDelta = " + estimate + " 字节");
        check(estimate > 0, "estimateDelta > 0");

        ImportOutcome out1 = doImport(db, tiles4, o1, before, allNewKeys);
        expectedLastSeq += 17;
        check(out1.result.newMapCount == 16, "newMapCount=16（实际 " + out1.result.newMapCount + "）");
        check(out1.result.reusedMapCount == 0, "reusedMapCount=0");
        check(out1.newKeys.size() == 17, "新键 17 条（16 地图 + 1 模板）");
        verifyNewTable(db, out1, tiles4, 4, 4, 5, "mapart:海报1", "海报1", "SMOOTH_STONE");
        verifyManifestAndAggregate(db, before, allNewKeys, out1, expectedLastSeq);
        System.out.printf("  db 增量实测=%d Result.dbDeltaBytes=%d estimate=%d%n",
                out1.bytesAfter - out1.bytesBefore, out1.result.dbDeltaBytes, estimate);
        check(out1.result.dbDeltaBytes == out1.bytesAfter - out1.bytesBefore,
                "Result.dbDeltaBytes 与实测增量一致");

        // ---------- 2) 撞名 ----------
        System.out.println("[2] 同名再导入应报错且 db 不变");
        Map<String, Long> filesSnap = fileSizes(db);
        String manifestHashSnap = sha256Hex(Files.readAllBytes(manifestFile(db).toPath()));
        boolean threw = false;
        try {
            MapArtEngine.importTiles(db, tiles4, o1, null);
        } catch (MapArtEngine.EngineException e) {
            threw = true;
            System.out.println("  收到 EngineException: " + e.getMessage());
            check(e.getMessage().contains("模板名已存在"), "撞名报错信息正确");
        }
        check(threw, "撞名导入抛 EngineException");
        check(fileSizes(db).equals(filesSnap), "撞名后文件清单/大小不变");
        check(sha256Hex(Files.readAllBytes(manifestFile(db).toPath())).equals(manifestHashSnap),
                "撞名后 MANIFEST 字节不变");

        // ---------- 3) 2x2 无背板 ----------
        System.out.println("[3] 2x2 quantBits=5 NONE mapart:无背板1（同一副本连续导入）");
        List<byte[]> tiles2a = makeTiles(2, 2, 2, "无背板");
        MapArtEngine.Options o2 = options(2, 2, 5, "mapart:无背板1", "无背板1",
                MapArtEngine.Backing.NONE);
        ImportOutcome out2 = doImport(db, tiles2a, o2, before, allNewKeys);
        expectedLastSeq += 5;
        check(out2.result.newMapCount == 4, "newMapCount=4");
        check(out2.tableNumber == out1.tableNumber + 1,
                "文件号递增 " + out1.tableNumber + " -> " + out2.tableNumber);
        verifyNewTable(db, out2, tiles2a, 2, 2, 5, "mapart:无背板1", "无背板1", "NONE");
        verifyManifestAndAggregate(db, before, allNewKeys, out2, expectedLastSeq);
        System.out.println("  db 增量实测=" + (out2.bytesAfter - out2.bytesBefore));

        // ---------- 4) 2x2 石英背板 ----------
        System.out.println("[4] 2x2 quantBits=4 QUARTZ mapart:石英1");
        List<byte[]> tiles2b = makeTiles(2, 2, 3, "石英");
        MapArtEngine.Options o3 = options(2, 2, 4, "mapart:石英1", "石英1",
                MapArtEngine.Backing.QUARTZ);
        ImportOutcome out3 = doImport(db, tiles2b, o3, before, allNewKeys);
        expectedLastSeq += 5;
        check(out3.result.newMapCount == 4, "newMapCount=4");
        check(out3.tableNumber == out2.tableNumber + 1,
                "文件号递增 " + out2.tableNumber + " -> " + out3.tableNumber);
        verifyNewTable(db, out3, tiles2b, 2, 2, 4, "mapart:石英1", "石英1", "QUARTZ");
        verifyManifestAndAggregate(db, before, allNewKeys, out3, expectedLastSeq);
        System.out.println("  db 增量实测=" + (out3.bytesAfter - out3.bytesBefore));

        // ---------- 4b) 回归：Options 不设 quantBits 用默认 5，不报量化错 ----------
        System.out.println("[4b] 1x1 不设 quantBits（默认 5）mapart:默认档");
        List<byte[]> tiles1a = makeTiles(1, 1, 4, "默认档");
        MapArtEngine.Options oDef = new MapArtEngine.Options();
        oDef.width = 1; oDef.height = 1;
        oDef.templateName = "mapart:默认档"; oDef.artName = "默认档";
        oDef.backing = MapArtEngine.Backing.SMOOTH_STONE;
        check(oDef.quantBits == 5, "Options.quantBits 默认值 = 5");
        ImportOutcome outDef = doImport(db, tiles1a, oDef, before, allNewKeys);
        expectedLastSeq += 2;
        check(outDef.result.newMapCount == 1, "默认档 newMapCount=1");
        verifyNewTable(db, outDef, tiles1a, 1, 1, 5, "mapart:默认档", "默认档", "SMOOTH_STONE");
        verifyManifestAndAggregate(db, before, allNewKeys, outDef, expectedLastSeq);

        // ---------- 4c) 回归：8bit 原图档导入成功（5/4 已在 [1][4] 覆盖） ----------
        System.out.println("[4c] 1x1 quantBits=8 SMOOTH_STONE mapart:原图档");
        List<byte[]> tiles1b = makeTiles(1, 1, 5, "原图档");
        MapArtEngine.Options o8 = options(1, 1, 8, "mapart:原图档", "原图档",
                MapArtEngine.Backing.SMOOTH_STONE);
        ImportOutcome out8 = doImport(db, tiles1b, o8, before, allNewKeys);
        expectedLastSeq += 2;
        check(out8.result.newMapCount == 1, "8bit newMapCount=1");
        verifyNewTable(db, out8, tiles1b, 1, 1, 8, "mapart:原图档", "原图档", "SMOOTH_STONE");
        verifyManifestAndAggregate(db, before, allNewKeys, out8, expectedLastSeq);

        // ---------- 5) 合成小库：去重/复用/取消/MANIFEST padding+分片/.log seq ----------
        syntheticTests(workRoot);

        // ---------- 5b) 网易加密往返 ----------
        cryptoTests(workRoot);

        // ---------- 收尾 ----------
        MapArtEngine.DbInfo infoAfter = MapArtEngine.scanDb(db, null);
        System.out.printf("导入后 scanDb: templates=%d mapCount=%d recordCount=%d%n",
                infoAfter.templateNames.size(), infoAfter.mapCount, infoAfter.recordCount);
        check(infoAfter.templateNames.containsAll(
                Arrays.asList("mapart:海报1", "mapart:无背板1", "mapart:石英1",
                        "mapart:默认档", "mapart:原图档")),
                "scanDb 含 5 个新模板");
        check(infoAfter.mapCount == info.mapCount + 26, "mapCount 增加 26");
        check(infoAfter.recordCount == before.count + 31, "recordCount 增加 31（17+5+5+2+2）");
        System.out.printf("db 总增量: %d -> %d (+%d)%n", bytesBefore, dbBytes(db),
                dbBytes(db) - bytesBefore);
        System.out.println("ALL PASS, checks=" + checks + ", 临时副本保留在 " + db);
    }

    static MapArtEngine.Options options(int w, int h, int bits, String tpl, String art,
                                        MapArtEngine.Backing backing) {
        MapArtEngine.Options o = new MapArtEngine.Options();
        o.width = w;
        o.height = h;
        o.quantBits = bits;
        o.templateName = tpl;
        o.artName = art;
        o.backing = backing;
        return o;
    }

    static final class ImportOutcome {
        MapArtEngine.Result result;
        Set<String> newKeys;
        long tableNumber;
        long bytesBefore;
        long bytesAfter;
        long seqMin;
        long seqMax;
    }

    static ImportOutcome doImport(File db, List<byte[]> tiles, MapArtEngine.Options o,
                                  Aggregate before, Set<String> allNewKeys) throws Exception {
        ImportOutcome out = new ImportOutcome();
        out.bytesBefore = dbBytes(db);
        Set<String> keysBeforeImport = currentKeys(db, before, allNewKeys);
        long t0 = System.currentTimeMillis();
        out.result = MapArtEngine.importTiles(db, tiles, o, new MapArtEngine.Progress() {
            public void onProgress(String stage, long done, long total) {
                System.out.println("    progress: " + stage + " " + done + "/" + total);
            }
            public boolean isCancelled() { return false; }
        });
        System.out.println("  importTiles 用时 " + (System.currentTimeMillis() - t0) + "ms");
        out.bytesAfter = dbBytes(db);
        // 新表 = 编号最大的 .ldb
        File newest = newestTable(db);
        out.tableNumber = fileNumber(newest.getName());
        out.newKeys = new HashSet<>();
        out.seqMin = Long.MAX_VALUE;
        out.seqMax = Long.MIN_VALUE;
        for (RawEntry e : readTable(newest, true)) {
            String k = new String(e.userKey, StandardCharsets.ISO_8859_1);
            out.newKeys.add(k);
            out.seqMin = Math.min(out.seqMin, e.seq);
            out.seqMax = Math.max(out.seqMax, e.seq);
            check(!keysBeforeImport.contains(k), "新键此前不存在: "
                    + new String(e.userKey, StandardCharsets.UTF_8));
        }
        allNewKeys.addAll(out.newKeys);
        return out;
    }

    /** 当前全部键 = 基线键 + 此前新键（避免每次全扫取键集）。 */
    static Set<String> currentKeys(File db, Aggregate before, Set<String> allNewKeys) {
        Set<String> s = new HashSet<>(before.keys);
        s.addAll(allNewKeys);
        return s;
    }

    static void verifyManifestAndAggregate(File db, Aggregate before, Set<String> allNewKeys,
                                           ImportOutcome out, long expectedLastSeq)
            throws Exception {
        ManifestInfo man = parseManifest(db);
        System.out.printf("  MANIFEST: next_file=%d last_seq=%d edits=%d%n",
                man.nextFile, man.lastSequence, man.edits);
        check(man.nextFile == out.tableNumber + 1, "MANIFEST next_file = 新表号+1");
        check(man.lastSequence == expectedLastSeq,
                "MANIFEST last_sequence = " + expectedLastSeq + "（实际 " + man.lastSequence + "）");
        check(out.seqMax == expectedLastSeq && out.seqMin == expectedLastSeq - out.newKeys.size() + 1,
                "新表 seq 连续 " + out.seqMin + ".." + out.seqMax);
        Aggregate after = aggregate(db, allNewKeys);
        check(after.count == before.count, "排除新键后记录数不变 " + after.count);
        check(after.hash.equals(before.hash), "原有记录聚合哈希不变");
    }

    /** 回读新表（CRC 校验）逐格验模板与地图像素。 */
    @SuppressWarnings("unchecked")
    static void verifyNewTable(File db, ImportOutcome out, List<byte[]> tiles, int w, int h,
                               int bits, String tplName, String artName, String backing)
            throws Exception {
        File table = new File(db, String.format("%06d.ldb", out.tableNumber));
        Map<String, byte[]> entries = new HashMap<>();
        for (RawEntry e : readTable(table, true)) {
            entries.put(new String(e.userKey, StandardCharsets.UTF_8), e.value);
        }
        byte[] tpl = entries.get("structuretemplate_" + tplName);
        check(tpl != null, "新表含模板记录 structuretemplate_" + tplName);
        Map<String, Object> root = parseNbt(tpl);
        int sx = backing.equals("NONE") ? 1 : 2;
        check(asLong(root.get("format_version")) == 1, "format_version=1");
        List<Object> size = (List<Object>) root.get("size");
        check(size.size() == 3 && asLong(size.get(0)) == sx && asLong(size.get(1)) == h
                && asLong(size.get(2)) == w, "size=[" + sx + "," + h + "," + w + "]");
        List<Object> origin = (List<Object>) root.get("structure_world_origin");
        check(origin.size() == 3 && asLong(origin.get(0)) == 0 && asLong(origin.get(1)) == 0
                && asLong(origin.get(2)) == 0, "structure_world_origin=[0,0,0]");
        Map<String, Object> structure = (Map<String, Object>) root.get("structure");
        check(((List<Object>) structure.get("entities")).isEmpty(), "entities 为空");
        List<Object> indices = (List<Object>) structure.get("block_indices");
        List<Object> layer0 = (List<Object>) indices.get(0);
        List<Object> layer1 = (List<Object>) indices.get(1);
        check(layer0.size() == sx * w * h && layer1.size() == sx * w * h, "block_indices 长度");
        boolean layersOk = true;
        for (int x = 0; x < sx; x++) {
            for (int y = 0; y < h; y++) {
                for (int z = 0; z < w; z++) {
                    int i = x * h * w + y * w + z;
                    if (asLong(layer0.get(i)) != x) layersOk = false;
                    if (asLong(layer1.get(i)) != -1) layersOk = false;
                }
            }
        }
        check(layersOk, "layer0 展示框/背板逐格 + layer1 全 -1");
        Map<String, Object> def = (Map<String, Object>)
                ((Map<String, Object>) structure.get("palette")).get("default");
        List<Object> palette = (List<Object>) def.get("block_palette");
        check(palette.size() == sx, "block_palette 条数=" + sx);
        Map<String, Object> frame = (Map<String, Object>) palette.get(0);
        Map<String, Object> frameStates = (Map<String, Object>) frame.get("states");
        check("minecraft:frame".equals(frame.get("name"))
                && asLong(frameStates.get("facing_direction")) == 4
                && asLong(frameStates.get("item_frame_map_bit")) == 1
                && !frame.containsKey("val") && !frame.containsKey("version"),
                "palette[0] 展示框 facing=4 map_bit=1 无 val/version");
        if (backing.equals("SMOOTH_STONE")) {
            Map<String, Object> b = (Map<String, Object>) palette.get(1);
            check("minecraft:smooth_stone".equals(b.get("name"))
                    && ((Map<String, Object>) b.get("states")).isEmpty()
                    && asLong(b.get("val")) == 0 && asLong(b.get("version")) == 18090528,
                    "palette[1] 平滑石头 states{} val=0 version=18090528");
        } else if (backing.equals("QUARTZ")) {
            Map<String, Object> b = (Map<String, Object>) palette.get(1);
            Map<String, Object> st = (Map<String, Object>) b.get("states");
            check("minecraft:quartz_block".equals(b.get("name"))
                    && "default".equals(st.get("chisel_type"))
                    && "y".equals(st.get("pillar_axis"))
                    && asLong(b.get("val")) == 0 && asLong(b.get("version")) == 17959425,
                    "palette[1] 石英 chisel=default pillar=y val=0 version=17959425");
        }
        Map<String, Object> bpd = (Map<String, Object>) def.get("block_position_data");
        check(bpd.size() == w * h, "block_position_data 条数=" + (w * h));
        Set<Long> centers = new HashSet<>();
        for (int y = 0; y < h; y++) {
            for (int z = 0; z < w; z++) {
                int index = y * w + z;
                int row = h - 1 - y;
                Map<String, Object> be = (Map<String, Object>)
                        ((Map<String, Object>) bpd.get(Integer.toString(index)))
                                .get("block_entity_data");
                check("ItemFrame".equals(be.get("id")), "格 " + index + " id=ItemFrame");
                Map<String, Object> item = (Map<String, Object>) be.get("Item");
                Map<String, Object> tag = (Map<String, Object>) item.get("tag");
                long uuid = asLong(tag.get("map_uuid"));
                String displayName = (String)
                        ((Map<String, Object>) tag.get("display")).get("Name");
                check("minecraft:filled_map".equals(item.get("Name"))
                        && asLong(item.get("Count")) == 1, "格 " + index + " filled_map x1");
                check(displayName.equals(artName + " " + (row + 1) + "-" + (z + 1)),
                        "格 " + index + " display.Name=" + displayName);
                byte[] mapRec = entries.get("map_" + uuid);
                check(mapRec != null, "格 " + index + " 地图记录存在 map_" + uuid);
                check(mapRec.length == 65732, "地图记录长 65732");
                Map<String, Object> map = parseNbt(mapRec);
                byte[] colors = (byte[]) map.get("colors");
                check(Arrays.equals(colors, quantize(tiles.get(row * w + z), bits)),
                        "格 " + index + " 像素与量化 tile[" + row + "][" + z + "] 一致");
                check(asLong(map.get("mapId")) == uuid && asLong(map.get("mapLocked")) == 1
                        && asLong(map.get("scale")) == 0 && asLong(map.get("parentMapId")) == -1
                        && asLong(map.get("width")) == 128 && asLong(map.get("height")) == 128
                        && asLong(map.get("dimension")) == 0
                        && asLong(map.get("fullyExplored")) == 0
                        && asLong(map.get("unlimitedTracking")) == 0
                        && ((List<Object>) map.get("decorations")).isEmpty(),
                        "格 " + index + " 地图字段 mapLocked/scale/parent/尺寸");
                long cx = asLong(map.get("xCenter"));
                long cz = asLong(map.get("zCenter"));
                check(cx % 128 == 0 && cz % 128 == 0, "格 " + index + " 中心 %128==0 ("
                        + cx + "," + cz + ")");
                check(centers.add((cx << 32) | (cz & 0xFFFFFFFFL)), "格 " + index + " 中心不重复");
            }
        }
    }

    // ================= 测试图生成 =================

    /** 程序生成渐变+图形+文字，variant 改变配色/文字保证与存档已有画面不同。 */
    static List<byte[]> makeTiles(int w, int h, int variant, String label) {
        int W = w * 128, H = h * 128;
        BufferedImage img = new BufferedImage(W, H, BufferedImage.TYPE_INT_ARGB);
        for (int y = 0; y < H; y++) {
            for (int x = 0; x < W; x++) {
                int r = (x * 255 / Math.max(1, W - 1) + variant * 37) & 0xFF;
                int g = (y * 255 / Math.max(1, H - 1) + variant * 91) & 0xFF;
                int b = ((x + y) * 255 / Math.max(1, W + H - 2) + variant * 53) & 0xFF;
                img.setRGB(x, y, (255 << 24) | (r << 16) | (g << 8) | b);
            }
        }
        Graphics2D g = img.createGraphics();
        g.setColor(new Color(255, 180, 40, 200));
        g.fillOval(W / 8, H / 8, W / 2, H / 2);
        g.setColor(Color.WHITE);
        g.drawOval(W / 8, H / 8, W / 2, H / 2);
        g.setColor(new Color(30, 90, 200, 190));
        g.fillRect(W / 2, H / 2, W / 3, H / 3);
        g.setColor(new Color(40, 200, 120, 200));
        g.fillPolygon(new int[]{W * 3 / 4, W - 10, W / 2 + 20},
                new int[]{10, H / 3, H / 3}, 3);
        g.setFont(new Font(Font.SANS_SERIF, Font.BOLD, Math.max(20, W / 9)));
        g.setColor(Color.BLACK);
        g.drawString(label + " v" + variant, 18, H - 16);
        g.setColor(Color.WHITE);
        g.drawString(label + " v" + variant, 16, H - 18);
        g.dispose();
        List<byte[]> tiles = new ArrayList<>();
        for (int row = 0; row < h; row++) {
            for (int col = 0; col < w; col++) {
                byte[] tile = new byte[65536];
                for (int y = 0; y < 128; y++) {
                    for (int x = 0; x < 128; x++) {
                        int argb = img.getRGB(col * 128 + x, row * 128 + y);
                        int i = (y * 128 + x) * 4;
                        tile[i] = (byte) (argb >> 16);
                        tile[i + 1] = (byte) (argb >> 8);
                        tile[i + 2] = (byte) argb;
                        tile[i + 3] = (byte) (argb >> 24);
                    }
                }
                tiles.add(tile);
            }
        }
        return tiles;
    }

    static byte[] quantize(byte[] tile, int bits) {
        int mask = bits == 5 ? 0xF8 : bits == 4 ? 0xF0 : 0xFF;
        byte[] out = new byte[tile.length];
        for (int i = 0; i < tile.length; i += 4) {
            out[i] = (byte) (tile[i] & mask);
            out[i + 1] = (byte) (tile[i + 1] & mask);
            out[i + 2] = (byte) (tile[i + 2] & mask);
            out[i + 3] = (byte) 255;
        }
        return out;
    }

    static int uniqueQuantized(List<byte[]> tiles, int bits) {
        Set<String> s = new HashSet<>();
        for (byte[] t : tiles) s.add(sha256Hex(quantize(t, bits)));
        return s.size();
    }

    // ================= 独立 LevelDB 读取 =================

    static final class RawEntry {
        byte[] userKey;
        long seq;
        int type;
        byte[] value;
    }

    interface EntryCallback { void on(RawEntry e) throws Exception; }

    static List<File> tableFiles(File db) {
        List<File> out = new ArrayList<>();
        for (File f : db.listFiles()) {
            if (f.getName().endsWith(".ldb") || f.getName().endsWith(".sst")) out.add(f);
        }
        out.sort(Comparator.comparing(File::getName));
        return out;
    }

    static File newestTable(File db) {
        File best = null;
        for (File f : tableFiles(db)) {
            if (best == null || fileNumber(f.getName()) > fileNumber(best.getName())) best = f;
        }
        return best;
    }

    static long fileNumber(String name) {
        try {
            if (name.startsWith("MANIFEST-")) return Long.parseLong(name.substring(9));
            int dot = name.indexOf('.');
            return dot > 0 ? Long.parseLong(name.substring(0, dot)) : 0;
        } catch (NumberFormatException e) {
            return 0;
        }
    }

    static long maxFileNumber(File db) {
        long max = 0;
        for (File f : db.listFiles()) max = Math.max(max, fileNumber(f.getName()));
        return max;
    }

    static void forEachEntry(File table, boolean verifyCrc, EntryCallback cb) throws Exception {
        byte[] d = Files.readAllBytes(table.toPath());
        byte[] footer = Arrays.copyOfRange(d, d.length - 48, d.length);
        if (readLongLE(footer, 40) != 0xdb4775248b80fb57L) {
            throw new AssertionError("表魔数错误 " + table.getName());
        }
        int[] pos = {0};
        readHandle(footer, pos); // metaindex
        long[] index = readHandle(footer, pos);
        List<long[]> handles = new ArrayList<>();
        parseBlock(readBlock(d, index, verifyCrc), (k, v) -> {
            int[] p = {0};
            handles.add(readHandle(v, p));
        });
        for (long[] h : handles) {
            parseBlock(readBlock(d, h, verifyCrc), (ikey, v) -> {
                RawEntry e = new RawEntry();
                long tag = readLongLE(ikey, ikey.length - 8);
                e.userKey = Arrays.copyOf(ikey, ikey.length - 8);
                e.seq = tag >>> 8;
                e.type = (int) (tag & 0xFF);
                e.value = v;
                cb.on(e);
            });
        }
    }

    static List<RawEntry> readTable(File table, boolean verifyCrc) throws Exception {
        List<RawEntry> out = new ArrayList<>();
        forEachEntry(table, verifyCrc, out::add);
        return out;
    }

    interface BlockCallback { void on(byte[] k, byte[] v) throws Exception; }

    static void parseBlock(byte[] data, BlockCallback cb) throws Exception {
        int restarts = readIntLE(data, data.length - 4);
        int end = data.length - 4 - 4 * restarts;
        int[] pos = {0};
        byte[] last = new byte[0];
        while (pos[0] < end) {
            int shared = (int) varint(data, pos);
            int nonShared = (int) varint(data, pos);
            int valueLen = (int) varint(data, pos);
            byte[] key = new byte[shared + nonShared];
            System.arraycopy(last, 0, key, 0, shared);
            System.arraycopy(data, pos[0], key, shared, nonShared);
            pos[0] += nonShared;
            byte[] value = Arrays.copyOfRange(data, pos[0], pos[0] + valueLen);
            pos[0] += valueLen;
            last = key;
            cb.on(key, value);
        }
    }

    static byte[] readBlock(byte[] d, long[] handle, boolean verifyCrc) throws Exception {
        int off = (int) handle[0];
        int size = (int) handle[1];
        byte[] raw = Arrays.copyOfRange(d, off, off + size);
        int type = d[off + size] & 0xFF;
        if (verifyCrc) {
            long stored = readIntLE(d, off + size + 1) & 0xFFFFFFFFL;
            if (stored != maskCrc(crc32c(type, raw))) {
                throw new AssertionError("块 CRC 校验失败");
            }
        }
        if (type == 0) return raw;
        Inflater inf = new Inflater(type == 4);
        try {
            inf.setInput(raw);
            ByteArrayOutputStream out = new ByteArrayOutputStream();
            byte[] buf = new byte[65536];
            while (!inf.finished()) {
                int n = inf.inflate(buf);
                if (n == 0) break;
                out.write(buf, 0, n);
            }
            return out.toByteArray();
        } finally {
            inf.end();
        }
    }

    static long[] readHandle(byte[] b, int[] pos) {
        return new long[]{varint(b, pos), varint(b, pos)};
    }

    static long varint(byte[] b, int[] pos) {
        long r = 0;
        int shift = 0;
        while (true) {
            int x = b[pos[0]++] & 0xFF;
            r |= (long) (x & 0x7F) << shift;
            if ((x & 0x80) == 0) break;
            shift += 7;
        }
        return r;
    }

    // CRC32C（独立实现）
    static final int[] CRC_TABLE = buildCrcTable();

    static int[] buildCrcTable() {
        int[] t = new int[256];
        for (int i = 0; i < 256; i++) {
            int crc = i;
            for (int j = 0; j < 8; j++) crc = (crc >>> 1) ^ ((crc & 1) != 0 ? 0x82F63B78 : 0);
            t[i] = crc;
        }
        return t;
    }

    static long crc32c(int typeByte, byte[] data) {
        int crc = 0xFFFFFFFF;
        crc = CRC_TABLE[(crc ^ typeByte) & 0xFF] ^ (crc >>> 8);
        for (byte b : data) crc = CRC_TABLE[(crc ^ b) & 0xFF] ^ (crc >>> 8);
        return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFFL;
    }

    static long maskCrc(long crc) {
        return (((crc >>> 15) | ((crc << 17) & 0xFFFFFFFFL)) + 0xa282ead8L) & 0xFFFFFFFFL;
    }

    static int readIntLE(byte[] b, int off) {
        return (b[off] & 0xFF) | ((b[off + 1] & 0xFF) << 8)
                | ((b[off + 2] & 0xFF) << 16) | ((b[off + 3] & 0xFF) << 24);
    }

    static long readLongLE(byte[] b, int off) {
        long v = 0;
        for (int i = 7; i >= 0; i--) v = (v << 8) | (b[off + i] & 0xFF);
        return v;
    }

    // ================= 聚合哈希 / MANIFEST =================

    static final class Aggregate {
        long count;
        long maxSeq;
        String hash;
        Set<String> keys = new HashSet<>();
        Set<Long> mapIds = new HashSet<>();
    }

    /** 照原型算法：userkey + 小端 len + sha256(value) 顺序累积（表文件名序、表内序）。 */
    static Aggregate aggregate(File db, Set<String> excludeKeys) throws Exception {
        Aggregate a = new Aggregate();
        MessageDigest h = MessageDigest.getInstance("SHA-256");
        for (File table : tableFiles(db)) {
            forEachEntry(table, false, e -> {
                if (e.seq > a.maxSeq) a.maxSeq = e.seq;
                String k = new String(e.userKey, StandardCharsets.ISO_8859_1);
                if (excludeKeys.contains(k)) return;
                a.count++;
                a.keys.add(k);
                if (k.startsWith("map_")) {
                    try { a.mapIds.add(Long.parseLong(k.substring(4))); }
                    catch (NumberFormatException ignored) {}
                }
                h.update(e.userKey);
                byte[] len = new byte[8];
                for (int i = 0; i < 8; i++) len[i] = (byte) ((long) e.value.length >> (8 * i));
                h.update(len);
                h.update(MessageDigest.getInstance("SHA-256").digest(e.value));
            });
        }
        a.hash = hex(h.digest());
        return a;
    }

    static final class ManifestInfo {
        long nextFile;
        long lastSequence;
        long logNumber;
        int edits;
    }

    static File manifestFile(File db) throws IOException {
        String name = new String(Files.readAllBytes(new File(db, "CURRENT").toPath()),
                StandardCharsets.UTF_8).trim();
        return new File(db, name);
    }

    /** log 格式解析：32KB 分块、记录类型 1/2/3/4、CRC 校验、padding 跳过。 */
    static List<byte[]> readLogPayloads(File file) throws Exception {
        byte[] data = Files.readAllBytes(file.toPath());
        List<byte[]> out = new ArrayList<>();
        ByteArrayOutputStream fragment = null;
        int pos = 0;
        while (pos < data.length) {
            int blockRemaining = 32768 - (pos % 32768);
            if (blockRemaining < 7) {
                pos += blockRemaining;
                continue;
            }
            if (data.length - pos < 7) break;
            long stored = readIntLE(data, pos) & 0xFFFFFFFFL;
            int len = (data[pos + 4] & 0xFF) | ((data[pos + 5] & 0xFF) << 8);
            int type = data[pos + 6] & 0xFF;
            if (stored == 0 && len == 0 && type == 0) {
                pos += blockRemaining;
                continue;
            }
            byte[] payload = Arrays.copyOfRange(data, pos + 7, pos + 7 + len);
            if (stored != maskCrc(crc32c(type, payload))) {
                throw new AssertionError(file.getName() + " CRC 校验失败 @ " + pos);
            }
            pos += 7 + len;
            if (type == 1) out.add(payload);
            else if (type == 2) {
                fragment = new ByteArrayOutputStream();
                fragment.write(payload, 0, payload.length);
            } else if (type == 3) {
                fragment.write(payload, 0, payload.length);
            } else if (type == 4) {
                fragment.write(payload, 0, payload.length);
                out.add(fragment.toByteArray());
                fragment = null;
            } else {
                throw new AssertionError("log 记录类型异常 " + type);
            }
        }
        if (fragment != null) throw new AssertionError("log 分片不完整");
        return out;
    }

    static ManifestInfo parseManifest(File db) throws Exception {
        ManifestInfo info = new ManifestInfo();
        for (byte[] payload : readLogPayloads(manifestFile(db))) {
            info.edits++;
            int[] pos = {0};
            while (pos[0] < payload.length) {
                long tag = varint(payload, pos);
                if (tag == 1) { int len = (int) varint(payload, pos); pos[0] += len; }
                else if (tag == 2) info.logNumber = varint(payload, pos);
                else if (tag == 3) info.nextFile = varint(payload, pos);
                else if (tag == 4) info.lastSequence = varint(payload, pos);
                else if (tag == 5) {
                    varint(payload, pos);
                    int len = (int) varint(payload, pos);
                    pos[0] += len;
                }
                else if (tag == 6) { varint(payload, pos); varint(payload, pos); }
                else if (tag == 7) {
                    varint(payload, pos); varint(payload, pos); varint(payload, pos);
                    int len1 = (int) varint(payload, pos);
                    pos[0] += len1;
                    int len2 = (int) varint(payload, pos);
                    pos[0] += len2;
                } else if (tag == 9) varint(payload, pos);
                else throw new AssertionError("MANIFEST 未知 tag " + tag);
            }
        }
        return info;
    }

    static long logMaxSeq(File db) throws Exception {
        long max = 0;
        for (File f : db.listFiles()) {
            if (!f.getName().endsWith(".log")) continue;
            for (byte[] payload : readLogPayloads(f)) {
                if (payload.length < 12) continue;
                long seq = readLongLE(payload, 0);
                long count = readIntLE(payload, 8) & 0xFFFFFFFFL;
                if (count > 0) max = Math.max(max, seq + count - 1);
            }
        }
        return max;
    }

    // ================= 独立 NBT 解析 =================

    static Map<String, Object> parseNbt(byte[] v) {
        int[] pos = {0};
        if ((v[pos[0]++] & 0xFF) != 10) throw new AssertionError("NBT 根不是 compound");
        readName(v, pos);
        return parseCompound(v, pos);
    }

    static String readName(byte[] v, int[] pos) {
        int len = (v[pos[0]] & 0xFF) | ((v[pos[0] + 1] & 0xFF) << 8);
        pos[0] += 2;
        String s = new String(v, pos[0], len, StandardCharsets.UTF_8);
        pos[0] += len;
        return s;
    }

    static Map<String, Object> parseCompound(byte[] v, int[] pos) {
        Map<String, Object> map = new LinkedHashMap<>();
        while (true) {
            int type = v[pos[0]++] & 0xFF;
            if (type == 0) break;
            String name = readName(v, pos);
            map.put(name, parsePayload(v, pos, type));
        }
        return map;
    }

    static Object parsePayload(byte[] v, int[] pos, int type) {
        switch (type) {
            case 1: return (byte) v[pos[0]++];
            case 2: {
                int x = (v[pos[0]] & 0xFF) | ((v[pos[0] + 1] & 0xFF) << 8);
                pos[0] += 2;
                return (short) x;
            }
            case 3: {
                int x = readIntLE(v, pos[0]);
                pos[0] += 4;
                return x;
            }
            case 4: {
                long x = readLongLE(v, pos[0]);
                pos[0] += 8;
                return x;
            }
            case 5: {
                int x = readIntLE(v, pos[0]);
                pos[0] += 4;
                return Float.intBitsToFloat(x);
            }
            case 6: {
                long x = readLongLE(v, pos[0]);
                pos[0] += 8;
                return Double.longBitsToDouble(x);
            }
            case 7: {
                int len = readIntLE(v, pos[0]);
                pos[0] += 4;
                byte[] out = Arrays.copyOfRange(v, pos[0], pos[0] + len);
                pos[0] += len;
                return out;
            }
            case 8: return readName(v, pos);
            case 9: {
                int elem = v[pos[0]++] & 0xFF;
                int len = readIntLE(v, pos[0]);
                pos[0] += 4;
                List<Object> list = new ArrayList<>();
                for (int i = 0; i < len; i++) list.add(parsePayload(v, pos, elem));
                return list;
            }
            case 10: return parseCompound(v, pos);
            case 11: {
                int len = readIntLE(v, pos[0]);
                pos[0] += 4;
                int[] arr = new int[len];
                for (int i = 0; i < len; i++) { arr[i] = readIntLE(v, pos[0]); pos[0] += 4; }
                return arr;
            }
            case 12: {
                int len = readIntLE(v, pos[0]);
                pos[0] += 4;
                long[] arr = new long[len];
                for (int i = 0; i < len; i++) { arr[i] = readLongLE(v, pos[0]); pos[0] += 8; }
                return arr;
            }
            default: throw new AssertionError("NBT 标签异常 " + type);
        }
    }

    static long asLong(Object o) {
        return o instanceof Number ? ((Number) o).longValue() : Long.MIN_VALUE;
    }

    // ================= 文件工具 =================

    static void copyDir(File src, File dst) throws IOException {
        if (!dst.mkdirs() && !dst.isDirectory()) throw new IOException("无法建目录 " + dst);
        for (File f : src.listFiles()) {
            if (f.isFile()) {
                Files.copy(f.toPath(), new File(dst, f.getName()).toPath(),
                        StandardCopyOption.COPY_ATTRIBUTES);
            }
        }
    }

    static long dbBytes(File db) {
        long sum = 0;
        for (File f : db.listFiles()) if (f.isFile()) sum += f.length();
        return sum;
    }

    static Map<String, Long> fileSizes(File db) {
        Map<String, Long> m = new HashMap<>();
        for (File f : db.listFiles()) if (f.isFile()) m.put(f.getName(), f.length());
        return m;
    }

    static String sha256Hex(byte[] data) {
        try {
            return hex(MessageDigest.getInstance("SHA-256").digest(data));
        } catch (Exception e) {
            throw new RuntimeException(e);
        }
    }

    static String hex(byte[] d) {
        StringBuilder sb = new StringBuilder();
        for (byte b : d) sb.append(String.format("%02x", b & 0xFF));
        return sb.toString();
    }

    // ================= 合成小库测试 =================

    static byte[] varintEnc(long v) {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        while ((v & ~0x7FL) != 0) {
            out.write((int) ((v & 0x7F) | 0x80));
            v >>>= 7;
        }
        out.write((int) v);
        return out.toByteArray();
    }

    static byte[] logRecord(byte[] payload) {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        long crc = maskCrc(crc32c(1, payload));
        for (int i = 0; i < 4; i++) out.write((int) (crc >> (8 * i)) & 0xFF);
        out.write(payload.length & 0xFF);
        out.write((payload.length >> 8) & 0xFF);
        out.write(1);
        out.write(payload, 0, payload.length);
        return out.toByteArray();
    }

    static byte[] solidTile(int seed) {
        byte[] t = new byte[65536];
        for (int i = 0; i < t.length; i += 4) {
            int px = i / 4;
            t[i] = (byte) (seed * 40 + (px & 0x3F));
            t[i + 1] = (byte) (seed * 70 + ((px >> 6) & 0x3F));
            t[i + 2] = (byte) (seed * 110);
            t[i + 3] = (byte) 128;
        }
        return t;
    }

    // ---------- 网易加密往返（SaveCryptoEngine） ----------

    static void writeCryptoFile(File file, byte[] data) throws IOException {
        file.getParentFile().mkdirs();
        try (FileOutputStream out = new FileOutputStream(file)) {
            out.write(data);
        }
    }

    static Map<String, byte[]> snapshotDb(File db) throws IOException {
        Map<String, byte[]> snap = new HashMap<>();
        File[] files = db.listFiles();
        if (files != null) {
            for (File f : files) {
                if (f.isFile()) snap.put(f.getName(), Files.readAllBytes(f.toPath()));
            }
        }
        return snap;
    }

    static boolean snapshotEquals(Map<String, byte[]> a, Map<String, byte[]> b) {
        if (!a.keySet().equals(b.keySet())) return false;
        for (String k : a.keySet()) {
            if (!Arrays.equals(a.get(k), b.get(k))) return false;
        }
        return true;
    }

    static File makePlainWorld(File dir) throws IOException {
        File db = new File(dir, "db");
        writeCryptoFile(new File(db, "CURRENT"),
                "MANIFEST-000001\n".getBytes(StandardCharsets.US_ASCII));
        byte[] manifest = new byte[513];
        byte[] table = new byte[4099];
        for (int i = 0; i < manifest.length; i++) manifest[i] = (byte) (i * 31 + 7);
        for (int i = 0; i < table.length; i++) table[i] = (byte) (i * 17 + 3);
        writeCryptoFile(new File(db, "MANIFEST-000001"), manifest);
        writeCryptoFile(new File(db, "000005.ldb"), table);
        writeCryptoFile(new File(db, "000003.log"),
                "plain-log".getBytes(StandardCharsets.US_ASCII));
        writeCryptoFile(new File(db, "LOCK"), new byte[0]);
        writeCryptoFile(new File(dir, "level.dat"),
                new byte[]{8, 0, 0, 0, 1, 2, 3, 4});
        writeCryptoFile(new File(dir, "levelname.txt"),
                "海报1".getBytes(StandardCharsets.UTF_8));
        return db;
    }

    static void zipDirCrypto(File root, File out) throws IOException {
        try (ZipOutputStream zos = new ZipOutputStream(new FileOutputStream(out))) {
            File[] top = root.listFiles();
            if (top == null) return;
            for (File f : top) {
                if (f.isDirectory()) {
                    File[] children = f.listFiles();
                    if (children == null) continue;
                    for (File c : children) {
                        zos.putNextEntry(new ZipEntry(f.getName() + "/" + c.getName()));
                        zos.write(Files.readAllBytes(c.toPath()));
                        zos.closeEntry();
                    }
                } else {
                    zos.putNextEntry(new ZipEntry(f.getName()));
                    zos.write(Files.readAllBytes(f.toPath()));
                    zos.closeEntry();
                }
            }
        }
    }

    static void cryptoTests(File workRoot) throws Exception {
        System.out.println("[5b] 网易加密往返（默认/自定义密钥/旧魔数/zip 校验）");
        File world = new File(workRoot, "crypto-world");
        File db = makePlainWorld(world);
        Map<String, byte[]> plainSnap = snapshotDb(db);

        SaveCryptoEngine.Detection plainDet = SaveCryptoEngine.detectDb(db);
        check(!plainDet.encrypted && plainDet.encryptedCount == 0,
                "明文 db 识别为解密存档");

        // 默认密钥：加密 -> 魔数识别+密钥 -> 解密 -> 逐字节还原
        SaveCryptoEngine.encryptDbInPlace(
                db, SaveCryptoEngine.parseKey(null), null);
        byte[] currentEnc = Files.readAllBytes(new File(db, "CURRENT").toPath());
        check(currentEnc.length == plainSnap.get("CURRENT").length + 4
                        && (currentEnc[0] & 0xFF) == 0x80 && currentEnc[1] == 0x1D
                        && currentEnc[2] == 0x30 && currentEnc[3] == 0x01,
                "加密 CURRENT 带 0x801D3001 魔数头");
        check(Arrays.equals(Files.readAllBytes(new File(db, "000003.log").toPath()),
                        plainSnap.get("000003.log")),
                ".log 不加密（与样本一致）");
        check(Arrays.equals(Files.readAllBytes(new File(db, "LOCK").toPath()),
                        plainSnap.get("LOCK")),
                "LOCK 不加密（与样本一致）");
        SaveCryptoEngine.Detection encDet = SaveCryptoEngine.detectDb(db);
        check(encDet.encrypted && encDet.encryptedCount == 3,
                "加密 db 识别为网易加密（CURRENT/MANIFEST/.ldb 共 3 个）");
        check("88329851".equals(encDet.keyText), "默认密钥识别正确");
        File encZip = new File(workRoot, "crypto-encrypted.zip");
        zipDirCrypto(world, encZip);
        SaveCryptoEngine.validateWorldZip(encZip, true, true);
        check(true, "加密 zip 全量校验通过");
        boolean mismatchThrew = false;
        try {
            SaveCryptoEngine.validateWorldZip(encZip, false, false);
        } catch (SaveCryptoEngine.EngineException e) {
            mismatchThrew = e.getMessage().contains("不一致");
        }
        check(mismatchThrew, "加密 zip 按明文校验报错（格式不一致）");
        SaveCryptoEngine.decryptDbInPlace(db, encDet, null);
        check(snapshotEquals(snapshotDb(db), plainSnap),
                "默认密钥解密后 db 逐字节还原");

        // 自定义可打印密钥：CURRENT 明文反推
        SaveCryptoEngine.encryptDbInPlace(
                db, SaveCryptoEngine.parseKey("Ab3!xY9z"), null);
        SaveCryptoEngine.Detection customDet = SaveCryptoEngine.detectDb(db);
        check(customDet.encrypted && "Ab3!xY9z".equals(customDet.keyText),
                "自定义密钥由 CURRENT 明文反推正确");
        SaveCryptoEngine.decryptDbInPlace(db, customDet, null);
        check(snapshotEquals(snapshotDb(db), plainSnap),
                "自定义密钥解密后 db 逐字节还原");

        // 自定义不可打印密钥：keyText 为 16 位十六进制且可解析回原密钥
        byte[] rawKey = new byte[]{0x00, 0x7F, (byte) 0x80, (byte) 0xFF,
                0x01, 0x02, 0x03, 0x04};
        SaveCryptoEngine.encryptDbInPlace(db, rawKey, null);
        SaveCryptoEngine.Detection hexDet = SaveCryptoEngine.detectDb(db);
        check(hexDet.encrypted && hexDet.keyText.length() == 16
                        && Arrays.equals(
                                SaveCryptoEngine.parseKey(hexDet.keyText), rawKey),
                "不可打印密钥以十六进制报告且可解析");
        SaveCryptoEngine.decryptDbInPlace(db, hexDet, null);
        check(snapshotEquals(snapshotDb(db), plainSnap),
                "十六进制密钥解密后 db 逐字节还原");

        // 明文 zip 校验 + 缺 level.dat 报错
        File plainZip = new File(workRoot, "crypto-plain.mcworld");
        zipDirCrypto(world, plainZip);
        SaveCryptoEngine.validateWorldZip(plainZip, false, true);
        check(true, "明文 .mcworld 全量校验通过");
        File noLevel = new File(workRoot, "crypto-no-level.zip");
        try (ZipOutputStream zos = new ZipOutputStream(
                new FileOutputStream(noLevel))) {
            zos.putNextEntry(new ZipEntry("db/CURRENT"));
            zos.write("MANIFEST-000001\n".getBytes(StandardCharsets.US_ASCII));
            zos.closeEntry();
        }
        boolean noLevelThrew = false;
        try {
            SaveCryptoEngine.validateWorldZip(noLevel, null, false);
        } catch (SaveCryptoEngine.EngineException e) {
            noLevelThrew = e.getMessage().contains("level.dat");
        }
        check(noLevelThrew, "缺 level.dat 的 zip 校验报错");

        // 旧版魔数：报旧版加密，不冒充损坏
        File oldWorld = new File(workRoot, "crypto-old-world");
        File oldDb = makePlainWorld(oldWorld);
        byte[] oldCurrent = new byte[4 + 16];
        System.arraycopy(SaveCryptoEngine.OLD_MAGIC, 0, oldCurrent, 0, 4);
        writeCryptoFile(new File(oldDb, "CURRENT"), oldCurrent);
        boolean oldThrew = false;
        try {
            SaveCryptoEngine.detectDb(oldDb);
        } catch (SaveCryptoEngine.EngineException e) {
            oldThrew = e.getMessage().contains("旧版网易加密");
        }
        check(oldThrew, "旧魔数 0x901D3001 报旧版加密");

        // 重复加密被拒
        SaveCryptoEngine.encryptDbInPlace(
                db, SaveCryptoEngine.parseKey(null), null);
        boolean reEncryptThrew = false;
        try {
            SaveCryptoEngine.encryptDbInPlace(
                    db, SaveCryptoEngine.parseKey(null), null);
        } catch (SaveCryptoEngine.EngineException e) {
            reEncryptThrew = e.getMessage().contains("已经是加密");
        }
        check(reEncryptThrew, "重复加密被拒");
        SaveCryptoEngine.decryptDbInPlace(
                db, SaveCryptoEngine.detectDb(db), null);
        check(snapshotEquals(snapshotDb(db), plainSnap),
                "收尾解密后 db 逐字节还原");
    }

    static void syntheticTests(File workRoot) throws Exception {
        System.out.println("[5] 合成小库：去重/复用/取消/MANIFEST padding+分片/.log seq");
        File db = new File(workRoot, "synthetic-db");
        if (!db.mkdirs()) throw new IOException("无法建合成库目录");
        Files.write(new File(db, "CURRENT").toPath(),
                "MANIFEST-000001\n".getBytes(StandardCharsets.UTF_8));
        // 初始 MANIFEST edit: log_number=2, next_file=3, last_sequence=100
        ByteArrayOutputStream edit = new ByteArrayOutputStream();
        edit.write(varintEnc(2)); edit.write(varintEnc(2));
        edit.write(varintEnc(3)); edit.write(varintEnc(3));
        edit.write(varintEnc(4)); edit.write(varintEnc(100));
        byte[] manifest = logRecord(edit.toByteArray());
        // 补零到 32765 字节：块尾只剩 3 字节，追加时必须先 padding 到块尾
        byte[] padded = Arrays.copyOf(manifest, 32765);
        Files.write(new File(db, "MANIFEST-000001").toPath(), padded);
        // .log WriteBatch: seq=5000, count=2（模板 + 一条 map），seq 基线应取到 5001
        ByteArrayOutputStream batch = new ByteArrayOutputStream();
        for (int i = 0; i < 8; i++) batch.write((int) (5000L >> (8 * i)) & 0xFF);
        for (int i = 0; i < 4; i++) batch.write((2 >> (8 * i)) & 0xFF);
        byte[] tplKey = "structuretemplate_mapart:日志模板".getBytes(StandardCharsets.UTF_8);
        batch.write(1);
        batch.write(varintEnc(tplKey.length)); batch.write(tplKey);
        batch.write(varintEnc(3)); batch.write(new byte[]{1, 2, 3});
        byte[] mapKey = "map_424242".getBytes(StandardCharsets.UTF_8);
        batch.write(1);
        batch.write(varintEnc(mapKey.length)); batch.write(mapKey);
        batch.write(varintEnc(2)); batch.write(new byte[]{4, 5});
        Files.write(new File(db, "000002.log").toPath(), logRecord(batch.toByteArray()));
        // 旧日志 000001.log（编号 < log_number=2）：游戏已淘汰，扫描应忽略
        ByteArrayOutputStream oldBatch = new ByteArrayOutputStream();
        for (int i = 0; i < 8; i++) oldBatch.write((int) (4000L >> (8 * i)) & 0xFF);
        for (int i = 0; i < 4; i++) oldBatch.write((1 >> (8 * i)) & 0xFF);
        byte[] oldKey = "structuretemplate_mapart:旧日志模板".getBytes(StandardCharsets.UTF_8);
        oldBatch.write(1);
        oldBatch.write(varintEnc(oldKey.length)); oldBatch.write(oldKey);
        oldBatch.write(varintEnc(1)); oldBatch.write(new byte[]{9});
        Files.write(new File(db, "000001.log").toPath(), logRecord(oldBatch.toByteArray()));

        MapArtEngine.DbInfo info = MapArtEngine.scanDb(db, null);
        check(info.templateNames.contains("mapart:日志模板"), "scanDb 读到 .log 里的模板名");
        check(!info.templateNames.contains("mapart:旧日志模板"),
                "scanDb 忽略旧日志（编号<log_number）");
        check(info.recordCount == 2, "scanDb recordCount 含 .log 条目=2");

        // 2x2 tiles [A,B,A,B]：块内去重 -> 新建 2、复用 2
        List<byte[]> tiles = Arrays.asList(solidTile(1), solidTile(2), solidTile(1), solidTile(2));
        MapArtEngine.Result r1 = MapArtEngine.importTiles(db, tiles,
                options(2, 2, 8, "mapart:合成1", "合成1", MapArtEngine.Backing.NONE), null);
        check(r1.newMapCount == 2 && r1.reusedMapCount == 2,
                "块内去重 new=2 reused=2（实际 " + r1.newMapCount + "/" + r1.reusedMapCount + "）");
        check(new File(db, "000003.ldb").isFile(), "新表号=max(next_file,现有+1)=3");
        ManifestInfo man1 = parseManifest(db);
        check(man1.nextFile == 4, "padding 后 MANIFEST 可解析 next_file=4");
        check(man1.lastSequence == 5004,
                "seq 取 .log 基线 5001 起：last_sequence=5004（实际 " + man1.lastSequence + "）");
        check(new File(db, "MANIFEST-000001").length() > 32768,
                "MANIFEST 已越过 32KB 块界（padding 生效）");

        // 同 tiles 换模板名：全部复用已有地图，只写模板一条
        MapArtEngine.Result r2 = MapArtEngine.importTiles(db, tiles,
                options(2, 2, 8, "mapart:合成2", "合成2", MapArtEngine.Backing.SMOOTH_STONE), null);
        check(r2.newMapCount == 0 && r2.reusedMapCount == 4,
                "复用存档已有地图 new=0 reused=4（实际 " + r2.newMapCount + "/" + r2.reusedMapCount + "）");
        ManifestInfo man2 = parseManifest(db);
        check(man2.nextFile == 5 && man2.lastSequence == 5005,
                "仅模板一条：next_file=5 last_sequence=5005");

        // 取消：不留新表、MANIFEST 不变
        Map<String, Long> snap = fileSizes(db);
        boolean cancelled = false;
        try {
            MapArtEngine.importTiles(db, tiles,
                    options(2, 2, 8, "mapart:合成3", "合成3", MapArtEngine.Backing.NONE),
                    new MapArtEngine.Progress() {
                        public void onProgress(String s, long d, long t) {}
                        public boolean isCancelled() { return true; }
                    });
        } catch (MapArtEngine.EngineException e) {
            cancelled = "已取消".equals(e.getMessage());
        }
        check(cancelled, "取消抛 EngineException(已取消)");
        check(fileSizes(db).equals(snap), "取消后 db 文件不变");

        // 超长模板名：VersionEdit 超过单块容量 -> first/last 分片追加
        StringBuilder sb = new StringBuilder("mapart:");
        for (int i = 0; i < 40000; i++) sb.append('a');
        String hugeName = sb.toString();
        MapArtEngine.Result r3 = MapArtEngine.importTiles(db,
                Collections.singletonList(solidTile(3)),
                options(1, 1, 5, hugeName, "长名", MapArtEngine.Backing.NONE), null);
        check(r3.newMapCount == 1, "超长模板名导入成功 new=1");
        ManifestInfo man3 = parseManifest(db);
        check(man3.nextFile == 6 && man3.lastSequence == 5007,
                "分片 MANIFEST 可解析 next_file=6 last_sequence=5007（实际 "
                        + man3.nextFile + "/" + man3.lastSequence + "）");
        check(MapArtEngine.scanDb(db, null).templateNames.contains(hugeName),
                "scanDb 读回超长模板名");

        // 孤儿表：导入后恢复 MANIFEST（模拟新表已写、MANIFEST 未追加
        // 时崩溃）。孤儿表游戏看不见，扫描须忽略：不假撞名、不复用
        // 孤儿地图、recordCount 不虚高；重试同名应成功且新建地图。
        long recordsBeforeOrphan = MapArtEngine.scanDb(db, null).recordCount;
        byte[] manifestBeforeOrphan = Files.readAllBytes(
                new File(db, "MANIFEST-000001").toPath());
        MapArtEngine.Result rOrphan = MapArtEngine.importTiles(db,
                Collections.singletonList(solidTile(9)),
                options(1, 1, 5, "mapart:孤儿", "孤儿", MapArtEngine.Backing.NONE), null);
        check(rOrphan.newMapCount == 1, "孤儿场景首次导入 new=1");
        Files.write(new File(db, "MANIFEST-000001").toPath(), manifestBeforeOrphan);
        MapArtEngine.DbInfo orphanInfo = MapArtEngine.scanDb(db, null);
        check(!orphanInfo.templateNames.contains("mapart:孤儿"),
                "scanDb 忽略孤儿表模板（不假撞名）");
        check(orphanInfo.recordCount == recordsBeforeOrphan,
                "scanDb recordCount 不含孤儿表条目=" + recordsBeforeOrphan);
        MapArtEngine.Result rRetry = MapArtEngine.importTiles(db,
                Collections.singletonList(solidTile(9)),
                options(1, 1, 5, "mapart:孤儿", "孤儿", MapArtEngine.Backing.NONE), null);
        check(rRetry.newMapCount == 1 && rRetry.reusedMapCount == 0,
                "孤儿同名重试成功且新建地图 new=1 reused=0（实际 "
                        + rRetry.newMapCount + "/" + rRetry.reusedMapCount + "）");
        check(new File(db, "000007.ldb").isFile(),
                "重试新表号避开孤儿文件=7");
        ManifestInfo man4 = parseManifest(db);
        check(man4.nextFile == 8 && man4.lastSequence == 5009,
                "重试后 MANIFEST next_file=8 last_sequence=5009（实际 "
                        + man4.nextFile + "/" + man4.lastSequence + "）");

        // 命名空间大小写：导入 MAPART:x 应规范化为 mapart:x 写入；
        // 再导 MapArt:x（或已有 mapart:合成1 的大写版）必须撞名，不能写出第二个键。
        MapArtEngine.Result rCase = MapArtEngine.importTiles(db,
                Collections.singletonList(solidTile(11)),
                options(1, 1, 5, "MAPART:大写命名空间", "大写", MapArtEngine.Backing.NONE), null);
        check("mapart:大写命名空间".equals(rCase.templateName),
                "大写命名空间规范化为小写（实际 " + rCase.templateName + "）");
        check(MapArtEngine.scanDb(db, null).templateNames.contains("mapart:大写命名空间"),
                "scanDb 读到规范化后的模板名");
        boolean caseCollision = false;
        try {
            MapArtEngine.importTiles(db, Collections.singletonList(solidTile(12)),
                    options(1, 1, 5, "MapArt:合成1", "撞名", MapArtEngine.Backing.NONE), null);
        } catch (MapArtEngine.EngineException e) {
            caseCollision = e.getMessage().contains("模板名已存在");
        }
        check(caseCollision, "命名空间大小写不同也算撞名");

        // 尺寸乘法溢出：65536x65536 在 int 下为 0，不能与空图块列表误配放行。
        boolean overflowRejected = false;
        try {
            MapArtEngine.importTiles(db, Collections.emptyList(),
                    options(65536, 65536, 5, "mapart:溢出", "溢出",
                            MapArtEngine.Backing.NONE), null);
        } catch (MapArtEngine.EngineException e) {
            overflowRejected = e.getMessage().contains("图块数量");
        }
        check(overflowRejected, "65536x65536 尺寸溢出被拒");

        // 无命名空间模板名、超长地图画名（NBT 2 字节长度）写盘前被拒。
        boolean noNsRejected = false;
        try {
            MapArtEngine.importTiles(db, Collections.singletonList(solidTile(13)),
                    options(1, 1, 5, "没有命名空间", "x", MapArtEngine.Backing.NONE), null);
        } catch (MapArtEngine.EngineException e) {
            noNsRejected = e.getMessage().contains("命名空间");
        }
        check(noNsRejected, "无命名空间模板名被拒");
        StringBuilder longArt = new StringBuilder();
        for (int i = 0; i < 70000; i++) longArt.append('a');
        boolean longArtRejected = false;
        try {
            MapArtEngine.importTiles(db, Collections.singletonList(solidTile(14)),
                    options(1, 1, 5, "mapart:长画名", longArt.toString(),
                            MapArtEngine.Backing.NONE), null);
        } catch (MapArtEngine.EngineException e) {
            longArtRejected = e.getMessage().contains("地图画名称太长");
        }
        check(longArtRejected, "超长地图画名被拒（不写坏 NBT）");

        // 估算口径：量化档位不合法返回 0（不拿 8bit 冒充）；可取消返回 -1。
        check(MapArtEngine.estimateDelta(tiles,
                options(2, 2, 0, "mapart:x", "x", MapArtEngine.Backing.NONE)) == 0,
                "estimateDelta 量化档位 0 返回 0");
        check(MapArtEngine.estimateDelta(tiles,
                options(2, 2, 5, "mapart:x", "x", MapArtEngine.Backing.NONE),
                new MapArtEngine.Progress() {
                    public void onProgress(String s2, long d, long t) {}
                    public boolean isCancelled() { return true; }
                }) == -1,
                "estimateDelta 取消返回 -1");
    }
}
