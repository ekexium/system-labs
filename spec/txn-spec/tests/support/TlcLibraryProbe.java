import java.io.File;
import java.nio.file.Files;
import java.security.MessageDigest;
import java.util.HexFormat;
import util.SimpleFilenameToStream;

class TlcLibraryProbe {
    public static void main(String[] args) throws Exception {
        File module = new SimpleFilenameToStream().resolve("TLC", true);
        byte[] bytes = Files.readAllBytes(module.toPath());
        System.out.println(module.getCanonicalPath());
        System.out.println(HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(bytes)));
    }
}
