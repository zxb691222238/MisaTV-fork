package com.kniephos.jarfix;

import org.objectweb.asm.ClassReader;
import org.objectweb.asm.ClassVisitor;
import org.objectweb.asm.ClassWriter;
import org.objectweb.asm.MethodVisitor;
import org.objectweb.asm.Opcodes;

import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.zip.ZipEntry;
import java.util.zip.ZipInputStream;
import java.util.zip.ZipOutputStream;

/**
 * 还原 dex2jar 产物里「被宿主预截断的超大字符串常量」。
 *
 * <p>背景：DEX 的字符串常量没有长度上限，而 class 文件常量池的 CONSTANT_Utf8
 * 硬上限是 65535 字节。dex2jar（ASM）遇到超限常量会抛
 * {@code IllegalArgumentException: UTF8 string too large}，并把**常量池已损坏**的
 * class 写进产物 —— 该 class 被加载即 {@code ClassFormatError}，而它往往在蜘蛛的
 * 共用环境初始化阶段就被引用，于是同一份 jar 下**所有**源一起挂掉。
 *
 * <p>因此分两步：
 * <ol>
 *   <li>宿主（Dart，见 {@code lib/services/jar_spider/dex_big_string.dart}）在调
 *       dex2jar 之前，把 DEX 里超限的 {@code string_data_item} 原地替换成一个短
 *       占位符（不改变文件大小与任何后续偏移），并把「占位符 → 完整内容」写进
 *       sidecar；</li>
 *   <li>本工具读 sidecar，把产物里的 {@code LDC 占位符} 换成
 *       {@code new StringBuilder().append(片)…toString()}，每片按**改写 UTF-8**
 *       长度切到 60000 字节以内，绕开 65535 上限，完整还原原始字符串。</li>
 * </ol>
 *
 * <p>用法：{@code BigStrRepair <sidecar> <inJar> <outJar>}（失败时不产出 outJar）。
 */
public final class BigStrRepair {

  /** 单片的改写 UTF-8 字节上限，留足余量避开 ASM 的 65535 硬上限。 */
  private static final int CHUNK_LIMIT = 60000;

  private BigStrRepair() {
  }

  public static void main(String[] args) throws Exception {
    if (args.length < 3) {
      System.err.println("usage: BigStrRepair <sidecar> <inJar> <outJar>");
      System.exit(2);
    }
    File sidecar = new File(args[0]);
    File inJar = new File(args[1]);
    File outJar = new File(args[2]);

    Map<String, String> restore = readSidecar(sidecar);
    if (restore.isEmpty()) {
      System.err.println("[bigstr] sidecar 为空，跳过");
      return;
    }

    List<String> names = new ArrayList<>();
    List<byte[]> datas = new ArrayList<>();
    ZipInputStream zin = new ZipInputStream(new FileInputStream(inJar));
    try {
      ZipEntry e;
      while ((e = zin.getNextEntry()) != null) {
        names.add(e.getName());
        datas.add(readAll(zin));
      }
    } finally {
      zin.close();
    }

    int patchedClasses = 0;
    int patchedSites = 0;
    for (int i = 0; i < names.size(); i++) {
      if (!names.get(i).endsWith(".class")) continue;
      int[] hits = new int[1];
      byte[] out = patchClass(datas.get(i), restore, hits);
      if (hits[0] > 0) {
        datas.set(i, out);
        patchedClasses++;
        patchedSites += hits[0];
      }
    }

    if (patchedSites == 0) {
      System.err.println("[bigstr] 未命中任何占位符");
      return;
    }

    OutputStream fos = new FileOutputStream(outJar);
    ZipOutputStream zout = new ZipOutputStream(fos);
    try {
      for (int i = 0; i < names.size(); i++) {
        zout.putNextEntry(new ZipEntry(names.get(i)));
        zout.write(datas.get(i));
        zout.closeEntry();
      }
    } finally {
      zout.close();
    }
    System.err.println("[bigstr] fixed classes = " + patchedClasses + ", sites = " + patchedSites);
  }

  /**
   * sidecar 格式（全部大端）：
   * <pre>
   * int32 记录数
   *   int32 占位符 UTF-16 码元数 + 码元（每个 int16）
   *   int32 完整串 UTF-16 码元数 + 码元（每个 int16）
   * </pre>
   * 直接传码元而不是 UTF-8 字节：MUTF-8 与标准 UTF-8 对 U+0000 / 代理对的编码不同，
   * 走码元可保证 Java 侧拿到的 String 与 DEX 里的完全一致。
   */
  private static Map<String, String> readSidecar(File f) throws Exception {
    Map<String, String> map = new HashMap<>();
    if (!f.exists()) return map;
    DataInputStream in = new DataInputStream(new FileInputStream(f));
    try {
      int n = in.readInt();
      for (int i = 0; i < n; i++) {
        String placeholder = readChars(in);
        String full = readChars(in);
        map.put(placeholder, full);
      }
    } finally {
      in.close();
    }
    return map;
  }

  private static String readChars(DataInputStream in) throws Exception {
    int len = in.readInt();
    if (len < 0) return "";
    char[] buf = new char[len];
    for (int i = 0; i < len; i++) buf[i] = in.readChar();
    return new String(buf);
  }

  private static byte[] patchClass(byte[] data, Map<String, String> restore, int[] hits) {
    ClassReader cr = new ClassReader(data);
    ClassWriter cw = new ClassWriter(cr, ClassWriter.COMPUTE_MAXS);
    cr.accept(new ClassVisitor(Opcodes.ASM9, cw) {
      @Override
      public MethodVisitor visitMethod(int access, String name, String desc,
                                       String signature, String[] exceptions) {
        MethodVisitor mv = super.visitMethod(access, name, desc, signature, exceptions);
        return new MethodVisitor(Opcodes.ASM9, mv) {
          @Override
          public void visitLdcInsn(Object value) {
            if (value instanceof String) {
              String full = restore.get(value);
              if (full != null) {
                hits[0]++;
                emitConcat(mv, full);
                return;
              }
            }
            super.visitLdcInsn(value);
          }
        };
      }
    }, 0);
    return cw.toByteArray();
  }

  /**
   * 用 {@code new StringBuilder().append(片)…toString()} 顶替一个超长 LDC。
   *
   * <p>必须是**一个** StringBuilder 串起所有片：每片各建一个的话，栈上只留最后一个
   * 的 toString()，前面的片会被丢掉。
   */
  private static void emitConcat(MethodVisitor mv, String full) {
    mv.visitTypeInsn(Opcodes.NEW, "java/lang/StringBuilder");
    mv.visitInsn(Opcodes.DUP);
    mv.visitMethodInsn(Opcodes.INVOKESPECIAL, "java/lang/StringBuilder", "<init>", "()V", false);
    for (String chunk : split(full)) {
      mv.visitLdcInsn(chunk);
      mv.visitMethodInsn(Opcodes.INVOKEVIRTUAL, "java/lang/StringBuilder", "append",
          "(Ljava/lang/String;)Ljava/lang/StringBuilder;", false);
    }
    mv.visitMethodInsn(Opcodes.INVOKEVIRTUAL, "java/lang/StringBuilder", "toString",
        "()Ljava/lang/String;", false);
  }

  /** 按改写 UTF-8 字节切分，不切断代理对。 */
  private static List<String> split(String s) {
    List<String> out = new ArrayList<>();
    StringBuilder cur = new StringBuilder();
    int bytes = 0;
    int i = 0;
    while (i < s.length()) {
      int cp = s.codePointAt(i);
      int chars = Character.charCount(cp);
      int len = modifiedUtf8Length(cp);
      if (bytes + len > CHUNK_LIMIT && cur.length() > 0) {
        out.add(cur.toString());
        cur.setLength(0);
        bytes = 0;
      }
      cur.appendCodePoint(cp);
      bytes += len;
      i += chars;
    }
    if (cur.length() > 0) out.add(cur.toString());
    return out;
  }

  /**
   * 改写 UTF-8 长度：BMP 外字符在 class 常量池里是**两个** 3 字节代理项，共 6 字节
   * （不是标准 UTF-8 的 4 字节），按 4 算会写出超限常量。
   */
  private static int modifiedUtf8Length(int cp) {
    if (cp < 0x80) return 1;
    if (cp < 0x800) return 2;
    if (cp < 0x10000) return 3;
    return 6;
  }

  private static byte[] readAll(InputStream in) throws Exception {
    ByteArrayOutputStream bos = new ByteArrayOutputStream();
    byte[] buf = new byte[65536];
    int n;
    while ((n = in.read(buf)) > 0) bos.write(buf, 0, n);
    return bos.toByteArray();
  }
}
