import java.nio.file.Files;
import java.nio.file.Path;
import java.util.HashMap;
import java.util.jar.JarEntry;
import java.util.jar.JarFile;
import java.util.jar.JarOutputStream;
import org.objectweb.asm.ClassReader;
import org.objectweb.asm.ClassWriter;
import org.objectweb.asm.Opcodes;
import org.objectweb.asm.tree.AbstractInsnNode;
import org.objectweb.asm.tree.ClassNode;
import org.objectweb.asm.tree.LdcInsnNode;
import org.objectweb.asm.tree.MethodInsnNode;
import org.objectweb.asm.tree.MethodNode;

/** Repairs reversed array copies emitted when dex2jar lowers fill-array-data. */
public final class DexArrayCopyRepair {
    public static void main(String[] args) throws Exception {
        try (JarFile input = new JarFile(args[0])) {
            var repairs = new HashMap<String, byte[]>();
            var entries = input.entries();
            while (entries.hasMoreElements()) {
                var entry = entries.nextElement();
                if (!entry.getName().endsWith(".class")) continue;

                try (var stream = input.getInputStream(entry)) {
                    byte[] original = stream.readAllBytes();
                    byte[] repaired = repairClass(original);
                    if (repaired != original) repairs.put(entry.getName(), repaired);
                }
            }

            if (repairs.isEmpty()) {
                System.out.println("unchanged");
                return;
            }

            try (var output = new JarOutputStream(Files.newOutputStream(Path.of(args[1])))) {
                entries = input.entries();
                while (entries.hasMoreElements()) {
                    var entry = entries.nextElement();
                    output.putNextEntry(new JarEntry(entry.getName()));
                    byte[] repaired = repairs.get(entry.getName());
                    if (repaired != null) {
                        output.write(repaired);
                    } else {
                        try (var stream = input.getInputStream(entry)) {
                            stream.transferTo(output);
                        }
                    }
                    output.closeEntry();
                }
            }
        }
    }


    private static byte[] repairClass(byte[] bytes) {
        ClassReader reader = new ClassReader(bytes);
        ClassNode type = new ClassNode();
        reader.accept(type, 0);
        boolean changed = false;
        for (MethodNode method : type.methods) {
            for (AbstractInsnNode node : method.instructions.toArray()) {
                if (!(node instanceof MethodInsnNode copy)
                        || !copy.owner.equals("java/lang/System") || !copy.name.equals("arraycopy")
                        || !copy.desc.equals("(Ljava/lang/Object;ILjava/lang/Object;II)V")) continue;
                AbstractInsnNode size = copy.getPrevious();
                if (size == null) continue;
                AbstractInsnNode sourceOffset = size.getPrevious();
                if (sourceOffset == null || !isZeroInt(sourceOffset)
                        || !(sourceOffset.getPrevious() instanceof MethodInsnNode decoder)
                        || decoder.getOpcode() != Opcodes.INVOKESTATIC
                        || !decoder.owner.equals(type.name) || !decoder.name.startsWith("$d2j$hex$")
                        || !decoder.desc.startsWith("(Ljava/lang/String;)[")
                        || !isStringProducer(decoder.getPrevious())) continue;
                AbstractInsnNode literal = decoder.getPrevious();
                AbstractInsnNode destOffset = literal.getPrevious();
                if (destOffset == null || !isZeroInt(destOffset)
                        || destOffset.getPrevious() == null
                        || destOffset.getPrevious().getOpcode() != Opcodes.ALOAD) continue;

                // The generated decoder allocates the source. Load it before the destination.
                AbstractInsnNode destination = destOffset.getPrevious();
                method.instructions.remove(destination);
                method.instructions.remove(destOffset);
                method.instructions.insertBefore(size, destination);
                method.instructions.insertBefore(size, destOffset);
                changed = true;
            }
        }
        if (!changed) return bytes;
        ClassWriter writer = new ClassWriter(reader, 0);
        type.accept(writer);
        return writer.toByteArray();
    }

    /** 偏移 0：dex2jar 2.4 会写成 ICONST_0，也可能（未过 LdcOptimizeAdapter 时）留下 LDC Integer 0。 */
    private static boolean isZeroInt(AbstractInsnNode node) {
        if (node == null) return false;
        if (node.getOpcode() == Opcodes.ICONST_0) return true;
        return node instanceof LdcInsnNode ldc && ldc.cst instanceof Integer value && value == 0;
    }

    /**
     * 解码器的字符串入参：普通数组是 LDC 常量；hex 串超过 65535 字符时 dex2jar 会改用
     * {@code new StringBuilder().append(...).toString()} 拼接，这时前一条是 toString 调用。
     */
    private static boolean isStringProducer(AbstractInsnNode node) {
        if (node instanceof LdcInsnNode ldc) return ldc.cst instanceof String;
        return node instanceof MethodInsnNode call
                && call.owner.equals("java/lang/StringBuilder")
                && call.name.equals("toString")
                && call.desc.equals("()Ljava/lang/String;");
    }
}
